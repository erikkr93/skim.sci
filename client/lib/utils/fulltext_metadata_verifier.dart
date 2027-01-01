import 'dart:convert';
import 'dart:typed_data';

import '../models/skim_models.dart';
import 'zlib_inflate.dart';

const int _kHeaderScanBytes = 512 * 1024;
const int _kTailScanBytes = 128 * 1024;
const int _kMaxFlateStreamsToScan = 40;
const int _kMaxSingleStreamBytes = 256 * 1024;
const int _kMaxTotalInflatedBytes = 2 * 1024 * 1024;
const int _kMinReadableChars = 250;
const int _kFirstChunkChars = 12000;
const int _kHeaderTitleSearchChars = 2500;

const Set<String> _kStopWords = <String>{
  'the',
  'and',
  'for',
  'with',
  'from',
  'that',
  'this',
  'into',
  'over',
  'under',
  'using',
  'via',
  'based',
  'towards',
  'toward',
  'study',
  'paper',
  'pdf',
  'preprint',
  'manuscript',
  'final',
  'draft',
  'main',
  'article',
  'supplementary',
  'supplement',
  'download',
  'copy',
  'of',
  'in',
  'on',
  'to',
  'by',
  'at',
  'an',
  'as',
  'is',
  'are',
  'be',
  'or',
  'we',
};

const List<String> _kPaywallPhrases = <String>[
  'access through your institution',
  'sign in via your institution',
  'purchase this article',
  'buy this article',
  'rent this article',
  'you do not have access',
  'institutional login',
  'enable javascript and cookies',
  'verify you are human',
  'just a moment...',
  'attention required! | cloudflare',
  'subscribe to read',
  'get access to this article',
];

const Set<String> _kGenericTitles = <String>{
  'untitled',
  'document',
  'article',
  'paper',
  'manuscript',
  'preprint',
  'proof',
  'print',
  'microsoft word',
  'adobe acrobat',
  'full text',
  'download',
};

final RegExp _kHtmlDocStart = RegExp(
  r'^\s*(?:<!doctype\s+html|<html\b|<head\b)',
  caseSensitive: false,
);
final RegExp _kDoiPattern = RegExp(
  r'(10\.\d{4,9}/[-._;()/:A-Za-z0-9]+)',
  caseSensitive: false,
);
final RegExp _kDoiPrefixStrip = RegExp(
  r'^(?:https?://(?:dx\.)?doi\.org/|doi:\s*)',
  caseSensitive: false,
);
final RegExp _kExplicitArxivPattern = RegExp(
  r'arxiv[:_\s/-]*(\d{4}\.\d{4,5})(?:v\d+)?',
  caseSensitive: false,
);
final RegExp _kArxivVersionSuffix = RegExp(r'v\d+$', caseSensitive: false);
final RegExp _kPdfExt = RegExp(r'\.pdf$', caseSensitive: false);
final RegExp _kXmpTitlePattern = RegExp(
  r'<dc:title[^>]*>[\s\S]*?<rdf:li[^>]*>([\s\S]*?)</rdf:li>[\s\S]*?</dc:title>',
  caseSensitive: false,
);
final RegExp _kInfoTitleParenPattern = RegExp(
  r'/Title\s*\(([^()\\]*(?:\\.[^()\\]*)*)\)',
);
final RegExp _kInfoTitleHexPattern = RegExp(
  r'/Title\s*<([0-9A-Fa-f\s]+)>',
);
final RegExp _kReferencesHeading = RegExp(
  r'(?:^|[\r\n])\s*(?:#{1,6}\s*|\*{1,2}|\d{1,2}\.?\s+)?(?:references|bibliography|works\s+cited)\s*(?:\*{1,2})?\s*(?::\s*|\r|\n|$)',
  caseSensitive: false,
);
final RegExp _kMarkdownHeading = RegExp(r'^\s{0,3}#{1,3}\s+(.+?)\s*#*\s*$');
final RegExp _kYamlTitle = RegExp(
  r'''^title\s*:\s*['"]?(.+?)['"]?\s*$''',
  caseSensitive: false,
  multiLine: true,
);
final RegExp _kPdfLiteralTj = RegExp(
  r'\(([^()\\]*(?:\\.[^()\\]*)*)\)\s*Tj',
);
final RegExp _kPdfArrayTJ = RegExp(
  r'\[([\s\S]*?)\]\s*TJ',
);
final RegExp _kPdfLiteralToken = RegExp(
  r'\(([^()\\]*(?:\\.[^()\\]*)*)\)',
);
final RegExp _kNonAlnum = RegExp(r'[^a-z0-9]+');
final RegExp _kMultiSpace = RegExp(r'\s+');
final RegExp _kXmlTag = RegExp(r'<[^>]+>');

bool _hasPdfMagicHeader(Uint8List bytes) {
  return bytes.length >= 4 &&
      bytes[0] == 0x25 && // %
      bytes[1] == 0x50 && // P
      bytes[2] == 0x44 && // D
      bytes[3] == 0x46; // F
}

String _normalizeDoi(String raw) {
  var value = raw.trim().replaceAll(r'\(', '(').replaceAll(r'\)', ')');
  value = value.replaceAll('%2F', '/').replaceAll('%2f', '/');
  value = value.replaceFirst(_kDoiPrefixStrip, '').trim().toLowerCase();

  while (value.isNotEmpty) {
    final last = value[value.length - 1];
    if (last == '.' ||
        last == ',' ||
        last == ';' ||
        last == ':' ||
        last == '>' ||
        last == '<' ||
        last == '"' ||
        last == "'" ||
        last == ']') {
      value = value.substring(0, value.length - 1);
      continue;
    }
    if (last == ')') {
      final opens = '('.allMatches(value).length;
      final closes = ')'.allMatches(value).length;
      if (closes > opens) {
        value = value.substring(0, value.length - 1);
        continue;
      }
    }
    break;
  }
  return value;
}

String _doiSuffix(String normalizedDoi) {
  final slashIndex = normalizedDoi.indexOf('/');
  if (slashIndex < 0 || slashIndex + 1 >= normalizedDoi.length) return '';
  return normalizedDoi.substring(slashIndex + 1);
}

String _normalizeArxivId(String raw) {
  var value = raw.trim().toLowerCase();
  value = value.replaceFirst(
    RegExp(r'^https?://(?:export\.)?arxiv\.org/(?:abs|pdf)/'),
    '',
  );
  value = value.replaceFirst(RegExp(r'^arxiv:'), '');
  value = value.replaceFirst(_kPdfExt, '');
  value = value.replaceFirst(_kArxivVersionSuffix, '');
  return value.trim();
}

String _compactAlnum(String raw) {
  return raw.toLowerCase().replaceAll(_kNonAlnum, '');
}

Set<String> _tokenize(String raw) {
  final tokens = <String>{};
  for (final part in raw.toLowerCase().split(_kNonAlnum)) {
    if (part.length < 2) continue;
    if (_kStopWords.contains(part)) continue;
    tokens.add(part);
  }
  return tokens;
}

double _jaccard(Set<String> a, Set<String> b) {
  if (a.isEmpty || b.isEmpty) return 0.0;
  var intersection = 0;
  for (final token in a) {
    if (b.contains(token)) intersection++;
  }
  if (intersection == 0) return 0.0;
  return intersection / (a.length + b.length - intersection);
}

double _tokenCoverage(Set<String> target, Set<String> observed) {
  if (target.isEmpty || observed.isEmpty) return 0.0;
  var hits = 0;
  for (final token in target) {
    if (observed.contains(token)) hits++;
  }
  return hits / target.length;
}

String _decodeXmlEntities(String input) {
  return input
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&#39;', "'")
      .replaceAll('&#x2013;', '-')
      .replaceAll('&#x2014;', '-')
      .replaceAll(_kXmlTag, ' ')
      .replaceAll(_kMultiSpace, ' ')
      .trim();
}

String _decodePdfBytes(Uint8List bytes) {
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    final codeUnits = <int>[];
    for (var i = 2; i + 1 < bytes.length; i += 2) {
      codeUnits.add((bytes[i] << 8) | bytes[i + 1]);
    }
    return String.fromCharCodes(codeUnits)
        .replaceAll(_kMultiSpace, ' ')
        .trim();
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    return utf8
        .decode(bytes.sublist(3), allowMalformed: true)
        .replaceAll(_kMultiSpace, ' ')
        .trim();
  }
  return latin1.decode(bytes).replaceAll(_kMultiSpace, ' ').trim();
}

String _decodePdfLiteralString(String raw) {
  final out = <int>[];
  var i = 0;
  while (i < raw.length) {
    final code = raw.codeUnitAt(i);
    if (code == 0x5C && i + 1 < raw.length) {
      final next = raw.codeUnitAt(i + 1);
      switch (next) {
        case 0x6E:
          out.add(0x0A);
          i += 2;
        case 0x72:
          out.add(0x0D);
          i += 2;
        case 0x74:
          out.add(0x09);
          i += 2;
        case 0x62:
          out.add(0x08);
          i += 2;
        case 0x66:
          out.add(0x0C);
          i += 2;
        case 0x28:
        case 0x29:
        case 0x5C:
          out.add(next);
          i += 2;
        default:
          if (next >= 0x30 && next <= 0x37) {
            var end = i + 2;
            while (end < raw.length &&
                end < i + 4 &&
                raw.codeUnitAt(end) >= 0x30 &&
                raw.codeUnitAt(end) <= 0x37) {
              end++;
            }
            final oct = int.tryParse(raw.substring(i + 1, end), radix: 8);
            if (oct != null) {
              out.add(oct & 0xFF);
            }
            i = end;
          } else {
            out.add(next);
            i += 2;
          }
      }
      continue;
    }
    out.add(code & 0xFF);
    i++;
  }
  return _decodePdfBytes(Uint8List.fromList(out));
}

String _decodePdfHexString(String rawHex) {
  final clean = rawHex.replaceAll(_kMultiSpace, '');
  if (clean.isEmpty) return '';
  final padded = clean.length.isOdd ? '${clean}0' : clean;
  final out = <int>[];
  for (var i = 0; i < padded.length; i += 2) {
    final byte = int.tryParse(padded.substring(i, i + 2), radix: 16);
    if (byte != null) out.add(byte);
  }
  return _decodePdfBytes(Uint8List.fromList(out));
}

String _decodeLatin1Slice(Uint8List bytes, int start, int end) {
  final safeStart = start.clamp(0, bytes.length);
  final safeEnd = end.clamp(safeStart, bytes.length);
  if (safeEnd <= safeStart) return '';
  return latin1.decode(bytes.sublist(safeStart, safeEnd));
}

int _indexOfAscii(Uint8List haystack, List<int> needle, int fromIndex) {
  final maxStart = haystack.length - needle.length;
  for (var i = fromIndex; i <= maxStart; i++) {
    var matched = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        matched = false;
        break;
      }
    }
    if (matched) return i;
  }
  return -1;
}

bool _looksLikeZlibHeader(Uint8List bytes, int offset) {
  if (offset + 2 > bytes.length) return false;
  final b0 = bytes[offset];
  final b1 = bytes[offset + 1];
  if (b0 != 0x78) return false;
  return b1 == 0x01 || b1 == 0x5E || b1 == 0x9C || b1 == 0xDA;
}

List<String> _extractBoundedPdfStreams(Uint8List bytes) {
  const streamToken = <int>[0x73, 0x74, 0x72, 0x65, 0x61, 0x6D]; // "stream"
  const endStreamToken = <int>[
    0x65,
    0x6E,
    0x64,
    0x73,
    0x74,
    0x72,
    0x65,
    0x61,
    0x6D,
  ]; // "endstream"

  final texts = <String>[];
  var cursor = 0;
  var scannedCount = 0;
  var totalBytes = 0;

  while (scannedCount < _kMaxFlateStreamsToScan &&
      totalBytes < _kMaxTotalInflatedBytes &&
      cursor < bytes.length) {
    final streamPos = _indexOfAscii(bytes, streamToken, cursor);
    if (streamPos < 0) break;

    if (streamPos >= 3 &&
        bytes[streamPos - 3] == 0x65 &&
        bytes[streamPos - 2] == 0x6E &&
        bytes[streamPos - 1] == 0x64) {
      cursor = streamPos + streamToken.length;
      continue;
    }

    var dataStart = streamPos + streamToken.length;
    if (dataStart < bytes.length && bytes[dataStart] == 0x0D) dataStart++;
    if (dataStart < bytes.length && bytes[dataStart] == 0x0A) {
      dataStart++;
    } else {
      cursor = dataStart;
      continue;
    }

    final endPos = _indexOfAscii(bytes, endStreamToken, dataStart);
    if (endPos < 0) break;

    var dataEnd = endPos;
    while (dataEnd > dataStart &&
        (bytes[dataEnd - 1] == 0x0A || bytes[dataEnd - 1] == 0x0D)) {
      dataEnd--;
    }

    cursor = endPos + endStreamToken.length;
    final length = dataEnd - dataStart;
    if (length <= 0 || length > _kMaxSingleStreamBytes) continue;

    final dictStart = (streamPos - 320).clamp(0, streamPos);
    final dictText = _decodeLatin1Slice(bytes, dictStart, streamPos);
    final declaresFlate = dictText.contains('/FlateDecode');
    final isZlib = declaresFlate || _looksLikeZlibHeader(bytes, dataStart);

    scannedCount++;
    Uint8List? contentBytes;
    if (isZlib) {
      contentBytes = tryInflateZlibBytes(bytes.sublist(dataStart, dataEnd));
    } else if (!dictText.contains('/DCTDecode') &&
        !dictText.contains('/JPXDecode') &&
        !dictText.contains('/CCITTFaxDecode') &&
        !dictText.contains('/Image')) {
      contentBytes = bytes.sublist(dataStart, dataEnd);
    }
    if (contentBytes == null || contentBytes.isEmpty) continue;

    totalBytes += contentBytes.length;
    if (totalBytes > _kMaxTotalInflatedBytes) {
      final remaining =
          _kMaxTotalInflatedBytes - (totalBytes - contentBytes.length);
      if (remaining > 0) {
        texts.add(
          utf8.decode(
            contentBytes.sublist(0, remaining),
            allowMalformed: true,
          ),
        );
      }
      break;
    }
    texts.add(utf8.decode(contentBytes, allowMalformed: true));
  }

  return texts;
}

String _extractReadableFromPdfContent(String streamText) {
  final pieces = <String>[];
  var sawPdfTextOp = false;

  for (final m in _kPdfLiteralTj.allMatches(streamText)) {
    sawPdfTextOp = true;
    final decoded = _decodePdfLiteralString(m.group(1) ?? '');
    if (decoded.isNotEmpty) pieces.add(decoded);
  }
  for (final m in _kPdfArrayTJ.allMatches(streamText)) {
    sawPdfTextOp = true;
    final body = m.group(1) ?? '';
    final buf = StringBuffer();
    for (final tok in _kPdfLiteralToken.allMatches(body)) {
      buf.write(_decodePdfLiteralString(tok.group(1) ?? ''));
    }
    final joined = buf.toString().trim();
    if (joined.isNotEmpty) pieces.add(joined);
  }

  if (sawPdfTextOp && pieces.isNotEmpty) {
    return pieces.join('\n');
  }

  // Fallback for plain-text or XML metadata streams (e.g., XMP packets).
  if (streamText.contains('<dc:') || streamText.contains('<?xpacket')) {
    return _decodeXmlEntities(streamText);
  }

  final cleaned = streamText.replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F]+'), ' ');
  final printableCount =
      RegExp(r'[A-Za-z0-9]').allMatches(cleaned).length;
  if (printableCount >= 16 && printableCount >= cleaned.length * 0.35) {
    return cleaned.trim();
  }
  return '';
}

String? _extractPdfMetadataTitle(String text) {
  final xmpMatch = _kXmpTitlePattern.firstMatch(text);
  if (xmpMatch != null) {
    final candidate = _decodeXmlEntities(xmpMatch.group(1) ?? '');
    if (candidate.length >= 6) return candidate;
  }
  final parenMatch = _kInfoTitleParenPattern.firstMatch(text);
  if (parenMatch != null) {
    final candidate = _decodePdfLiteralString(parenMatch.group(1) ?? '');
    if (candidate.length >= 6) return candidate;
  }
  final hexMatch = _kInfoTitleHexPattern.firstMatch(text);
  if (hexMatch != null) {
    final candidate = _decodePdfHexString(hexMatch.group(1) ?? '');
    if (candidate.length >= 6) return candidate;
  }
  return null;
}

String? _extractMarkdownTitle(String text) {
  final yamlMatch = _kYamlTitle.firstMatch(
    text.length > 2000 ? text.substring(0, 2000) : text,
  );
  if (yamlMatch != null) {
    final candidate = (yamlMatch.group(1) ?? '').trim();
    if (candidate.length >= 6) return candidate;
  }

  final lines = text.split(RegExp(r'\r?\n'));
  for (var i = 0; i < lines.length && i < 40; i++) {
    final line = lines[i].trim();
    if (line.isEmpty || line == '---') continue;
    final headingMatch = _kMarkdownHeading.firstMatch(line);
    if (headingMatch != null) {
      final candidate = (headingMatch.group(1) ?? '').trim();
      if (candidate.length >= 6 && !_isGenericTitle(candidate)) {
        return candidate;
      }
    }
  }
  return null;
}

bool _isGenericTitle(String title) {
  final lower = title.trim().toLowerCase();
  if (lower.isEmpty || lower.length < 6) return true;
  if (_kGenericTitles.contains(lower)) return true;
  if (lower.startsWith('microsoft word')) return true;
  if (lower.startsWith('doi:') || lower.startsWith('http')) return true;
  return false;
}

String _stripReferencesSection(String text) {
  final match = _kReferencesHeading.firstMatch(text);
  if (match != null && match.start >= 10) {
    return text.substring(0, match.start);
  }
  return text;
}

String _stripPdfStreams(String rawHeader) {
  return rawHeader.replaceAll(
    RegExp(r'\bstream\r?\n[\s\S]*?\bendstream\b'),
    '\n',
  );
}

List<String> _collectHeaderDois(String textWithoutRefs) {
  final dois = <String>[];
  final seen = <String>{};
  final decoded =
      textWithoutRefs.replaceAll('%2F', '/').replaceAll('%2f', '/');
  for (final match in _kDoiPattern.allMatches(decoded)) {
    final normalized = _normalizeDoi(match.group(1) ?? '');
    if (normalized.length >= 7 &&
        normalized.contains('/') &&
        seen.add(normalized)) {
      dois.add(normalized);
    }
  }
  return dois;
}

List<String> _collectHeaderArxivIds(String textWithoutRefs) {
  final arxivIds = <String>[];
  final seen = <String>{};
  for (final match in _kExplicitArxivPattern.allMatches(textWithoutRefs)) {
    final normalized = _normalizeArxivId(match.group(1) ?? '');
    if (normalized.isNotEmpty && seen.add(normalized)) {
      arxivIds.add(normalized);
    }
  }
  return arxivIds;
}

bool _isHtmlOrPaywallStub({
  required String rawPrefixLower,
  required String readableTextLower,
  required int readableChars,
}) {
  final strippedRaw = rawPrefixLower.replaceFirst(RegExp(r'^\ufeff'), '');
  if (_kHtmlDocStart.hasMatch(strippedRaw)) {
    return true;
  }
  final snippet = readableTextLower.length > 4000
      ? readableTextLower.substring(0, 4000)
      : readableTextLower;
  for (final phrase in _kPaywallPhrases) {
    if (snippet.contains(phrase)) {
      if (readableChars < 6000) return true;
    }
  }
  return false;
}

List<String> _workArxivIds(Work work) {
  final out = <String>[];
  final raw = work.arxivId?.trim() ?? '';
  if (raw.isNotEmpty) {
    final norm = _normalizeArxivId(raw);
    if (norm.isNotEmpty) out.add(norm);
  }
  final doi = work.doi?.trim().toLowerCase() ?? '';
  if (doi.contains('arxiv.')) {
    final m = RegExp(r'(\d{4}\.\d{4,5})').firstMatch(doi);
    if (m != null) {
      final norm = _normalizeArxivId(m.group(1) ?? '');
      if (norm.isNotEmpty && !out.contains(norm)) out.add(norm);
    }
  }
  return out;
}

bool _matchesAnyWorkIdentifier(
  Work work,
  String firstChunkLower,
  String compactFirstChunk,
) {
  final rawDoi = work.doi?.trim() ?? '';
  if (rawDoi.isNotEmpty) {
    final normDoi = _normalizeDoi(rawDoi);
    final suffix = _doiSuffix(normDoi);
    final compactSuffix = _compactAlnum(suffix);
    if (compactSuffix.length >= 6 && compactFirstChunk.contains(compactSuffix)) {
      return true;
    }
  }
  for (final aid in _workArxivIds(work)) {
    if (aid.isNotEmpty && firstChunkLower.contains(aid)) {
      return true;
    }
  }
  final pmid = work.pmid?.trim() ?? '';
  if (pmid.length >= 6 && firstChunkLower.contains(pmid)) {
    return true;
  }
  return false;
}

/// Verifies that uploaded full-text bytes (PDF or Markdown) plausibly match
/// the metadata of [work] using bounded header/stream extraction and
/// conservative mismatch rules.
FulltextMetadataMatch verifyFulltextMatchesWork({
  required Uint8List bytes,
  required bool isPdf,
  required Work work,
  String? fileName,
}) {
  final checkedAt = DateTime.now().toUtc();
  final rawPrefixLen = bytes.length < 4096 ? bytes.length : 4096;
  final rawPrefixLower = utf8
      .decode(bytes.sublist(0, rawPrefixLen), allowMalformed: true)
      .toLowerCase();

  String? detectedTitle;
  String bodyText;
  String identifierScanText;

  if (isPdf) {
    if (!_hasPdfMagicHeader(bytes)) {
      if (_isHtmlOrPaywallStub(
        rawPrefixLower: rawPrefixLower,
        readableTextLower: rawPrefixLower,
        readableChars: 0,
      )) {
        return FulltextMetadataMatch(
          status: FulltextMatchStatus.mismatch,
          reason: 'Uploaded file appears to be an HTML/paywall landing stub rather than a PDF.',
          readableChars: 0,
          checkedAt: checkedAt,
        );
      }
      return FulltextMetadataMatch(
        status: FulltextMatchStatus.unverified,
        reason: 'Could not extract readable text from non-PDF payload.',
        readableChars: 0,
        checkedAt: checkedAt,
      );
    }

    final headerLen = _kHeaderScanBytes.clamp(0, bytes.length);
    final headerUtf8 =
        utf8.decode(bytes.sublist(0, headerLen), allowMalformed: true);
    final headerLatin1 = _decodeLatin1Slice(bytes, 0, headerLen);
    final tailStart = (bytes.length - _kTailScanBytes).clamp(0, bytes.length);
    final tailUtf8 = tailStart > 0
        ? utf8.decode(bytes.sublist(tailStart), allowMalformed: true)
        : '';
    final tailLatin1 =
        tailStart > 0 ? _decodeLatin1Slice(bytes, tailStart, bytes.length) : '';

    detectedTitle = _extractPdfMetadataTitle(headerUtf8) ??
        _extractPdfMetadataTitle(tailUtf8) ??
        _extractPdfMetadataTitle(headerLatin1) ??
        _extractPdfMetadataTitle(tailLatin1);

    final streams = _extractBoundedPdfStreams(bytes);
    final bodyParts = <String>[];
    for (final s in streams) {
      detectedTitle ??= _extractPdfMetadataTitle(s);
      final readable = _extractReadableFromPdfContent(s);
      if (readable.isNotEmpty) {
        bodyParts.add(readable);
      }
    }

    if (bodyParts.isEmpty) {
      final headerReadable = _extractReadableFromPdfContent(headerUtf8);
      if (headerReadable.isNotEmpty) {
        bodyParts.add(headerReadable);
      }
    }

    bodyText = bodyParts.join('\n').trim();
    final bodyWithoutRefs = _stripReferencesSection(bodyText);
    final rawHeaderNoStreams = _stripPdfStreams(
      headerUtf8.length > 65536 ? headerUtf8.substring(0, 65536) : headerUtf8,
    );
    final metaHeader = <String>[
      if (detectedTitle != null) detectedTitle,
      _stripReferencesSection(rawHeaderNoStreams),
      bodyWithoutRefs.length > _kFirstChunkChars
          ? bodyWithoutRefs.substring(0, _kFirstChunkChars)
          : bodyWithoutRefs,
    ].join('\n');
    identifierScanText = metaHeader;
  } else {
    bodyText = utf8.decode(bytes, allowMalformed: true).trim();
    detectedTitle = _extractMarkdownTitle(bodyText);
    final withoutRefs = _stripReferencesSection(bodyText);
    identifierScanText = withoutRefs.length > _kFirstChunkChars
        ? withoutRefs.substring(0, _kFirstChunkChars)
        : withoutRefs;
  }

  final normalizedBody = bodyText.replaceAll(_kMultiSpace, ' ').trim();
  final readableChars = normalizedBody.length;
  final bodyLower = normalizedBody.toLowerCase();

  // Rule 1: HTML / paywall landing stub -> mismatch.
  if (_isHtmlOrPaywallStub(
    rawPrefixLower: rawPrefixLower,
    readableTextLower: bodyLower,
    readableChars: readableChars,
  )) {
    return FulltextMetadataMatch(
      status: FulltextMatchStatus.mismatch,
      reason: 'Uploaded file appears to be an HTML/paywall landing page stub.',
      detectedTitle: detectedTitle,
      readableChars: readableChars,
      checkedAt: checkedAt,
    );
  }

  // Rule 2: Fewer than 250 readable chars -> unverified (avoid flagging scans).
  if (readableChars < _kMinReadableChars) {
    return FulltextMetadataMatch(
      status: FulltextMatchStatus.unverified,
      reason:
          'Too little extractable text ($readableChars chars) to verify automatically.',
      detectedTitle: detectedTitle,
      readableChars: readableChars,
      checkedAt: checkedAt,
    );
  }

  final headerDois = _collectHeaderDois(identifierScanText);
  final headerArxivIds = _collectHeaderArxivIds(identifierScanText);
  final primaryDoi = headerDois.isNotEmpty ? headerDois.first : null;
  final primaryArxivId = headerArxivIds.isNotEmpty ? headerArxivIds.first : null;

  final workTitleTokens = _tokenize(work.title);
  final headerSnippet = normalizedBody.length > _kHeaderTitleSearchChars
      ? normalizedBody.substring(0, _kHeaderTitleSearchChars)
      : normalizedBody;
  final headerBodyTokens = _tokenize(headerSnippet);

  final effectiveTitle =
      (detectedTitle != null && !_isGenericTitle(detectedTitle))
          ? detectedTitle
          : null;

  double titleCoverage;
  double titleJaccard;
  if (effectiveTitle != null && workTitleTokens.isNotEmpty) {
    final detectedTokens = _tokenize(effectiveTitle);
    titleCoverage = _tokenCoverage(workTitleTokens, detectedTokens);
    titleJaccard = _jaccard(workTitleTokens, detectedTokens);
  } else if (workTitleTokens.isNotEmpty) {
    final leadingTokens = _tokenize(
      normalizedBody.length > 220
          ? normalizedBody.substring(0, 220)
          : normalizedBody,
    );
    titleCoverage = _tokenCoverage(workTitleTokens, headerBodyTokens);
    titleJaccard = _jaccard(workTitleTokens, leadingTokens);
  } else {
    titleCoverage = 1.0;
    titleJaccard = 1.0;
  }

  // Rule 3: Conflicting primary DOI or arXiv ID AND low title overlap.
  final expectedDoi = work.doi != null && work.doi!.trim().isNotEmpty
      ? _normalizeDoi(work.doi!)
      : '';
  final expectedArxivIds = _workArxivIds(work);

  final hasConflictingDoi = expectedDoi.isNotEmpty &&
      primaryDoi != null &&
      primaryDoi != expectedDoi &&
      !headerDois.contains(expectedDoi);
  final hasConflictingArxiv = expectedArxivIds.isNotEmpty &&
      primaryArxivId != null &&
      !expectedArxivIds.any(headerArxivIds.contains);

  if ((hasConflictingDoi || hasConflictingArxiv) &&
      titleCoverage < 0.45 &&
      titleJaccard < 0.30) {
    final conflictDetail = hasConflictingDoi
        ? 'Detected DOI $primaryDoi conflicts with expected DOI $expectedDoi.'
        : 'Detected arXiv $primaryArxivId conflicts with expected arXiv ${expectedArxivIds.first}.';
    return FulltextMetadataMatch(
      status: FulltextMatchStatus.mismatch,
      reason: '$conflictDetail Title overlap is low.',
      detectedDoi: primaryDoi,
      detectedArxivId: primaryArxivId,
      detectedTitle: detectedTitle,
      titleCoverage: titleCoverage,
      titleJaccard: titleJaccard,
      readableChars: readableChars,
      checkedAt: checkedAt,
    );
  }

  // Rule 4: Very low title overlap AND missing both first author and ID suffix.
  final firstChunk = normalizedBody.length > _kFirstChunkChars
      ? normalizedBody.substring(0, _kFirstChunkChars)
      : normalizedBody;
  final firstChunkLower = firstChunk.toLowerCase();
  final compactFirstChunk = _compactAlnum(firstChunk);

  final authorLast = work.firstAuthorLastName.trim().toLowerCase();
  final hasAuthorMatch = authorLast.length >= 3 &&
      authorLast != 'unknown' &&
      firstChunkLower.contains(authorLast);
  final hasIdSuffixMatch = _matchesAnyWorkIdentifier(
    work,
    firstChunkLower,
    compactFirstChunk,
  );

  if (workTitleTokens.isNotEmpty &&
      titleCoverage < 0.30 &&
      titleJaccard < 0.18 &&
      !hasAuthorMatch &&
      !hasIdSuffixMatch) {
    return FulltextMetadataMatch(
      status: FulltextMatchStatus.mismatch,
      reason:
          'Text does not match expected title, first author, or identifier.',
      detectedDoi: primaryDoi,
      detectedArxivId: primaryArxivId,
      detectedTitle: detectedTitle,
      titleCoverage: titleCoverage,
      titleJaccard: titleJaccard,
      readableChars: readableChars,
      checkedAt: checkedAt,
    );
  }

  // Rule 5: Matched.
  return FulltextMetadataMatch(
    status: FulltextMatchStatus.matched,
    reason: 'Full-text metadata matches this paper.',
    detectedDoi: primaryDoi,
    detectedArxivId: primaryArxivId,
    detectedTitle: detectedTitle,
    titleCoverage: titleCoverage,
    titleJaccard: titleJaccard,
    readableChars: readableChars,
    checkedAt: checkedAt,
  );
}

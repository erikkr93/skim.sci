import 'dart:convert';
import 'dart:typed_data';

import '../models/skim_models.dart';
import 'zlib_inflate.dart';

const int _kMaxPdfSizeBytes = 50 * 1024 * 1024;
const int _kHeaderScanBytes = 512 * 1024;
const int _kTailScanBytes = 128 * 1024;
const int _kMaxFlateStreamsToScan = 40;
const int _kMaxSingleStreamBytes = 256 * 1024;
const int _kMaxTotalInflatedBytes = 2 * 1024 * 1024;
const int _kMinSuffixLength = 8;
const double _kMinFuzzyScore = 0.45;
const double _kNearTieDelta = 0.03;

enum PdfMatchConfidence {
  exactDoi,
  doiSuffix,
  exactArxiv,
  fuzzyTitle,
  unmatched,
  invalidPdf,
}

class PdfCandidateFile {
  const PdfCandidateFile({
    required this.name,
    required this.bytes,
  });

  final String name;
  final Uint8List bytes;
}

class PdfPaperMatchResult {
  const PdfPaperMatchResult({
    required this.file,
    required this.confidence,
    required this.score,
    this.matchedPaper,
    this.detectedDoi,
    this.detectedArxivId,
    this.detectedTitle,
    this.reason = '',
  });

  final PdfCandidateFile file;
  final PdfMatchConfidence confidence;
  final double score;
  final IncludedPaperItem? matchedPaper;
  final String? detectedDoi;
  final String? detectedArxivId;
  final String? detectedTitle;
  final String reason;

  bool get isMatched =>
      matchedPaper != null &&
      confidence != PdfMatchConfidence.invalidPdf &&
      confidence != PdfMatchConfidence.unmatched;
}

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
};

final RegExp _kDoiPattern = RegExp(
  r'(10\.\d{4,9}/[-._;()/:A-Za-z0-9]+)',
  caseSensitive: false,
);
final RegExp _kFilenameUnderscoreDoiPattern = RegExp(
  r'(10\.\d{4,9})_([A-Za-z0-9][-._;()A-Za-z0-9]{4,})',
  caseSensitive: false,
);
final RegExp _kPiiPattern = RegExp(
  r'(S\d{4}[-()]?[\dX]{4}[-()]?\d{7}[-()]?[\dX])',
  caseSensitive: false,
);
final RegExp _kExplicitArxivPattern = RegExp(
  r'arxiv[:_\s/-]*(\d{4}\.\d{4,5})(?:v\d+)?',
  caseSensitive: false,
);
final RegExp _kBareArxivPattern = RegExp(
  r'(?<!\d)(\d{4}\.\d{4,5})(?:v\d+)?(?!\d)',
);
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
final RegExp _kDoiPrefixStrip = RegExp(
  r'^(?:https?://(?:dx\.)?doi\.org/|doi:\s*)',
  caseSensitive: false,
);
final RegExp _kNonAlnum = RegExp(r'[^a-z0-9]+');
final RegExp _kMultiSpace = RegExp(r'\s+');
final RegExp _kArxivVersionSuffix = RegExp(r'v\d+$', caseSensitive: false);
final RegExp _kPdfExt = RegExp(r'\.pdf$', caseSensitive: false);
final RegExp _kXmlTag = RegExp(r'<[^>]+>');

class _ExtractedPdfSignals {
  _ExtractedPdfSignals({
    required this.dois,
    required this.suffixCandidates,
    required this.arxivIds,
    required this.filenameStem,
    this.title,
    required this.searchableHeaderLower,
  });

  final List<String> dois;
  final Set<String> suffixCandidates;
  final List<String> arxivIds;
  final String filenameStem;
  final String? title;
  final String searchableHeaderLower;

  String? get primaryDoi => dois.isNotEmpty ? dois.first : null;
  String? get primaryArxivId => arxivIds.isNotEmpty ? arxivIds.first : null;
}

class _CandidateScore {
  const _CandidateScore({
    required this.paper,
    required this.confidence,
    required this.score,
    required this.reason,
  });

  final IncludedPaperItem paper;
  final PdfMatchConfidence confidence;
  final double score;
  final String reason;

  int get rank => _confidenceRank(confidence);
}

int _confidenceRank(PdfMatchConfidence confidence) {
  return switch (confidence) {
    PdfMatchConfidence.exactDoi => 4,
    PdfMatchConfidence.exactArxiv => 3,
    PdfMatchConfidence.doiSuffix => 2,
    PdfMatchConfidence.fuzzyTitle => 1,
    PdfMatchConfidence.unmatched => 0,
    PdfMatchConfidence.invalidPdf => -1,
  };
}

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

String _compactAlnum(String raw) {
  return raw.toLowerCase().replaceAll(_kNonAlnum, '');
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

String _decodePdfLiteralString(String raw) {
  final out = <int>[];
  var i = 0;
  while (i < raw.length) {
    final code = raw.codeUnitAt(i);
    if (code == 0x5C && i + 1 < raw.length) {
      final next = raw.codeUnitAt(i + 1);
      switch (next) {
        case 0x6E: // n
          out.add(0x0A);
          i += 2;
        case 0x72: // r
          out.add(0x0D);
          i += 2;
        case 0x74: // t
          out.add(0x09);
          i += 2;
        case 0x62: // b
          out.add(0x08);
          i += 2;
        case 0x66: // f
          out.add(0x0C);
          i += 2;
        case 0x28: // (
        case 0x29: // )
        case 0x5C: // \
          out.add(next);
          i += 2;
        default:
          // Octal escape \ddd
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

List<String> _inflateBoundedStreams(Uint8List bytes) {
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

  final inflatedTexts = <String>[];
  var cursor = 0;
  var scannedCount = 0;
  var totalInflated = 0;

  while (scannedCount < _kMaxFlateStreamsToScan &&
      totalInflated < _kMaxTotalInflatedBytes &&
      cursor < bytes.length) {
    final streamPos = _indexOfAscii(bytes, streamToken, cursor);
    if (streamPos < 0) break;

    // Ensure "stream" is not part of "endstream".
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
    if (!declaresFlate && !_looksLikeZlibHeader(bytes, dataStart)) continue;

    scannedCount++;
    final inflated = tryInflateZlibBytes(bytes.sublist(dataStart, dataEnd));
    if (inflated == null || inflated.isEmpty) continue;

    totalInflated += inflated.length;
    if (totalInflated > _kMaxTotalInflatedBytes) {
      final remaining = _kMaxTotalInflatedBytes - (totalInflated - inflated.length);
      if (remaining > 0) {
        inflatedTexts.add(
          utf8.decode(inflated.sublist(0, remaining), allowMalformed: true),
        );
      }
      break;
    }

    inflatedTexts.add(utf8.decode(inflated, allowMalformed: true));
  }

  return inflatedTexts;
}

void _collectDois(String text, List<String> out, Set<String> seen) {
  final decoded = text.replaceAll('%2F', '/').replaceAll('%2f', '/');
  for (final match in _kDoiPattern.allMatches(decoded)) {
    final normalized = _normalizeDoi(match.group(1) ?? '');
    if (normalized.length >= 7 &&
        normalized.contains('/') &&
        seen.add(normalized)) {
      out.add(normalized);
    }
  }
}

void _collectPiiCandidates(String text, Set<String> out) {
  for (final match in _kPiiPattern.allMatches(text)) {
    final compact = _compactAlnum(match.group(1) ?? '');
    if (compact.length >= _kMinSuffixLength) {
      out.add(compact);
    }
  }
}

String? _extractTitleFromText(String text) {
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

_ExtractedPdfSignals _extractSignals(PdfCandidateFile file) {
  final filenameRaw = file.name.trim();
  final filenameStem = filenameRaw.replaceFirst(_kPdfExt, '');
  final dois = <String>[];
  final seenDois = <String>{};
  final suffixCandidates = <String>{};
  final arxivIds = <String>[];
  final seenArxiv = <String>{};

  void addArxiv(String raw) {
    final normalized = _normalizeArxivId(raw);
    if (normalized.isNotEmpty && seenArxiv.add(normalized)) {
      arxivIds.add(normalized);
    }
  }

  // 1. Filename signals (highest precision for publisher-named downloads).
  _collectDois(filenameRaw, dois, seenDois);
  for (final m in _kFilenameUnderscoreDoiPattern.allMatches(filenameRaw)) {
    final rebuilt = _normalizeDoi('${m.group(1)}/${m.group(2)}');
    if (rebuilt.length >= 7 && seenDois.add(rebuilt)) {
      dois.add(rebuilt);
    }
  }
  _collectPiiCandidates(filenameRaw, suffixCandidates);

  final compactFilename = _compactAlnum(filenameStem);
  if (compactFilename.length >= _kMinSuffixLength) {
    suffixCandidates.add(compactFilename);
  }
  for (final part in filenameStem.split(RegExp(r'[\s_]+'))) {
    final cleanPart = _compactAlnum(part);
    if (cleanPart.length >= _kMinSuffixLength) {
      suffixCandidates.add(cleanPart);
    }
  }

  for (final m in _kExplicitArxivPattern.allMatches(filenameRaw)) {
    addArxiv(m.group(1) ?? '');
  }
  for (final m in _kBareArxivPattern.allMatches(filenameStem)) {
    addArxiv(m.group(1) ?? '');
  }

  // 2. Bounded header & tail raw slices (XMP metadata, Info dict, first page).
  final headerText = _decodeLatin1Slice(
    file.bytes,
    0,
    _kHeaderScanBytes.clamp(0, file.bytes.length),
  );
  final tailStart = (file.bytes.length - _kTailScanBytes)
      .clamp(0, file.bytes.length);
  final tailText = tailStart > 0
      ? _decodeLatin1Slice(file.bytes, tailStart, file.bytes.length)
      : '';

  final headerUtf8 = utf8.decode(
    file.bytes.sublist(0, _kHeaderScanBytes.clamp(0, file.bytes.length)),
    allowMalformed: true,
  );
  final tailUtf8 = tailStart > 0
      ? utf8.decode(
          file.bytes.sublist(tailStart, file.bytes.length),
          allowMalformed: true,
        )
      : '';

  String? title =
      _extractTitleFromText(headerUtf8) ?? _extractTitleFromText(tailUtf8);
  title ??= _extractTitleFromText(headerText) ?? _extractTitleFromText(tailText);

  _collectDois(headerUtf8, dois, seenDois);
  _collectDois(tailUtf8, dois, seenDois);
  _collectPiiCandidates(headerText, suffixCandidates);
  _collectPiiCandidates(tailText, suffixCandidates);

  for (final m in _kExplicitArxivPattern.allMatches(headerUtf8)) {
    addArxiv(m.group(1) ?? '');
  }
  for (final m in _kExplicitArxivPattern.allMatches(tailUtf8)) {
    addArxiv(m.group(1) ?? '');
  }

  // 3. Inflated FlateDecode streams (capped scan budget for fast Web & desktop).
  final inflatedStreams = _inflateBoundedStreams(file.bytes);
  final inflatedSnippet = StringBuffer();
  for (final text in inflatedStreams) {
    _collectDois(text, dois, seenDois);
    _collectPiiCandidates(text, suffixCandidates);
    for (final m in _kExplicitArxivPattern.allMatches(text)) {
      addArxiv(m.group(1) ?? '');
    }
    title ??= _extractTitleFromText(text);
    if (inflatedSnippet.length < 40000) {
      inflatedSnippet.write(' ');
      inflatedSnippet.write(text.length > 8000 ? text.substring(0, 8000) : text);
    }
  }

  final searchable = StringBuffer()
    ..write(filenameStem.toLowerCase())
    ..write(' ')
    ..write((title ?? '').toLowerCase())
    ..write(' ')
    ..write(
      headerUtf8.length > 65536
          ? headerUtf8.substring(0, 65536).toLowerCase()
          : headerUtf8.toLowerCase(),
    )
    ..write(inflatedSnippet.toString().toLowerCase());

  return _ExtractedPdfSignals(
    dois: dois,
    suffixCandidates: suffixCandidates,
    arxivIds: arxivIds,
    filenameStem: filenameStem,
    title: title,
    searchableHeaderLower: searchable.toString(),
  );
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
  final union = a.length + b.length - intersection;
  return intersection / union;
}

double _coverage(Set<String> small, Set<String> large) {
  if (small.length < 4 || large.isEmpty) return 0.0;
  var hits = 0;
  for (final token in small) {
    if (large.contains(token)) hits++;
  }
  return hits / small.length;
}

List<String> _paperArxivIds(Work work) {
  final ids = <String>[];
  final raw = work.arxivId?.trim() ?? '';
  if (raw.isNotEmpty) {
    ids.add(_normalizeArxivId(raw));
  }
  final oa = work.oaUrl?.trim() ?? '';
  if (oa.toLowerCase().contains('arxiv.org')) {
    for (final m in _kBareArxivPattern.allMatches(oa)) {
      final norm = _normalizeArxivId(m.group(1) ?? '');
      if (norm.isNotEmpty && !ids.contains(norm)) ids.add(norm);
    }
  }
  final doi = work.doi?.trim() ?? '';
  if (doi.toLowerCase().contains('arxiv.')) {
    for (final m in _kBareArxivPattern.allMatches(doi)) {
      final norm = _normalizeArxivId(m.group(1) ?? '');
      if (norm.isNotEmpty && !ids.contains(norm)) ids.add(norm);
    }
  }
  return ids;
}

List<_CandidateScore> _scoreCandidates(
  _ExtractedPdfSignals signals,
  List<IncludedPaperItem> papers,
) {
  final fileNameTokens = _tokenize(signals.filenameStem);
  final detectedTitleTokens =
      signals.title != null ? _tokenize(signals.title!) : const <String>{};
  final compactHeader = _compactAlnum(signals.filenameStem);
  final candidates = <_CandidateScore>[];

  for (final item in papers) {
    final work = item.work;
    if (work == null) continue;

    final rawDoi = work.doi?.trim() ?? '';
    final normalizedWorkDoi = rawDoi.isNotEmpty ? _normalizeDoi(rawDoi) : '';
    final workSuffix =
        normalizedWorkDoi.isNotEmpty ? _doiSuffix(normalizedWorkDoi) : '';
    final compactWorkSuffix = _compactAlnum(workSuffix);

    // 1. Exact normalized DOI match.
    if (normalizedWorkDoi.isNotEmpty &&
        signals.dois.contains(normalizedWorkDoi)) {
      candidates.add(
        _CandidateScore(
          paper: item,
          confidence: PdfMatchConfidence.exactDoi,
          score: 1.0,
          reason: 'Exact DOI match ($normalizedWorkDoi)',
        ),
      );
      continue;
    }

    // 2. Exact normalized arXiv ID match.
    final workArxivIds = _paperArxivIds(work);
    String? matchedArxiv;
    for (final aid in workArxivIds) {
      if (signals.arxivIds.contains(aid)) {
        matchedArxiv = aid;
        break;
      }
    }
    if (matchedArxiv != null) {
      candidates.add(
        _CandidateScore(
          paper: item,
          confidence: PdfMatchConfidence.exactArxiv,
          score: 0.95,
          reason: 'Exact arXiv ID match ($matchedArxiv)',
        ),
      );
      continue;
    }

    // 3. DOI suffix or Elsevier PII match (length >= 8).
    var suffixMatched = false;
    if (compactWorkSuffix.length >= _kMinSuffixLength) {
      if (signals.suffixCandidates.contains(compactWorkSuffix) ||
          compactHeader.contains(compactWorkSuffix)) {
        suffixMatched = true;
      } else {
        for (final candidate in signals.suffixCandidates) {
          if (candidate.length >= _kMinSuffixLength &&
              (candidate.contains(compactWorkSuffix) ||
                  compactWorkSuffix.contains(candidate))) {
            suffixMatched = true;
            break;
          }
        }
      }
    }
    if (!suffixMatched) {
      final metaPii = work.metadata['pii']?.toString() ?? '';
      final compactPii = _compactAlnum(metaPii);
      if (compactPii.length >= _kMinSuffixLength &&
          (signals.suffixCandidates.contains(compactPii) ||
              compactHeader.contains(compactPii))) {
        suffixMatched = true;
      }
    }
    if (suffixMatched) {
      candidates.add(
        _CandidateScore(
          paper: item,
          confidence: PdfMatchConfidence.doiSuffix,
          score: 0.92,
          reason: workSuffix.isNotEmpty
              ? 'DOI suffix match ($workSuffix)'
              : 'Publisher PII match',
        ),
      );
      continue;
    }

    // 4. Fuzzy title / filename token match with author/year bonus.
    final workTitleTokens = _tokenize(work.title);
    if (workTitleTokens.isEmpty) continue;

    final titleJaccard = _jaccard(detectedTitleTokens, workTitleTokens);
    final fileJaccard = _jaccard(fileNameTokens, workTitleTokens);
    final titleCoverage = detectedTitleTokens.length <= workTitleTokens.length
        ? _coverage(detectedTitleTokens, workTitleTokens) * 0.85
        : _coverage(workTitleTokens, detectedTitleTokens) * 0.85;
    final fileCoverage = fileNameTokens.length <= workTitleTokens.length
        ? _coverage(fileNameTokens, workTitleTokens) * 0.78
        : _coverage(workTitleTokens, fileNameTokens) * 0.78;

    var base = titleJaccard;
    var usedSource = 'PDF title';
    if (fileJaccard > base) {
      base = fileJaccard;
      usedSource = 'filename';
    }
    if (titleCoverage > base) {
      base = titleCoverage;
      usedSource = 'PDF title';
    }
    if (fileCoverage > base) {
      base = fileCoverage;
      usedSource = 'filename';
    }

    if (base < 0.30) continue;

    var bonus = 0.0;
    final bonusReasons = <String>[];
    if (work.authors.isNotEmpty) {
      final firstAuthorParts = work.authors.first.name
          .trim()
          .toLowerCase()
          .split(_kMultiSpace)
          .where((String p) => p.length >= 3)
          .toList();
      if (firstAuthorParts.isNotEmpty) {
        final surname = firstAuthorParts.last;
        if (signals.searchableHeaderLower.contains(surname)) {
          bonus += 0.08;
          bonusReasons.add('author');
        }
      }
    }
    final year = work.publishedAt?.year;
    if (year != null && signals.searchableHeaderLower.contains('$year')) {
      bonus += 0.06;
      bonusReasons.add('year');
    }

    final totalScore = (base + bonus).clamp(0.0, 0.89);
    if (totalScore >= _kMinFuzzyScore) {
      final pct = (totalScore * 100).round();
      final extra =
          bonusReasons.isNotEmpty ? ' + ${bonusReasons.join('/')}' : '';
      candidates.add(
        _CandidateScore(
          paper: item,
          confidence: PdfMatchConfidence.fuzzyTitle,
          score: totalScore,
          reason: 'Fuzzy $usedSource match ($pct%$extra)',
        ),
      );
    }
  }

  candidates.sort((_CandidateScore a, _CandidateScore b) {
    final rankCmp = b.rank.compareTo(a.rank);
    if (rankCmp != 0) return rankCmp;
    final scoreDiff = (b.score - a.score).abs();
    if (scoreDiff <= _kNearTieDelta) {
      final aMissing = (a.paper.work?.fulltextSource ?? FulltextSource.none) ==
          FulltextSource.none;
      final bMissing = (b.paper.work?.fulltextSource ?? FulltextSource.none) ==
          FulltextSource.none;
      if (aMissing != bMissing) {
        return aMissing ? -1 : 1;
      }
    }
    return b.score.compareTo(a.score);
  });

  return candidates;
}

/// Matches uploaded PDF files to included papers using embedded metadata,
/// compressed FlateDecode streams, identifiers, and fuzzy title scoring.
///
/// Results are returned in the same order as [files], with automatic
/// one-to-one deduplication favoring the highest-confidence/highest-score match.
List<PdfPaperMatchResult> matchPdfFilesToPapers({
  required List<PdfCandidateFile> files,
  required List<IncludedPaperItem> papers,
}) {
  final results = List<PdfPaperMatchResult?>.filled(files.length, null);
  final signalsByIndex = <int, _ExtractedPdfSignals>{};
  final candidatesByIndex = <int, List<_CandidateScore>>{};
  final activeIndices = <int>[];

  for (var i = 0; i < files.length; i++) {
    final file = files[i];
    if (file.bytes.length > _kMaxPdfSizeBytes) {
      results[i] = PdfPaperMatchResult(
        file: file,
        confidence: PdfMatchConfidence.invalidPdf,
        score: 0,
        reason: 'PDF exceeds the 50 MB size limit.',
      );
      continue;
    }
    if (!_hasPdfMagicHeader(file.bytes)) {
      results[i] = PdfPaperMatchResult(
        file: file,
        confidence: PdfMatchConfidence.invalidPdf,
        score: 0,
        reason: 'File does not start with a valid %PDF header.',
      );
      continue;
    }

    final signals = _extractSignals(file);
    signalsByIndex[i] = signals;
    final candidates = _scoreCandidates(signals, papers);
    candidatesByIndex[i] = candidates;
    if (candidates.isEmpty) {
      results[i] = PdfPaperMatchResult(
        file: file,
        confidence: PdfMatchConfidence.unmatched,
        score: 0,
        detectedDoi: signals.primaryDoi,
        detectedArxivId: signals.primaryArxivId,
        detectedTitle: signals.title,
        reason: 'No matching paper found in this area.',
      );
    } else {
      activeIndices.add(i);
    }
  }

  // Greedy deduplication: assign highest-ranked/highest-score matches first.
  final claimedWorkIds = <String>{};
  final remaining = List<int>.from(activeIndices);

  while (remaining.isNotEmpty) {
    int? bestFileIndex;
    _CandidateScore? bestCandidate;

    for (final fileIdx in remaining) {
      final list = candidatesByIndex[fileIdx] ?? const <_CandidateScore>[];
      _CandidateScore? firstAvailable;
      for (final c in list) {
        if (!claimedWorkIds.contains(c.paper.workId)) {
          firstAvailable = c;
          break;
        }
      }
      if (firstAvailable == null) continue;

      if (bestCandidate == null) {
        bestCandidate = firstAvailable;
        bestFileIndex = fileIdx;
      } else {
        final rankCmp = firstAvailable.rank.compareTo(bestCandidate.rank);
        if (rankCmp > 0 ||
            (rankCmp == 0 && firstAvailable.score > bestCandidate.score)) {
          bestCandidate = firstAvailable;
          bestFileIndex = fileIdx;
        }
      }
    }

    if (bestFileIndex == null || bestCandidate == null) {
      for (final fileIdx in remaining) {
        final signals = signalsByIndex[fileIdx]!;
        results[fileIdx] = PdfPaperMatchResult(
          file: files[fileIdx],
          confidence: PdfMatchConfidence.unmatched,
          score: 0,
          detectedDoi: signals.primaryDoi,
          detectedArxivId: signals.primaryArxivId,
          detectedTitle: signals.title,
          reason: 'Best matching paper was already claimed by another PDF.',
        );
      }
      break;
    }

    claimedWorkIds.add(bestCandidate.paper.workId);
    remaining.remove(bestFileIndex);
    final signals = signalsByIndex[bestFileIndex]!;
    results[bestFileIndex] = PdfPaperMatchResult(
      file: files[bestFileIndex],
      confidence: bestCandidate.confidence,
      score: bestCandidate.score,
      matchedPaper: bestCandidate.paper,
      detectedDoi: signals.primaryDoi,
      detectedArxivId: signals.primaryArxivId,
      detectedTitle: signals.title,
      reason: bestCandidate.reason,
    );
  }

  return results.cast<PdfPaperMatchResult>();
}

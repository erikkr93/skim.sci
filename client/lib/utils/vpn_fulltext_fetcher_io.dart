import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';

const int _kMaxDownloadBytes = 25 * 1024 * 1024;
const int _kMaxRedirectHops = 6;
const int _kMinXmlBodyChars = 800;
const Duration _kConnectTimeout = Duration(seconds: 15);
const Duration _kRequestTimeout = Duration(seconds: 25);
const String _kUserAgent =
    'skim.sci-desktop/1.0 (Academic literature client; campus VPN fetch)';

class VpnFetchOutcome {
  const VpnFetchOutcome({
    required this.workId,
    required this.fetched,
    this.bytes,
    this.isPdf = true,
    this.source = 'bibsam_institutional',
    this.detail = '',
    this.skipReason,
  });

  final String workId;
  final bool fetched;
  final Uint8List? bytes;
  final bool isPdf;
  final String source;
  final String detail;
  final String? skipReason;
}

bool get isNativeVpnFetchSupported => true;

class _HttpFetchResponse {
  const _HttpFetchResponse({
    required this.statusCode,
    required this.bytes,
    required this.contentType,
    required this.finalUri,
    this.error,
  });

  final int statusCode;
  final Uint8List bytes;
  final String contentType;
  final Uri finalUri;
  final String? error;
}

bool _isPdfBytes(Uint8List bytes) {
  return bytes.length >= 4 &&
      bytes[0] == 0x25 && // %
      bytes[1] == 0x50 && // P
      bytes[2] == 0x44 && // D
      bytes[3] == 0x46; // F
}

bool _isHtmlPayload(String contentType, Uint8List bytes) {
  final lowerCt = contentType.toLowerCase();
  if (lowerCt.contains('text/html') || lowerCt.contains('application/xhtml')) {
    return true;
  }
  final prefixLen = bytes.length < 256 ? bytes.length : 256;
  if (prefixLen == 0) return false;
  final prefix =
      utf8.decode(bytes.sublist(0, prefixLen), allowMalformed: true).trimLeft().toLowerCase();
  return prefix.startsWith('<!doctype html') || prefix.startsWith('<html');
}

String _cleanDoi(String raw) {
  return raw
      .trim()
      .replaceFirst(
        RegExp(r'^https?://(?:dx\.)?doi\.org/', caseSensitive: false),
        '',
      )
      .replaceFirst(RegExp(r'^doi:\s*', caseSensitive: false), '')
      .trim();
}

String _doiSuffix(String doi) {
  final idx = doi.indexOf('/');
  if (idx < 0 || idx + 1 >= doi.length) return '';
  return doi.substring(idx + 1);
}

String _cleanArxivId(String raw) {
  return raw
      .trim()
      .replaceFirst(
        RegExp(r'^https?://(?:export\.)?arxiv\.org/(?:abs|pdf)/', caseSensitive: false),
        '',
      )
      .replaceFirst(RegExp(r'^arxiv:\s*', caseSensitive: false), '')
      .replaceFirst(RegExp(r'\.pdf$', caseSensitive: false), '')
      .trim();
}

bool _isElsevierDoi(String doi) {
  final lower = doi.toLowerCase();
  return lower.startsWith('10.1016/') ||
      lower.startsWith('10.1006/') ||
      lower.startsWith('10.1053/') ||
      lower.startsWith('10.1067/');
}

bool _isWileyDoi(String doi) {
  final lower = doi.toLowerCase();
  return lower.startsWith('10.1002/') ||
      lower.startsWith('10.1111/') ||
      lower.startsWith('10.1034/') ||
      lower.startsWith('10.1046/');
}

bool _isSpringerNatureDoi(String doi) {
  final lower = doi.toLowerCase();
  return lower.startsWith('10.1007/') ||
      lower.startsWith('10.1038/') ||
      lower.startsWith('10.1057/') ||
      lower.startsWith('10.1186/') ||
      lower.startsWith('10.1140/');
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
      .replaceAll('&#xa0;', ' ');
}

/// Extracts readable Markdown body prose from Elsevier Full-Text XML or
/// EuropePMC / Springer JATS XML, returning empty string if too short or
/// abstract-only.
String _extractBodyMarkdownFromXml(String xml, {required bool isElsevier}) {
  if (isElsevier &&
      xml.contains('META_ABS') &&
      !xml.contains('<ce:sections') &&
      !xml.contains('<body')) {
    return '';
  }

  String bodyXml = '';
  final ceSectionsMatch = RegExp(
    r'<ce:sections[^>]*>([\s\S]*?)</ce:sections>',
    caseSensitive: false,
  ).firstMatch(xml);
  if (ceSectionsMatch != null) {
    bodyXml = ceSectionsMatch.group(1) ?? '';
  } else {
    final jatsBodyMatch = RegExp(
      r'<(?:book-)?body[^>]*>([\s\S]*?)</(?:book-)?body>',
      caseSensitive: false,
    ).firstMatch(xml);
    if (jatsBodyMatch != null) {
      bodyXml = jatsBodyMatch.group(1) ?? '';
    }
  }

  if (bodyXml.trim().isEmpty) return '';

  // Remove reference lists and figures noise when huge, keeping main text.
  var text = bodyXml
      .replaceAll(
        RegExp(
          r'<(?:ce:bibliography|ref-list|ce:biography|fn-group)[^>]*>[\s\S]*?</(?:ce:bibliography|ref-list|ce:biography|fn-group)>',
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(
        RegExp(r'<(?:ce:section-title|title)[^>]*>', caseSensitive: false),
        '\n\n## ',
      )
      .replaceAll(
        RegExp(r'</(?:ce:section-title|title)>', caseSensitive: false),
        '\n\n',
      )
      .replaceAll(
        RegExp(r'<(?:ce:para|p)(?:\s[^>]*)?>', caseSensitive: false),
        '\n\n',
      )
      .replaceAll(
        RegExp(r'</(?:ce:para|p)>', caseSensitive: false),
        '\n',
      )
      .replaceAll(RegExp(r'<[^>]+>'), ' ');

  text = _decodeXmlEntities(text)
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();

  if (text.length < _kMinXmlBodyChars) return '';
  return text;
}

/// Performs a GET request with manual hop-by-hop redirects (max 6 hops) and
/// strictly host-scoped publisher TDM credentials re-evaluated on every hop.
Future<_HttpFetchResponse> _getWithHostScopedCredentials(
  HttpClient client, {
  required Uri initialUri,
  required String accept,
  required LocalTdmCredentials credentials,
}) async {
  var currentUri = initialUri;

  for (var hop = 0; hop <= _kMaxRedirectHops; hop++) {
    final host = currentUri.host.toLowerCase();
    var targetUri = currentUri;

    // Strictly scope Springer API key query parameter to api.springernature.com.
    final springerKey = credentials.springerApiKey.trim();
    if (host == 'api.springernature.com') {
      if (springerKey.isNotEmpty &&
          !targetUri.queryParameters.containsKey('api_key')) {
        final params = Map<String, String>.from(targetUri.queryParameters);
        params['api_key'] = springerKey;
        targetUri = targetUri.replace(queryParameters: params);
      }
    } else if (targetUri.queryParameters.keys
        .any((String k) => k.toLowerCase() == 'api_key')) {
      final params = Map<String, String>.from(targetUri.queryParameters)
        ..removeWhere((String k, String _) => k.toLowerCase() == 'api_key');
      targetUri = targetUri.replace(
        queryParameters: params.isEmpty ? null : params,
      );
    }

    try {
      final request = await client.getUrl(targetUri).timeout(_kRequestTimeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.userAgentHeader, _kUserAgent);
      request.headers.set(HttpHeaders.acceptHeader, accept);

      // Strictly scope Elsevier headers to api.elsevier.com ONLY.
      if (host == 'api.elsevier.com') {
        final elsKey = credentials.elsevierApiKey.trim();
        final elsToken = credentials.elsevierInstToken.trim();
        if (elsKey.isNotEmpty) {
          request.headers.set('X-ELS-APIKey', elsKey);
        }
        if (elsToken.isNotEmpty) {
          request.headers.set('X-ELS-Insttoken', elsToken);
        }
      }

      // Strictly scope Wiley TDM token to api.wiley.com ONLY.
      if (host == 'api.wiley.com') {
        final wileyToken = credentials.wileyTdmToken.trim();
        if (wileyToken.isNotEmpty) {
          request.headers.set('Wiley-TDM-Client-Token', wileyToken);
        }
      }

      final response = await request.close().timeout(_kRequestTimeout);
      final status = response.statusCode;

      if (status >= 300 && status < 400) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>();
        if (location == null || location.trim().isEmpty) {
          return _HttpFetchResponse(
            statusCode: status,
            bytes: Uint8List(0),
            contentType: '',
            finalUri: targetUri,
            error: 'Redirect without Location header (HTTP $status).',
          );
        }
        final nextUri = targetUri.resolve(location.trim());
        if (nextUri.scheme != 'http' && nextUri.scheme != 'https') {
          return _HttpFetchResponse(
            statusCode: status,
            bytes: Uint8List(0),
            contentType: '',
            finalUri: targetUri,
            error: 'Blocked non-HTTP redirect scheme (${nextUri.scheme}).',
          );
        }
        currentUri = nextUri;
        continue;
      }

      final contentLength = response.contentLength;
      if (contentLength > _kMaxDownloadBytes) {
        await response.drain<void>();
        return _HttpFetchResponse(
          statusCode: status,
          bytes: Uint8List(0),
          contentType: response.headers.contentType?.toString() ?? '',
          finalUri: targetUri,
          error: 'Payload exceeds 25 MB limit.',
        );
      }

      final builder = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in response.timeout(_kRequestTimeout)) {
        total += chunk.length;
        if (total > _kMaxDownloadBytes) {
          return _HttpFetchResponse(
            statusCode: status,
            bytes: Uint8List(0),
            contentType: response.headers.contentType?.toString() ?? '',
            finalUri: targetUri,
            error: 'Payload exceeded 25 MB limit during download.',
          );
        }
        builder.add(chunk);
      }

      return _HttpFetchResponse(
        statusCode: status,
        bytes: builder.takeBytes(),
        contentType: response.headers.contentType?.toString() ?? '',
        finalUri: targetUri,
      );
    } on TimeoutException {
      return _HttpFetchResponse(
        statusCode: 0,
        bytes: Uint8List(0),
        contentType: '',
        finalUri: targetUri,
        error: 'Request timed out.',
      );
    } catch (err) {
      return _HttpFetchResponse(
        statusCode: 0,
        bytes: Uint8List(0),
        contentType: '',
        finalUri: targetUri,
        error: err.toString(),
      );
    }
  }

  return _HttpFetchResponse(
    statusCode: 0,
    bytes: Uint8List(0),
    contentType: '',
    finalUri: currentUri,
    error: 'Too many redirects (>$_kMaxRedirectHops).',
  );
}

String? _skipReasonForStatus(int statusCode, String label) {
  return switch (statusCode) {
    401 || 403 => '$label denied access (HTTP $statusCode).',
    429 => '$label rate-limited (HTTP 429).',
    503 => '$label temporarily unavailable (HTTP 503).',
    _ => null,
  };
}

Future<VpnFetchOutcome> fetchWorkFulltextOverVpn({
  required Work work,
  required LocalTdmCredentials credentials,
  String unpaywallEmail = '',
}) async {
  final client = HttpClient()..connectionTimeout = _kConnectTimeout;
  final attempts = <String>[];
  String? lastSkipReason;

  Future<VpnFetchOutcome?> tryDownloadPdf({
    required Uri uri,
    required String label,
    required String source,
  }) async {
    final resp = await _getWithHostScopedCredentials(
      client,
      initialUri: uri,
      accept: 'application/pdf,application/octet-stream;q=0.9,*/*;q=0.5',
      credentials: credentials,
    );
    if (resp.error != null) {
      attempts.add('$label: ${resp.error}');
      return null;
    }
    final statusSkip = _skipReasonForStatus(resp.statusCode, label);
    if (statusSkip != null) {
      attempts.add(statusSkip);
      lastSkipReason = statusSkip;
      return null;
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      attempts.add('$label: HTTP ${resp.statusCode}');
      return null;
    }
    if (_isHtmlPayload(resp.contentType, resp.bytes)) {
      attempts.add('$label: returned HTML landing page');
      lastSkipReason = '$label returned an HTML page instead of a PDF.';
      return null;
    }
    if (!_isPdfBytes(resp.bytes)) {
      attempts.add('$label: invalid PDF header');
      return null;
    }
    return VpnFetchOutcome(
      workId: work.id,
      fetched: true,
      bytes: resp.bytes,
      isPdf: true,
      source: source,
      detail: 'Downloaded PDF via $label (${resp.bytes.length} bytes).',
    );
  }

  try {
    final doi = work.doi != null ? _cleanDoi(work.doi!) : '';
    final encodedDoi = doi.isNotEmpty ? Uri.encodeComponent(doi) : '';
    final arxivId = work.arxivId != null ? _cleanArxivId(work.arxivId!) : '';
    final email = unpaywallEmail.trim();

    // 1. arXiv PDF
    if (arxivId.isNotEmpty) {
      final arxivUri = Uri.tryParse('https://arxiv.org/pdf/$arxivId.pdf');
      if (arxivUri != null) {
        final hit = await tryDownloadPdf(
          uri: arxivUri,
          label: 'arXiv',
          source: 'arxiv_src',
        );
        if (hit != null) return hit;
      }
    }

    // 2. Elsevier TDM XML API (host-scoped X-ELS-APIKey / X-ELS-Insttoken)
    if (doi.isNotEmpty &&
        credentials.elsevierApiKey.trim().isNotEmpty &&
        _isElsevierDoi(doi)) {
      final elsUri = Uri.parse(
        'https://api.elsevier.com/content/article/doi/$encodedDoi?view=FULL',
      );
      final resp = await _getWithHostScopedCredentials(
        client,
        initialUri: elsUri,
        accept: 'text/xml, application/xml',
        credentials: credentials,
      );
      if (resp.error != null) {
        attempts.add('Elsevier API: ${resp.error}');
      } else {
        final skip = _skipReasonForStatus(resp.statusCode, 'Elsevier API');
        if (skip != null) {
          attempts.add(skip);
          lastSkipReason = skip;
        } else if (resp.statusCode >= 200 && resp.statusCode < 300) {
          if (_isHtmlPayload(resp.contentType, resp.bytes)) {
            attempts.add('Elsevier API: returned HTML login/error page');
            lastSkipReason =
                'Elsevier API returned HTML instead of XML (interactive auth required).';
          } else {
            final xml = utf8.decode(resp.bytes, allowMalformed: true);
            final md = _extractBodyMarkdownFromXml(xml, isElsevier: true);
            if (md.isNotEmpty) {
              final fullMd = '# ${work.title}\n\n$md';
              final bytes = Uint8List.fromList(utf8.encode(fullMd));
              return VpnFetchOutcome(
                workId: work.id,
                fetched: true,
                bytes: bytes,
                isPdf: false,
                source: 'bibsam_institutional',
                detail:
                    'Fetched full-text XML via Elsevier TDM API (${md.length} chars).',
              );
            }
            attempts.add('Elsevier API: abstract-only (META_ABS) or short body');
            lastSkipReason =
                'Elsevier API returned abstract-only content (META_ABS).';
          }
        } else {
          attempts.add('Elsevier API: HTTP ${resp.statusCode}');
        }
      }
    }

    // 3. Wiley TDM API (host-scoped Wiley-TDM-Client-Token)
    if (doi.isNotEmpty &&
        credentials.wileyTdmToken.trim().isNotEmpty &&
        _isWileyDoi(doi)) {
      final wileyUri = Uri.parse(
        'https://api.wiley.com/onlinelibrary/tdm/v1/articles/$encodedDoi',
      );
      final hit = await tryDownloadPdf(
        uri: wileyUri,
        label: 'Wiley TDM API',
        source: 'bibsam_institutional',
      );
      if (hit != null) return hit;
    }

    // 4. Springer Nature OpenAccess JATS API (host-scoped api_key param)
    if (doi.isNotEmpty &&
        credentials.springerApiKey.trim().isNotEmpty &&
        _isSpringerNatureDoi(doi)) {
      final springerUri = Uri.parse(
        'https://api.springernature.com/openaccess/jats',
      ).replace(
        queryParameters: <String, String>{
          'q': 'doi:$doi',
        },
      );
      final resp = await _getWithHostScopedCredentials(
        client,
        initialUri: springerUri,
        accept: 'application/xml, text/xml',
        credentials: credentials,
      );
      if (resp.error != null) {
        attempts.add('Springer API: ${resp.error}');
      } else if (resp.statusCode >= 200 && resp.statusCode < 300) {
        if (_isHtmlPayload(resp.contentType, resp.bytes)) {
          attempts.add('Springer API: returned HTML login/error page');
        } else {
          final xml = utf8.decode(resp.bytes, allowMalformed: true);
          final md = _extractBodyMarkdownFromXml(xml, isElsevier: false);
          if (md.isNotEmpty) {
            final fullMd = '# ${work.title}\n\n$md';
            return VpnFetchOutcome(
              workId: work.id,
              fetched: true,
              bytes: Uint8List.fromList(utf8.encode(fullMd)),
              isPdf: false,
              source: 'bibsam_institutional',
              detail:
                  'Fetched JATS XML via Springer Nature API (${md.length} chars).',
            );
          }
          attempts.add('Springer API: no full-text JATS body');
        }
      } else {
        attempts.add('Springer API: HTTP ${resp.statusCode}');
      }
    }

    // 5. EuropePMC JATS / book XML (supports both PMC and PPR preprint IDs)
    Future<VpnFetchOutcome?> tryEuropePmcByDoi(String targetDoi) async {
      final candidateIds = <String>[];
      final seenIds = <String>{};
      void addCandidateId(String? raw) {
        if (raw == null) return;
        final upper = raw.trim().toUpperCase();
        if (upper.isEmpty) return;
        if (RegExp(r'^(?:PMC|PPR)\d+$').hasMatch(upper) &&
            seenIds.add(upper)) {
          candidateIds.add(upper);
        }
      }

      if (targetDoi == doi) {
        addCandidateId(work.metadata['pmcid']?.toString());
        addCandidateId(work.metadata['epmc_id']?.toString());
        addCandidateId(work.metadata['ppr_id']?.toString());
      }

      if (candidateIds.isEmpty && targetDoi.isNotEmpty) {
        final searchUri = Uri.parse(
          'https://www.ebi.ac.uk/europepmc/webservices/rest/search',
        ).replace(
          queryParameters: <String, String>{
            'query': 'DOI:"$targetDoi"',
            'format': 'json',
            'pageSize': '3',
          },
        );
        final searchResp = await _getWithHostScopedCredentials(
          client,
          initialUri: searchUri,
          accept: 'application/json',
          credentials: credentials,
        );
        if (searchResp.error == null &&
            searchResp.statusCode >= 200 &&
            searchResp.statusCode < 300) {
          try {
            final decoded = jsonDecode(utf8.decode(searchResp.bytes));
            if (decoded is Map<String, dynamic>) {
              final resultList = decoded['resultList'];
              final results = resultList is Map<String, dynamic>
                  ? resultList['result']
                  : null;
              if (results is List<Object?>) {
                for (final entry in results) {
                  if (entry is! Map<String, dynamic>) continue;
                  addCandidateId(entry['pmcid']?.toString());
                  final src = entry['source']?.toString().toUpperCase() ?? '';
                  final rawId = entry['id']?.toString() ?? '';
                  if (src == 'PPR' || rawId.toUpperCase().startsWith('PPR')) {
                    addCandidateId(rawId);
                  }
                }
              }
            }
          } catch (_) {
            attempts.add('EuropePMC search: malformed JSON');
          }
        }
      }

      for (final cid in candidateIds) {
        final encId = Uri.encodeComponent(cid);
        final xmlUris = cid.startsWith('PPR')
            ? <Uri>[
                Uri.parse(
                  'https://www.ebi.ac.uk/europepmc/webservices/rest/$encId/fullTextXML',
                ),
                Uri.parse(
                  'https://www.ebi.ac.uk/europepmc/webservices/rest/PPR/$encId/fullTextXML',
                ),
                Uri.parse(
                  'https://www.ebi.ac.uk/europepmc/webservices/rest/$encId/bookXML',
                ),
              ]
            : <Uri>[
                Uri.parse(
                  'https://www.ebi.ac.uk/europepmc/webservices/rest/$encId/fullTextXML',
                ),
              ];
        for (final epmcUri in xmlUris) {
          final resp = await _getWithHostScopedCredentials(
            client,
            initialUri: epmcUri,
            accept: 'application/xml, text/xml',
            credentials: credentials,
          );
          if (resp.error == null &&
              resp.statusCode >= 200 &&
              resp.statusCode < 300) {
            if (_isHtmlPayload(resp.contentType, resp.bytes)) {
              attempts.add('EuropePMC ($cid): returned HTML instead of XML');
              continue;
            }
            final xml = utf8.decode(resp.bytes, allowMalformed: true);
            final md = _extractBodyMarkdownFromXml(xml, isElsevier: false);
            if (md.isNotEmpty) {
              final fullMd = '# ${work.title}\n\n$md';
              return VpnFetchOutcome(
                workId: work.id,
                fetched: true,
                bytes: Uint8List.fromList(utf8.encode(fullMd)),
                isPdf: false,
                source: 'epmc_xml',
                detail:
                    'Fetched full-text XML via Europe PMC ($cid, ${md.length} chars).',
              );
            }
          }
        }
      }
      return null;
    }

    final epmcHit = await tryEuropePmcByDoi(doi);
    if (epmcHit != null) return epmcHit;

    // 5b. bioRxiv / medRxiv official details API (jatsxml, published DOI, versioned PDF)
    final lowerVenue = (work.venue ?? '').toLowerCase();
    final lowerOa = (work.oaUrl ?? '').toLowerCase();
    final lowerServerMeta =
        work.metadata['server']?.toString().toLowerCase() ?? '';
    final lowerDoi = doi.toLowerCase();
    final isBiorxivLike = lowerDoi.startsWith('10.1101/') ||
        lowerDoi.startsWith('10.64898/') ||
        lowerVenue.contains('biorxiv') ||
        lowerVenue.contains('medrxiv') ||
        lowerOa.contains('biorxiv.org') ||
        lowerOa.contains('medrxiv.org') ||
        lowerServerMeta == 'biorxiv' ||
        lowerServerMeta == 'medrxiv';
    if (isBiorxivLike) {
      var preprintDoi = '';
      if (lowerDoi.startsWith('10.1101/') || lowerDoi.startsWith('10.64898/')) {
        preprintDoi = doi;
      } else {
        final m = RegExp(
          r'(10\.(?:1101|64898)/[^\s?#]+)',
          caseSensitive: false,
        ).firstMatch(work.oaUrl ?? '');
        if (m != null) {
          preprintDoi = m.group(1) ?? '';
        }
      }
      preprintDoi = preprintDoi
          .replaceFirst(
            RegExp(r'(?:v\d+)?(?:\.full(?:\.pdf)?)?$', caseSensitive: false),
            '',
          )
          .replaceFirst(RegExp(r'[.,;/)]+$'), '');

      if (preprintDoi.isNotEmpty) {
        final slashSafePreprintDoi =
            preprintDoi.split('/').map(Uri.encodeComponent).join('/');
        final preferMedrxiv = lowerVenue.contains('medrxiv') ||
            lowerOa.contains('medrxiv.org') ||
            lowerServerMeta == 'medrxiv';
        final servers = preferMedrxiv
            ? const <String>['medrxiv', 'biorxiv']
            : const <String>['biorxiv', 'medrxiv'];

        for (final server in servers) {
          final detailsUri = Uri.parse(
            'https://api.biorxiv.org/details/$server/$slashSafePreprintDoi/na/json',
          );
          final resp = await _getWithHostScopedCredentials(
            client,
            initialUri: detailsUri,
            accept: 'application/json',
            credentials: credentials,
          );
          if (resp.error != null ||
              resp.statusCode < 200 ||
              resp.statusCode >= 300) {
            continue;
          }
          try {
            final decoded = jsonDecode(utf8.decode(resp.bytes));
            if (decoded is! Map<String, dynamic>) continue;
            final collection = decoded['collection'];
            if (collection is! List<Object?> || collection.isEmpty) continue;
            final latest = collection.last;
            if (latest is! Map<String, dynamic>) continue;

            // (a) Official jatsxml URL
            final rawJats = latest['jatsxml']?.toString().trim() ?? '';
            final jatsUri = Uri.tryParse(rawJats);
            if (jatsUri != null &&
                (jatsUri.scheme == 'http' || jatsUri.scheme == 'https')) {
              final xmlResp = await _getWithHostScopedCredentials(
                client,
                initialUri: jatsUri,
                accept: 'application/xml, text/xml',
                credentials: credentials,
              );
              if (xmlResp.error == null &&
                  xmlResp.statusCode >= 200 &&
                  xmlResp.statusCode < 300 &&
                  !_isHtmlPayload(xmlResp.contentType, xmlResp.bytes)) {
                final xml = utf8.decode(xmlResp.bytes, allowMalformed: true);
                final md = _extractBodyMarkdownFromXml(xml, isElsevier: false);
                if (md.isNotEmpty) {
                  final fullMd = '# ${work.title}\n\n$md';
                  return VpnFetchOutcome(
                    workId: work.id,
                    fetched: true,
                    bytes: Uint8List.fromList(utf8.encode(fullMd)),
                    isPdf: false,
                    source: 'oa_pdf',
                    detail:
                        'Fetched JATS XML via $server API (${md.length} chars).',
                  );
                }
              }
            }

            // (b) Published peer-reviewed journal DOI via Europe PMC
            final rawPublished =
                _cleanDoi(latest['published']?.toString() ?? '');
            if (rawPublished.startsWith('10.') &&
                rawPublished.toLowerCase() != preprintDoi.toLowerCase()) {
              final pubHit = await tryEuropePmcByDoi(rawPublished);
              if (pubHit != null) return pubHit;
            }

            // (c) Versioned .full.pdf URL fallback
            final rawVer = latest['version']
                    ?.toString()
                    .trim()
                    .replaceFirst(RegExp(r'^[vV]'), '') ??
                '1';
            final version = RegExp(r'^\d+$').hasMatch(rawVer) ? rawVer : '1';
            final pdfUri = Uri.tryParse(
              'https://www.$server.org/content/${slashSafePreprintDoi}v$version.full.pdf',
            );
            if (pdfUri != null) {
              final hit = await tryDownloadPdf(
                uri: pdfUri,
                label: '$server PDF',
                source: 'oa_pdf',
              );
              if (hit != null) return hit;
            }
            break;
          } catch (_) {
            attempts.add('$server API: malformed JSON');
          }
        }
      }
    }

    // 6. Direct OA URL & Unpaywall PDF lookup
    final rawOaUrl = work.oaUrl?.trim() ?? '';
    if (rawOaUrl.isNotEmpty) {
      final oaUri = Uri.tryParse(rawOaUrl);
      if (oaUri != null && (oaUri.scheme == 'http' || oaUri.scheme == 'https')) {
        final hit = await tryDownloadPdf(
          uri: oaUri,
          label: 'OA URL',
          source: 'oa_pdf',
        );
        if (hit != null) return hit;
      }
    }

    if (doi.isNotEmpty && email.isNotEmpty) {
      final upwUri = Uri.parse(
        'https://api.unpaywall.org/v2/$encodedDoi',
      ).replace(queryParameters: <String, String>{'email': email});
      final resp = await _getWithHostScopedCredentials(
        client,
        initialUri: upwUri,
        accept: 'application/json',
        credentials: credentials,
      );
      if (resp.error == null && resp.statusCode >= 200 && resp.statusCode < 300) {
        try {
          final decoded = jsonDecode(utf8.decode(resp.bytes));
          if (decoded is Map<String, dynamic>) {
            final pdfUrls = <String>[];
            final best = decoded['best_oa_location'];
            if (best is Map<String, dynamic>) {
              final url = best['url_for_pdf']?.toString().trim() ?? '';
              if (url.isNotEmpty) pdfUrls.add(url);
            }
            final all = decoded['oa_locations'];
            if (all is List<Object?>) {
              for (final loc in all) {
                if (loc is Map<String, dynamic>) {
                  final url = loc['url_for_pdf']?.toString().trim() ?? '';
                  if (url.isNotEmpty && !pdfUrls.contains(url)) {
                    pdfUrls.add(url);
                  }
                }
              }
            }
            for (final urlStr in pdfUrls.take(3)) {
              final pdfUri = Uri.tryParse(urlStr);
              if (pdfUri == null ||
                  (pdfUri.scheme != 'http' && pdfUri.scheme != 'https')) {
                continue;
              }
              final hit = await tryDownloadPdf(
                uri: pdfUri,
                label: 'Unpaywall',
                source: 'oa_pdf',
              );
              if (hit != null) return hit;
            }
          }
        } catch (_) {
          attempts.add('Unpaywall: malformed JSON');
        }
      } else {
        attempts.add('Unpaywall: ${resp.error ?? "HTTP ${resp.statusCode}"}');
      }
    }

    // 7. Springer / Nature campus-IP PDF patterns
    if (doi.isNotEmpty && _isSpringerNatureDoi(doi)) {
      if (doi.toLowerCase().startsWith('10.1038/')) {
        final suffix = _doiSuffix(doi);
        if (suffix.isNotEmpty) {
          final natureUri = Uri.tryParse(
            'https://www.nature.com/articles/$suffix.pdf',
          );
          if (natureUri != null) {
            final hit = await tryDownloadPdf(
              uri: natureUri,
              label: 'Nature campus PDF',
              source: 'bibsam_institutional',
            );
            if (hit != null) return hit;
          }
        }
      } else {
        final slashSafeDoi = doi.split('/').map(Uri.encodeComponent).join('/');
        final springerPdfUri = Uri.tryParse(
          'https://link.springer.com/content/pdf/$slashSafeDoi.pdf',
        );
        if (springerPdfUri != null) {
          final hit = await tryDownloadPdf(
            uri: springerPdfUri,
            label: 'Springer campus PDF',
            source: 'bibsam_institutional',
          );
          if (hit != null) return hit;
        }
      }
    }

    // 8. CrossRef TDM PDF links
    if (doi.isNotEmpty) {
      var crUri = Uri.parse('https://api.crossref.org/works/$encodedDoi');
      if (email.isNotEmpty) {
        crUri = crUri.replace(queryParameters: <String, String>{'mailto': email});
      }
      final resp = await _getWithHostScopedCredentials(
        client,
        initialUri: crUri,
        accept: 'application/json',
        credentials: credentials,
      );
      if (resp.error == null && resp.statusCode >= 200 && resp.statusCode < 300) {
        try {
          final decoded = jsonDecode(utf8.decode(resp.bytes));
          if (decoded is Map<String, dynamic>) {
            final message = decoded['message'];
            final links = message is Map<String, dynamic> ? message['link'] : null;
            if (links is List<Object?>) {
              var tried = 0;
              for (final entry in links) {
                if (tried >= 3) break;
                if (entry is! Map<String, dynamic>) continue;
                final ct =
                    entry['content-type']?.toString().toLowerCase() ?? '';
                if (!ct.contains('pdf')) continue;
                final urlStr = entry['URL']?.toString().trim() ?? '';
                final linkUri = Uri.tryParse(urlStr);
                if (linkUri == null ||
                    (linkUri.scheme != 'http' && linkUri.scheme != 'https')) {
                  continue;
                }
                tried++;
                final hit = await tryDownloadPdf(
                  uri: linkUri,
                  label: 'CrossRef TDM',
                  source: 'bibsam_institutional',
                );
                if (hit != null) return hit;
              }
            }
          }
        } catch (_) {
          attempts.add('CrossRef: malformed JSON');
        }
      } else {
        attempts.add('CrossRef: ${resp.error ?? "HTTP ${resp.statusCode}"}');
      }
    }

    // 9. Direct doi.org PDF content negotiation over campus VPN IP
    if (doi.isNotEmpty) {
      final doiUri = Uri.tryParse('https://doi.org/$doi');
      if (doiUri != null) {
        final hit = await tryDownloadPdf(
          uri: doiUri,
          label: 'DOI negotiation',
          source: 'bibsam_institutional',
        );
        if (hit != null) return hit;
      }
    }

    return VpnFetchOutcome(
      workId: work.id,
      fetched: false,
      detail: attempts.join(' | '),
      skipReason:
          lastSkipReason ?? 'No downloadable full text found over current network.',
    );
  } finally {
    client.close(force: true);
  }
}

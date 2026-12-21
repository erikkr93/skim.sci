import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:skim_sci/models/skim_models.dart';
import 'package:skim_sci/utils/pdf_doi_matcher.dart';

Uint8List _fakePdf(String body) {
  return Uint8List.fromList(latin1.encode('%PDF-1.7\n$body\n%%EOF\n'));
}

IncludedPaperItem _makePaper({
  required String id,
  required String title,
  String? doi,
  String? arxivId,
  String? oaUrl,
  List<Author> authors = const <Author>[],
  DateTime? publishedAt,
  FulltextSource fulltextSource = FulltextSource.none,
  Map<String, dynamic> metadata = const <String, dynamic>{},
}) {
  final now = DateTime.utc(2026, 12, 19);
  return IncludedPaperItem(
    candidate: AreaCandidate(
      id: 'cand-$id',
      areaId: 'area-1',
      workId: id,
      discoveredAt: now,
      work: Work(
        id: id,
        title: title,
        doi: doi,
        arxivId: arxivId,
        oaUrl: oaUrl,
        authors: authors,
        publishedAt: publishedAt,
        fulltextSource: fulltextSource,
        metadata: metadata,
        createdAt: now,
        updatedAt: now,
      ),
    ),
  );
}

void main() {
  group('matchPdfFilesToPapers', () {
    final papers = <IncludedPaperItem>[
      _makePaper(
        id: 'w-nature',
        title: 'Equivariant Flow Matching for Binder Design',
        doi: '10.1038/s41586-026-00001-x',
        authors: const <Author>[Author(name: 'Ada Lovelace')],
        publishedAt: DateTime.utc(2026, 5, 1),
      ),
      _makePaper(
        id: 'w-arxiv',
        title: 'Fast Latent Diffusion for Protein Backbones',
        arxivId: '2612.01234',
        oaUrl: 'https://arxiv.org/abs/2612.01234',
        authors: const <Author>[Author(name: 'Alan Turing')],
        publishedAt: DateTime.utc(2026, 12, 1),
      ),
      _makePaper(
        id: 'w-title',
        title: 'Self-Supervised Graph Networks for Enzyme Catalysis',
        doi: '10.1021/jacs.6b01234',
        authors: const <Author>[Author(name: 'Grace Hopper')],
        publishedAt: DateTime.utc(2026, 8, 15),
      ),
    ];

    test('matches exact DOI embedded in XMP metadata', () {
      const xmp = '''
<?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
<x:xmpmeta xmlns:x="adobe:ns:meta/">
  <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
    <rdf:Description xmlns:prism="http://prismstandard.org/namespaces/basic/2.0/"
                     xmlns:dc="http://purl.org/dc/elements/1.1/">
      <prism:doi>10.1038/s41586-026-00001-x</prism:doi>
      <dc:title><rdf:Alt><rdf:li xml:lang="x-default">Equivariant Flow Matching for Binder Design</rdf:li></rdf:Alt></dc:title>
    </rdf:Description>
  </rdf:RDF>
</x:xmpmeta>
''';
      final results = matchPdfFilesToPapers(
        files: <PdfCandidateFile>[
          PdfCandidateFile(
            name: 'downloaded_article.pdf',
            bytes: _fakePdf(xmp),
          ),
        ],
        papers: papers,
      );

      expect(results, hasLength(1));
      final r = results.first;
      expect(r.isMatched, isTrue);
      expect(r.confidence, PdfMatchConfidence.exactDoi);
      expect(r.score, 1.0);
      expect(r.matchedPaper?.workId, 'w-nature');
      expect(r.detectedDoi, '10.1038/s41586-026-00001-x');
      expect(r.detectedTitle, 'Equivariant Flow Matching for Binder Design');
    });

    test('matches Nature/Springer DOI suffix from filename', () {
      final results = matchPdfFilesToPapers(
        files: <PdfCandidateFile>[
          PdfCandidateFile(
            name: 's41586-026-00001-x.pdf',
            bytes: _fakePdf('1 0 obj << /Type /Catalog >> endobj'),
          ),
        ],
        papers: papers,
      );

      expect(results, hasLength(1));
      final r = results.first;
      expect(r.isMatched, isTrue);
      expect(r.confidence, PdfMatchConfidence.doiSuffix);
      expect(r.matchedPaper?.workId, 'w-nature');
    });

    test('matches arXiv ID from filename with version suffix', () {
      final results = matchPdfFilesToPapers(
        files: <PdfCandidateFile>[
          PdfCandidateFile(
            name: '2612.01234v2.pdf',
            bytes: _fakePdf('1 0 obj << /Type /Catalog >> endobj'),
          ),
        ],
        papers: papers,
      );

      expect(results, hasLength(1));
      final r = results.first;
      expect(r.isMatched, isTrue);
      expect(r.confidence, PdfMatchConfidence.exactArxiv);
      expect(r.matchedPaper?.workId, 'w-arxiv');
      expect(r.detectedArxivId, '2612.01234');
    });

    test('matches fuzzy title from PDF Info dictionary', () {
      const pdfInfo =
          '1 0 obj << /Title (Self-Supervised Graph Networks for Enzyme Catalysis) >> endobj\nHopper 2026';
      final results = matchPdfFilesToPapers(
        files: <PdfCandidateFile>[
          PdfCandidateFile(
            name: 'scan_042.pdf',
            bytes: _fakePdf(pdfInfo),
          ),
        ],
        papers: papers,
      );

      expect(results, hasLength(1));
      final r = results.first;
      expect(r.isMatched, isTrue);
      expect(r.confidence, PdfMatchConfidence.fuzzyTitle);
      expect(r.score, greaterThanOrEqualTo(0.45));
      expect(r.matchedPaper?.workId, 'w-title');
    });

    test('rejects invalid non-PDF bytes', () {
      final results = matchPdfFilesToPapers(
        files: <PdfCandidateFile>[
          PdfCandidateFile(
            name: 'paywall.pdf',
            bytes: Uint8List.fromList(utf8.encode('<!DOCTYPE html><html>Sign in</html>')),
          ),
        ],
        papers: papers,
      );

      expect(results, hasLength(1));
      final r = results.first;
      expect(r.isMatched, isFalse);
      expect(r.confidence, PdfMatchConfidence.invalidPdf);
      expect(r.matchedPaper, isNull);
    });

    test('deduplicates competing PDFs by keeping higher-confidence match', () {
      final results = matchPdfFilesToPapers(
        files: <PdfCandidateFile>[
          PdfCandidateFile(
            name: 's41586-026-00001-x.pdf',
            bytes: _fakePdf('1 0 obj << /Type /Catalog >> endobj'),
          ),
          PdfCandidateFile(
            name: 'exact.pdf',
            bytes: _fakePdf('<prism:doi>10.1038/s41586-026-00001-x</prism:doi>'),
          ),
        ],
        papers: papers,
      );

      expect(results[1].isMatched, isTrue);
      expect(results[1].confidence, PdfMatchConfidence.exactDoi);
      expect(results[1].matchedPaper?.workId, 'w-nature');
      expect(results[0].isMatched, isFalse);
      expect(results[0].confidence, PdfMatchConfidence.unmatched);
    });
  });

  group('InstitutionalAccessSettings', () {
    final now = DateTime.utc(2026, 12, 19);

    test('uses safe defaults on missing or blank JSON keys', () {
      final settings = InstitutionalAccessSettings.fromJson(<String, dynamic>{
        'institution_label': '   ',
        'proxy_prefix': '',
      });

      expect(settings.enabled, isTrue);
      expect(settings.institutionLabel, kDefaultInstitutionLabel);
      expect(settings.proxyPrefix, kDefaultChalmersProxyPrefix);
      expect(settings.unpaywallEmail, isEmpty);
      expect(settings.openButtonLabel, 'Open via Chalmers');
    });

    test('falls back to Open via Library when label is blank', () {
      const settings = InstitutionalAccessSettings(institutionLabel: '   ');
      expect(settings.openButtonLabel, 'Open via Library');
    });

    test('builds URL-encoded proxy URI for DOI works', () {
      const settings = InstitutionalAccessSettings();
      final work = Work(
        id: 'w1',
        title: 'Nature Paper',
        doi: 'https://doi.org/10.1038/s41586-026-00001-x',
        createdAt: now,
        updatedAt: now,
      );

      final uri = settings.proxyUriForWork(work);
      expect(
        uri.toString(),
        'https://proxy.lib.chalmers.se/login?url='
        '${Uri.encodeComponent('https://doi.org/10.1038/s41586-026-00001-x')}',
      );
    });

    test('skips arXiv URLs and avoids double-proxying', () {
      const settings = InstitutionalAccessSettings();
      final arxivWork = Work(
        id: 'w2',
        title: 'arXiv Preprint',
        arxivId: '2612.01234',
        oaUrl: 'https://arxiv.org/abs/2612.01234',
        createdAt: now,
        updatedAt: now,
      );
      final alreadyProxied = Work(
        id: 'w3',
        title: 'Already Proxied',
        oaUrl: 'https://proxy.lib.chalmers.se/login?url=https://example.org/p',
        createdAt: now,
        updatedAt: now,
      );

      expect(settings.proxyUriForWork(arxivWork), isNull);
      expect(settings.proxyUriForWork(alreadyProxied), isNull);
    });

    test('skips open-access preprint DOIs and bioRxiv/medRxiv hosts', () {
      const settings = InstitutionalAccessSettings();
      final biorxivLegacy = Work(
        id: 'w-bx1',
        title: 'bioRxiv 10.1101',
        doi: '10.1101/2024.08.27.609848',
        createdAt: now,
        updatedAt: now,
      );
      final biorxivNew = Work(
        id: 'w-bx2',
        title: 'bioRxiv 10.64898',
        doi: '10.64898/2026.08.12.744350',
        createdAt: now,
        updatedAt: now,
      );
      final arxivDoi = Work(
        id: 'w-ax-doi',
        title: 'arXiv DOI',
        doi: '10.48550/arXiv.2612.01234',
        createdAt: now,
        updatedAt: now,
      );
      final biorxivUrl = Work(
        id: 'w-bx-url',
        title: 'bioRxiv URL only',
        oaUrl: 'https://www.biorxiv.org/content/10.64898/2026.08.12.744350v1.full.pdf',
        createdAt: now,
        updatedAt: now,
      );
      final elsevierWork = Work(
        id: 'w-els',
        title: 'Elsevier Article',
        doi: '10.1016/j.cell.2026.01.001',
        createdAt: now,
        updatedAt: now,
      );

      expect(settings.proxyUriForWork(biorxivLegacy), isNull);
      expect(settings.proxyUriForWork(biorxivNew), isNull);
      expect(settings.proxyUriForWork(arxivDoi), isNull);
      expect(settings.proxyUriForWork(biorxivUrl), isNull);
      expect(
        settings.proxyUriForWork(elsevierWork).toString(),
        'https://proxy.lib.chalmers.se/login?url='
        '${Uri.encodeComponent('https://doi.org/10.1016/j.cell.2026.01.001')}',
      );
    });

    test('returns null when disabled and supports prefix without url=', () {
      final work = Work(
        id: 'w4',
        title: 'Publisher Work',
        oaUrl: 'https://example.org/paper',
        createdAt: now,
        updatedAt: now,
      );

      const disabled = InstitutionalAccessSettings(enabled: false);
      expect(disabled.proxyUriForWork(work), isNull);

      const rawPrefix = InstitutionalAccessSettings(
        proxyPrefix: 'https://ezproxy.example.edu/',
      );
      expect(
        rawPrefix.proxyUriForWork(work).toString(),
        'https://ezproxy.example.edu/https://example.org/paper',
      );
    });
  });
}

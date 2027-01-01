import 'dart:math' as math;
import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/llm_defaults.dart';
import '../models/skim_models.dart';
import '../widgets/pdf_export_options_dialog.dart';

/// Matches `[uuid]` or comma/semicolon-separated `[uuid1, uuid2]` lists.
final RegExp kPdfInlineUuidListRegex = RegExp(
  r'\[(\s*[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
  r'(?:\s*[,;]\s*[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})*\s*)\]',
);

final RegExp _kSingleUuidRegex = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

/// Sanitizes arbitrary Unicode text into Latin-1 (ISO-8859-1) safe text for
/// `package:pdf`'s built-in Helvetica Type 1 fonts without throwing or logging
/// missing-glyph warnings offline.
///
/// Preserves Latin-1 scientific punctuation such as `·` (U+00B7), `×` (U+00D7),
/// `§` (U+00A7), and accented Latin-1 characters, while replacing unsupported
/// dashes, ellipses, arrows, smart quotes, bullets, and stripping remaining
/// non-Latin-1 runes.
String sanitizePdfText(String input) {
  if (input.isEmpty) return input;
  final normalized = input
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll(RegExp(r' ?\u2014 ?'), ' - ') // em-dash —
      .replaceAll('\u2015', ' - ') // horizontal bar ―
      .replaceAll('\u2013', '-') // en-dash –
      .replaceAll('\u2012', '-') // figure dash ‒
      .replaceAll('\u2212', '-') // minus sign −
      .replaceAll('\u2026', '...') // ellipsis …
      .replaceAll('\u2194', '<->') // ↔
      .replaceAll('\u27F7', '<->') // ⟷
      .replaceAll('\u2192', '->') // →
      .replaceAll('\u2794', '->') // ➔
      .replaceAll('\u27F6', '->') // ⟶
      .replaceAll('\u2190', '<-') // ←
      .replaceAll('\u27F5', '<-') // ⟵
      .replaceAll('\u2022', '-') // bullet •
      .replaceAll('\u25E6', '-') // white bullet ◦
      .replaceAll('\u25AA', '-') // small square ▪
      .replaceAll('\u2018', "'") // ‘
      .replaceAll('\u2019', "'") // ’
      .replaceAll('\u201A', "'") // ‚
      .replaceAll('\u201B', "'") // ‛
      .replaceAll('\u2032', "'") // prime ′
      .replaceAll('\u201C', '"') // “
      .replaceAll('\u201D', '"') // ”
      .replaceAll('\u201E', '"') // „
      .replaceAll('\u201F', '"') // ‟
      .replaceAll('\u2033', '"') // double prime ″
      .replaceAll('\u2265', '>=') // ≥
      .replaceAll('\u2264', '<=') // ≤
      .replaceAll('\u2260', '!=') // ≠
      .replaceAll('\u2248', '~') // ≈
      .replaceAll('\u221E', 'inf') // ∞
      .replaceAll('\u03B1', 'alpha') // α
      .replaceAll('\u03B2', 'beta') // β
      .replaceAll('\u03B3', 'gamma') // γ
      .replaceAll('\u03B4', 'delta') // δ
      .replaceAll('\u0394', 'Delta') // Δ
      .replaceAll('\u03BC', 'u') // μ
      .replaceAll('\u00A0', ' ') // nbsp
      .replaceAll('\u00AD', '') // soft hyphen
      .replaceAll('\u200B', '') // zero-width space
      .replaceAll('\u200C', '') // zwnj
      .replaceAll('\u200D', '') // zwj
      .replaceAll('\uFEFF', ''); // bom

  final buffer = StringBuffer();
  for (final rune in normalized.runes) {
    final isAllowedControl = rune == 0x09 || rune == 0x0A;
    final isAsciiPrintable = rune >= 0x20 && rune <= 0x7E;
    final isLatin1Printable = rune >= 0xA1 && rune <= 0xFF;
    if (isAllowedControl || isAsciiPrintable || isLatin1Printable) {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString();
}

/// Assigns sequential 1-based numeric citation indices (`[1]`, `[2, 5]`) to
/// recognized `work_id` UUIDs across the monograph, frontier timeline, and
/// unified bibliography.
class AcademicCitationMapper {
  AcademicCitationMapper({Set<String>? knownWorkIds})
      : _knownWorkIds = knownWorkIds == null
            ? null
            : knownWorkIds
                .map((String id) => id.trim().toLowerCase())
                .where((String id) => id.isNotEmpty)
                .toSet();

  final Set<String>? _knownWorkIds;
  final Map<String, int> _indexByLowerId = <String, int>{};
  final Map<String, String> _canonicalIdByLower = <String, String>{};
  final List<String> _orderedWorkIds = <String>[];

  /// Ordered canonical work IDs in first-seen citation order (`[1]..[N]`).
  List<String> get orderedWorkIds =>
      List<String>.unmodifiable(_orderedWorkIds);

  /// Read-only mapping of canonical `work_id` -> 1-based citation number.
  Map<String, int> get numberByWorkId => Map<String, int>.unmodifiable(
        <String, int>{
          for (final entry in _indexByLowerId.entries)
            _canonicalIdByLower[entry.key]!: entry.value,
        },
      );

  /// Returns true when [workId] is recognized (or all UUIDs are accepted).
  bool isKnown(String workId) {
    final lower = workId.trim().toLowerCase();
    if (!_kSingleUuidRegex.hasMatch(lower)) return false;
    final known = _knownWorkIds;
    return known == null || known.contains(lower);
  }

  /// Registers [workId] and returns its 1-based citation number, or `null`
  /// if rejected by [knownWorkIds].
  int? registerWorkId(String workId) {
    final trimmed = workId.trim();
    final lower = trimmed.toLowerCase();
    if (lower.isEmpty) return null;
    final known = _knownWorkIds;
    if (known != null && !known.contains(lower)) return null;
    final existing = _indexByLowerId[lower];
    if (existing != null) return existing;
    final next = _orderedWorkIds.length + 1;
    _indexByLowerId[lower] = next;
    _canonicalIdByLower[lower] = trimmed;
    _orderedWorkIds.add(trimmed);
    return next;
  }

  /// Replaces inline `[uuid]` and `[uuid1, uuid2]` tokens in [input] with
  /// sequential numeric academic citations like `[1]` and `[2, 5]`.
  String replaceInlineCitations(String input) {
    if (input.isEmpty) return input;
    return input.replaceAllMapped(kPdfInlineUuidListRegex, (Match match) {
      final inner = match.group(1) ?? '';
      final rawIds = inner
          .split(RegExp(r'\s*[,;]\s*'))
          .map((String s) => s.trim())
          .where((String s) => s.isNotEmpty)
          .toList();
      final numbers = <int>[];
      final seenNumbers = <int>{};
      for (final rawId in rawIds) {
        final numVal = registerWorkId(rawId);
        if (numVal != null && seenNumbers.add(numVal)) {
          numbers.add(numVal);
        }
      }
      if (numbers.isEmpty) {
        return match.group(0) ?? '';
      }
      numbers.sort();
      return '[${numbers.join(', ')}]';
    });
  }
}

/// Pure helper mapping inline `[work_id]` tokens to numeric citations.
String mapInlineCitationsToNumeric(
  String text,
  AcademicCitationMapper mapper,
) {
  return mapper.replaceInlineCitations(text);
}

/// Builds a filesystem-safe PDF filename for an area dossier.
String buildAreaDossierFilename(String areaName, {DateTime? now}) {
  final slug = areaName
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');
  final safeSlug = slug.isEmpty ? 'research_area' : slug;
  final dateStr = DateFormat('yyyy-MM-dd').format((now ?? DateTime.now()).toLocal());
  return 'skim_dossier_${safeSlug}_$dateStr.pdf';
}

// --- Palette constants for print-grade PDF dossier ---

const PdfColor _kInk = PdfColor.fromInt(0xFF0F172A);
const PdfColor _kSlate = PdfColor.fromInt(0xFF334155);
const PdfColor _kMuted = PdfColor.fromInt(0xFF64748B);
const PdfColor _kBorder = PdfColor.fromInt(0xFFCBD5E1);
const PdfColor _kLightBorder = PdfColor.fromInt(0xFFE2E8F0);
const PdfColor _kPanelBg = PdfColor.fromInt(0xFFF8FAFC);
const PdfColor _kCoverBg = PdfColor.fromInt(0xFF0C1E33);
const PdfColor _kAccentTeal = PdfColor.fromInt(0xFF0E7490);
const PdfColor _kIndigo = PdfColor.fromInt(0xFF4338CA);
const PdfColor _kEmerald = PdfColor.fromInt(0xFF047857);
const PdfColor _kAmber = PdfColor.fromInt(0xFFB45309);
const PdfColor _kRose = PdfColor.fromInt(0xFFBE123C);
const PdfColor _kGold = PdfColor.fromInt(0xFFD97706);

const PdfColor _kQuadStrategic = PdfColor.fromInt(0xFFECFDF5);
const PdfColor _kQuadQuickWin = PdfColor.fromInt(0xFFF0F9FF);
const PdfColor _kQuadMoonshot = PdfColor.fromInt(0xFFFFFBEB);
const PdfColor _kQuadLow = PdfColor.fromInt(0xFFF8FAFC);

/// Deterministic collision-only micro-jitter offsets for Pareto plot nodes.
///
/// Sole occupants of a snapped `(feasibilityScore, impactScore)` coordinate
/// receive `(dx: 0.0, dy: 0.0)`. When 2+ questions share the exact same
/// snapped coordinate, each receives a deterministic offset on a circle with
/// radius `<= 0.07` and distinct evenly spaced angles so colliding nodes
/// separate cleanly without encroaching on adjacent half-step coordinates.
Map<String, ({double dx, double dy})> computeParetoCollisionOffsets(
  List<ScientificQuestion> plottedQuestions,
) {
  final groups = <(double, double), List<ScientificQuestion>>{};
  for (final q in plottedQuestions) {
    final f = snapParetoHalfStep(q.feasibilityScore);
    final i = snapParetoHalfStep(q.impactScore);
    if (f == null || i == null) continue;
    groups.putIfAbsent((f, i), () => <ScientificQuestion>[]).add(q);
  }

  const jitterRadius = 0.068;
  final offsets = <String, ({double dx, double dy})>{};
  for (final entry in groups.entries) {
    final group = entry.value;
    if (group.length == 1) {
      offsets[group.first.id] = (dx: 0.0, dy: 0.0);
      continue;
    }
    final sorted = List<ScientificQuestion>.from(group)
      ..sort(
        (ScientificQuestion a, ScientificQuestion b) => a.id.compareTo(b.id),
      );
    final (f, i) = entry.key;
    var hash = 0x811c9dc5;
    for (final code in '${f}_$i'.codeUnits) {
      hash ^= code;
      hash = (hash * 0x01000193) & 0x7FFFFFFF;
    }
    final baseAngle = ((hash % 360) / 360.0) * 2.0 * math.pi;
    final count = sorted.length;
    for (var idx = 0; idx < count; idx++) {
      final angle = baseAngle + (2.0 * math.pi * idx) / count;
      offsets[sorted[idx].id] = (
        dx: jitterRadius * math.cos(angle),
        dy: jitterRadius * math.sin(angle),
      );
    }
  }
  return offsets;
}

List<AreaSynthesisQuestion> _orderSynthesisQuestions(
  List<AreaSynthesisQuestion> questions,
) {
  final active = questions.where((AreaSynthesisQuestion q) => q.isActive).toList();
  active.sort((AreaSynthesisQuestion a, AreaSynthesisQuestion b) {
    final aCanon = kCanonicalMonographSections[a.key]?.sectionNumber ?? 999;
    final bCanon = kCanonicalMonographSections[b.key]?.sectionNumber ?? 999;
    if (aCanon != bCanon) return aCanon.compareTo(bCanon);
    final byOrder = a.displayOrder.compareTo(b.displayOrder);
    if (byOrder != 0) return byOrder;
    return a.createdAt.compareTo(b.createdAt);
  });
  return active;
}

String _formatDate(DateTime? dt) {
  if (dt == null) return 'n.d.';
  return DateFormat('yyyy-MM-dd').format(dt.toLocal());
}

String _formatDateTime(DateTime? dt) {
  if (dt == null) return 'Not yet synthesized';
  return DateFormat('yyyy-MM-dd HH:mm').format(dt.toLocal());
}

String _truncate(String value, int maxLength) {
  final clean = value.trim();
  if (clean.length <= maxLength) return clean;
  return '${clean.substring(0, math.max(0, maxLength - 3))}...';
}

/// Splits long prose into page-safe chunks at sentence, clause, or word
/// boundaries so no single non-spanning PDF widget can exceed page height.
List<String> splitPdfSafeChunks(String text, {int maxChars = 750}) {
  final clean = text.trim();
  if (clean.isEmpty) return const <String>[];
  if (clean.length <= maxChars) return <String>[clean];

  final chunks = <String>[];
  var remaining = clean;
  final minBreak = (maxChars * 0.4).round();
  while (remaining.length > maxChars) {
    final slice = remaining.substring(0, maxChars);
    var breakAt = slice.lastIndexOf('. ');
    if (breakAt >= minBreak) {
      breakAt += 1; // keep period with preceding chunk
    } else {
      breakAt = slice.lastIndexOf('; ');
      if (breakAt >= minBreak) {
        breakAt += 1;
      } else {
        breakAt = slice.lastIndexOf(' ');
        if (breakAt < minBreak) {
          breakAt = maxChars;
        }
      }
    }
    final part = remaining.substring(0, breakAt).trim();
    if (part.isNotEmpty) {
      chunks.add(part);
    }
    remaining = remaining.substring(breakAt).trimLeft();
  }
  if (remaining.isNotEmpty) {
    chunks.add(remaining);
  }
  return chunks;
}

/// Generates a 100% client-side vector PDF dossier for a research area.
Future<Uint8List> buildAreaPdfReport({
  required ScientificArea area,
  required PdfDossierOptions options,
  List<AreaSynthesisQuestion> synthesisQuestions =
      const <AreaSynthesisQuestion>[],
  Map<String, AreaSynthesisAnswer> synthesisAnswers =
      const <String, AreaSynthesisAnswer>{},
  List<ScientificQuestion> frontierQuestions = const <ScientificQuestion>[],
  List<IncludedPaperItem> includedPapers = const <IncludedPaperItem>[],
  List<AreaCandidate> excludedBoundaries = const <AreaCandidate>[],
  List<AreaExtractionQuestion> extractionQuestions =
      const <AreaExtractionQuestion>[],
  List<PaperQuestionAnswer> paperQuestionAnswers =
      const <PaperQuestionAnswer>[],
  DateTime? generatedAt,
}) async {
  final now = generatedAt ?? DateTime.now();
  final doc = pw.Document(
    title: sanitizePdfText('${area.name} - skim.sci Research Dossier'),
    author: 'skim.sci',
    creator: 'skim.sci client-side vector PDF exporter',
  );

  // Built-in Type 1 Helvetica fonts guarantee zero network fetches offline.
  final baseFont = pw.Font.helvetica();
  final boldFont = pw.Font.helveticaBold();
  final italicFont = pw.Font.helveticaOblique();
  final boldItalicFont = pw.Font.helveticaBoldOblique();
  final monoFont = pw.Font.courier();
  final monoBoldFont = pw.Font.courierBold();

  final pdfTheme = pw.ThemeData.withFont(
    base: baseFont,
    bold: boldFont,
    italic: italicFont,
    boldItalic: boldItalicFont,
  );

  final paperById = <String, IncludedPaperItem>{
    for (final item in includedPapers) item.workId: item,
  };
  final excludedByWorkId = <String, AreaCandidate>{
    for (final c in excludedBoundaries) c.workId: c,
  };

  // Allow citations to resolve to included papers or works attached to evidence.
  final knownWorkIds = <String>{
    for (final item in includedPapers) item.workId,
    for (final c in excludedBoundaries) c.workId,
    for (final q in frontierQuestions)
      for (final e in q.evidence) e.workId,
  };
  final citationMapper = AcademicCitationMapper(knownWorkIds: knownWorkIds);

  // Corpus telemetry
  final t1Count = includedPapers
      .where((IncludedPaperItem p) => p.corpusTier == CorpusTier.coreAnchor)
      .length;
  final t2Count = includedPapers
      .where(
        (IncludedPaperItem p) => p.corpusTier == CorpusTier.peripheralBridging,
      )
      .length;
  final fulltextCount = includedPapers
      .where((IncludedPaperItem p) => p.analysisDepth == AnalysisDepth.fullText)
      .length;

  // Ordered synthesis sections and answers
  final orderedSynthesis = _orderSynthesisQuestions(synthesisQuestions);
  String? provenanceModel;
  DateTime? latestAnswerTime;
  for (final q in orderedSynthesis) {
    final ans = synthesisAnswers[q.id];
    if (ans == null) continue;
    final model = ans.modelUsed?.trim();
    if (model != null && model.isNotEmpty) {
      provenanceModel ??= model;
    }
    if (latestAnswerTime == null || ans.generatedAt.isAfter(latestAnswerTime)) {
      latestAnswerTime = ans.generatedAt;
    }
  }

  // Flag Pareto hull & order active questions
  final flaggedQuestions =
      ScientificQuestion.computeParetoHullFlags(frontierQuestions);
  final activeQuestions = flaggedQuestions
      .where((ScientificQuestion q) => q.isActiveFrontier)
      .toList()
    ..sort((ScientificQuestion a, ScientificQuestion b) {
      if (a.isParetoNonDominated != b.isParetoNonDominated) {
        return a.isParetoNonDominated ? -1 : 1;
      }
      final byMom = b.momentumScore.compareTo(a.momentumScore);
      if (byMom != 0) return byMom;
      return a.createdAt.compareTo(b.createdAt);
    });
  final retiredQuestions = flaggedQuestions
      .where((ScientificQuestion q) => !q.isActiveFrontier)
      .toList()
    ..sort(
      (ScientificQuestion a, ScientificQuestion b) =>
          b.updatedAt.compareTo(a.updatedAt),
    );
  final pinnedCount =
      activeQuestions.where((ScientificQuestion q) => q.isPinned).length;

  final questionLabelById = <String, String>{};
  for (var i = 0; i < activeQuestions.length; i++) {
    questionLabelById[activeQuestions[i].id] = 'Q${i + 1}';
  }
  for (var i = 0; i < retiredQuestions.length; i++) {
    questionLabelById[retiredQuestions[i].id] = 'H${i + 1}';
  }

  final pageFormat = options.pageFormat.pdfPageFormat;
  final contentWidgets = <pw.Widget>[
    _buildCoverBanner(
      area: area,
      generatedAt: now,
      lastSynthesizedAt: area.lastSynthesizedAt ?? latestAnswerTime,
      provenanceModel: provenanceModel,
      t1Count: t1Count,
      t2Count: t2Count,
      fulltextCount: fulltextCount,
      activeQuestionCount: activeQuestions.length,
      pinnedCount: pinnedCount,
      monoFont: monoFont,
    ),
    pw.SizedBox(height: 16),
  ];

  // --- Part I: Area Decomposition Monograph ---
  if (options.includeAreaDecomposition) {
    contentWidgets.add(
      _buildPartHeader(
        kicker: 'PART I',
        title: 'Area Decomposition Monograph',
        subtitle:
            'Domain-level synthesis across Core Anchors (T1) and Peripheral / Partial Bridging works (T2).',
      ),
    );
    if (orderedSynthesis.isEmpty) {
      contentWidgets.add(
        _buildMutedNotice(
          'No active Area Decomposition sections were provided for this export.',
        ),
      );
    } else {
      var customIndex = 0;
      for (final q in orderedSynthesis) {
        final canonMeta = kCanonicalMonographSections[q.key];
        final badge = canonMeta != null
            ? '§${canonMeta.sectionNumber}'
            : 'C${++customIndex}';
        final title = canonMeta?.shortTitle ?? q.questionText;
        final ans = synthesisAnswers[q.id];
        contentWidgets.addAll(
          _buildMonographSectionWidgets(
            badge: badge,
            title: title,
            fullQuestionText: canonMeta != null ? q.questionText : null,
            answer: ans,
            citationMapper: citationMapper,
            monoFont: monoFont,
          ),
        );
        contentWidgets.add(pw.SizedBox(height: 10));
      }
    }
    contentWidgets.add(pw.SizedBox(height: 10));
  }

  // --- Part II: Vector Pareto Frontier Plot & Ranked Frontier Questions ---
  if (options.includeParetoAndFrontier) {
    contentWidgets.add(
      _buildPartHeader(
        kicker: 'PART II',
        title: 'Pareto Frontier & Active Research Agenda',
        subtitle:
            'Vector Impact × Feasibility frontier plot with non-dominated hull curve and ranked Q1-Q${activeQuestions.length} dossiers.',
      ),
    );
    final plotted = activeQuestions
        .where((ScientificQuestion q) => q.hasParetoCoordinates)
        .toList();
    if (plotted.isNotEmpty) {
      contentWidgets.add(
        _buildVectorParetoPlot(
          plottedQuestions: plotted,
          allActiveQuestions: activeQuestions,
          questionLabelById: questionLabelById,
          pageFormat: pageFormat,
          monoBoldFont: monoBoldFont,
        ),
      );
      contentWidgets.add(pw.SizedBox(height: 12));
    } else {
      contentWidgets.add(
        _buildMutedNotice(
          'No active frontier questions have Impact × Feasibility scores yet. Run xhigh Frontier synthesis to populate the Pareto plot.',
        ),
      );
      contentWidgets.add(pw.SizedBox(height: 8));
    }

    if (activeQuestions.isEmpty) {
      contentWidgets.add(
        _buildMutedNotice('No active frontier questions in this area.'),
      );
    } else {
      for (var i = 0; i < activeQuestions.length; i++) {
        final q = activeQuestions[i];
        final label = questionLabelById[q.id] ?? 'Q${i + 1}';
        contentWidgets.addAll(
          _buildFrontierQuestionWidgets(
            label: label,
            question: q,
            citationMapper: citationMapper,
            monoFont: monoFont,
            monoBoldFont: monoBoldFont,
          ),
        );
        contentWidgets.add(pw.SizedBox(height: 10));
      }
    }
    contentWidgets.add(pw.SizedBox(height: 8));
  }

  // --- Part III: Genealogy & Negative Boundaries ---
  if (options.includeGenealogyAndBoundaries) {
    contentWidgets.add(
      _buildPartHeader(
        kicker: 'PART III',
        title: 'Lineage Genealogy & Negative Boundaries',
        subtitle:
            'Question evolution edges, retired or dismissed hypotheses, and manually excluded scope boundaries.',
      ),
    );
    contentWidgets.addAll(
      _buildGenealogyAndBoundariesWidgets(
        allQuestions: flaggedQuestions,
        retiredQuestions: retiredQuestions,
        excludedBoundaries: excludedBoundaries,
        questionLabelById: questionLabelById,
        citationMapper: citationMapper,
        monoFont: monoFont,
      ),
    );
    contentWidgets.add(pw.SizedBox(height: 12));
  }

  // --- Optional Appendix: Per-Paper Extraction Matrix ---
  if (options.includeExtractionMatrix) {
    contentWidgets.add(
      _buildPartHeader(
        kicker: 'APPENDIX',
        title: 'Per-Paper Extraction Matrix',
        subtitle:
            'Structured extraction answers across included Core Anchor (T1) and Bridging (T2) papers.',
      ),
    );
    contentWidgets.addAll(
      _buildExtractionMatrixWidgets(
        includedPapers: includedPapers,
        extractionQuestions: extractionQuestions,
        paperQuestionAnswers: paperQuestionAnswers,
        citationMapper: citationMapper,
      ),
    );
    contentWidgets.add(pw.SizedBox(height: 12));
  }

  // Register any remaining included papers only if nothing was cited yet,
  // or keep bibliography strictly tied to cited works + extraction matrix.
  if (citationMapper.orderedWorkIds.isEmpty && includedPapers.isNotEmpty) {
    for (final p in includedPapers) {
      citationMapper.registerWorkId(p.workId);
    }
  }

  // --- Unified Hyperlinked Bibliography ---
  if (citationMapper.orderedWorkIds.isNotEmpty) {
    contentWidgets.add(
      _buildPartHeader(
        kicker: 'REFERENCES',
        title: 'Unified Bibliography (${citationMapper.orderedWorkIds.length})',
        subtitle:
            'Sequential numeric index tagged by corpus tier with clickable DOI / arXiv / source links.',
      ),
    );
    contentWidgets.addAll(
      _buildBibliographyWidgets(
        orderedWorkIds: citationMapper.orderedWorkIds,
        paperById: paperById,
        excludedByWorkId: excludedByWorkId,
        frontierQuestions: frontierQuestions,
        monoBoldFont: monoBoldFont,
      ),
    );
  }

  doc.addPage(
    pw.MultiPage(
      pageFormat: pageFormat,
      margin: const pw.EdgeInsets.fromLTRB(34, 34, 34, 36),
      theme: pdfTheme,
      maxPages: 200,
      header: (pw.Context ctx) {
        if (ctx.pageNumber == 1) return pw.SizedBox();
        return pw.Container(
          margin: const pw.EdgeInsets.only(bottom: 10),
          padding: const pw.EdgeInsets.only(bottom: 4),
          decoration: const pw.BoxDecoration(
            border: pw.Border(
              bottom: pw.BorderSide(color: _kLightBorder, width: 0.7),
            ),
          ),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: <pw.Widget>[
              pw.Text(
                sanitizePdfText(_truncate(area.name, 64)),
                style: pw.TextStyle(
                  fontSize: 7.5,
                  color: _kMuted,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
              pw.Text(
                'skim.sci Research Dossier',
                style: const pw.TextStyle(fontSize: 7.5, color: _kMuted),
              ),
            ],
          ),
        );
      },
      footer: (pw.Context ctx) {
        return pw.Container(
          margin: const pw.EdgeInsets.only(top: 8),
          padding: const pw.EdgeInsets.only(top: 4),
          decoration: const pw.BoxDecoration(
            border: pw.Border(
              top: pw.BorderSide(color: _kLightBorder, width: 0.7),
            ),
          ),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: <pw.Widget>[
              pw.Text(
                sanitizePdfText('Generated ${_formatDate(now)} · Local Vector Export'),
                style: const pw.TextStyle(fontSize: 7, color: _kMuted),
              ),
              pw.Text(
                'Page ${ctx.pageNumber} of ${ctx.pagesCount}',
                style: pw.TextStyle(
                  fontSize: 7,
                  color: _kMuted,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
            ],
          ),
        );
      },
      build: (pw.Context ctx) => contentWidgets,
    ),
  );

  return doc.save();
}

// --- Section Builders ---

pw.Widget _buildCoverBanner({
  required ScientificArea area,
  required DateTime generatedAt,
  required DateTime? lastSynthesizedAt,
  required String? provenanceModel,
  required int t1Count,
  required int t2Count,
  required int fulltextCount,
  required int activeQuestionCount,
  required int pinnedCount,
  required pw.Font monoFont,
}) {
  final provenanceLabel = provenanceModel != null
      ? '$provenanceModel (xhigh)'
      : 'xhigh on-demand';
  return pw.Container(
    padding: const pw.EdgeInsets.all(18),
    decoration: pw.BoxDecoration(
      color: _kCoverBg,
      borderRadius: pw.BorderRadius.circular(8),
    ),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: <pw.Widget>[
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: <pw.Widget>[
            pw.Text(
              'SKIM.SCI  ·  RESEARCH AREA DOSSIER',
              style: pw.TextStyle(
                font: monoFont,
                fontSize: 7.5,
                color: PdfColors.cyan200,
                letterSpacing: 1.0,
              ),
            ),
            pw.Text(
              sanitizePdfText(_formatDate(generatedAt)),
              style: pw.TextStyle(
                font: monoFont,
                fontSize: 7.5,
                color: PdfColors.grey300,
              ),
            ),
          ],
        ),
        pw.SizedBox(height: 8),
        pw.Text(
          sanitizePdfText(area.name),
          style: pw.TextStyle(
            fontSize: 20,
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.white,
          ),
        ),
        if (area.description.trim().isNotEmpty) ...<pw.Widget>[
          pw.SizedBox(height: 6),
          pw.Text(
            sanitizePdfText(_truncate(area.description.trim(), 550)),
            style: const pw.TextStyle(
              fontSize: 9,
              lineSpacing: 2.2,
              color: PdfColors.grey200,
            ),
          ),
        ],
        pw.SizedBox(height: 12),
        pw.Container(
          height: 0.7,
          color: const PdfColor.fromInt(0xFF284360),
        ),
        pw.SizedBox(height: 10),
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: <pw.Widget>[
            _buildCoverStat(
              label: 'QUESTION HORIZON',
              value: area.questionHorizon.label,
              sub: area.questionHorizon.subtitle.split('·').first.trim(),
            ),
            _buildCoverStat(
              label: 'CORPUS TIERS',
              value: 'T1: $t1Count · T2: $t2Count',
              sub: '$fulltextCount full-text analyzed',
            ),
            _buildCoverStat(
              label: 'FRONTIER PORTFOLIO',
              value: '$activeQuestionCount / 20 Active',
              sub: '$pinnedCount pinned',
            ),
            _buildCoverStat(
              label: 'PROVENANCE',
              value: _truncate(provenanceLabel, 24),
              sub: _formatDateTime(lastSynthesizedAt),
            ),
          ],
        ),
      ],
    ),
  );
}

pw.Widget _buildCoverStat({
  required String label,
  required String value,
  required String sub,
}) {
  return pw.Expanded(
    child: pw.Padding(
      padding: const pw.EdgeInsets.only(right: 8),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: <pw.Widget>[
          pw.Text(
            sanitizePdfText(label),
            style: const pw.TextStyle(
              fontSize: 6.2,
              color: PdfColors.cyan200,
              letterSpacing: 0.6,
            ),
          ),
          pw.SizedBox(height: 2),
          pw.Text(
            sanitizePdfText(value),
            style: pw.TextStyle(
              fontSize: 9,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.white,
            ),
          ),
          pw.Text(
            sanitizePdfText(sub),
            style: const pw.TextStyle(
              fontSize: 6.8,
              color: PdfColors.grey300,
            ),
          ),
        ],
      ),
    ),
  );
}

pw.Widget _buildPartHeader({
  required String kicker,
  required String title,
  required String subtitle,
}) {
  return pw.Container(
    margin: const pw.EdgeInsets.only(bottom: 10),
    padding: const pw.EdgeInsets.only(bottom: 5),
    decoration: const pw.BoxDecoration(
      border: pw.Border(
        bottom: pw.BorderSide(color: _kAccentTeal, width: 1.4),
      ),
    ),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: <pw.Widget>[
        pw.Text(
          sanitizePdfText(kicker),
          style: pw.TextStyle(
            fontSize: 7,
            fontWeight: pw.FontWeight.bold,
            color: _kAccentTeal,
            letterSpacing: 1.0,
          ),
        ),
        pw.SizedBox(height: 1),
        pw.Text(
          sanitizePdfText(title),
          style: pw.TextStyle(
            fontSize: 13.5,
            fontWeight: pw.FontWeight.bold,
            color: _kInk,
          ),
        ),
        pw.Text(
          sanitizePdfText(subtitle),
          style: const pw.TextStyle(fontSize: 7.8, color: _kMuted),
        ),
      ],
    ),
  );
}

pw.Widget _buildMutedNotice(String message) {
  return pw.Container(
    padding: const pw.EdgeInsets.all(10),
    decoration: pw.BoxDecoration(
      color: _kPanelBg,
      borderRadius: pw.BorderRadius.circular(5),
      border: pw.Border.all(color: _kLightBorder, width: 0.7),
    ),
    child: pw.Text(
      sanitizePdfText(message),
      style: pw.TextStyle(
        fontSize: 8.2,
        color: _kMuted,
        fontStyle: pw.FontStyle.italic,
      ),
    ),
  );
}

List<pw.Widget> _buildMonographSectionWidgets({
  required String badge,
  required String title,
  String? fullQuestionText,
  required AreaSynthesisAnswer? answer,
  required AcademicCitationMapper citationMapper,
  required pw.Font monoFont,
}) {
  final bodyMarkdown = answer?.answerMarkdown.trim() ?? '';
  final converted = bodyMarkdown.isEmpty
      ? ''
      : citationMapper.replaceInlineCitations(bodyMarkdown);

  // Also ensure any answer.citedWorkIds not inline are registered.
  final extraCitationNumbers = <int>[];
  if (answer != null) {
    final seen = <int>{};
    for (final wid in answer.citedWorkIds) {
      final n = citationMapper.registerWorkId(wid);
      if (n != null && seen.add(n)) {
        extraCitationNumbers.add(n);
      }
    }
    extraCitationNumbers.sort();
  }

  final safeTitle = _truncate(title, 180);
  final safeFullQ = fullQuestionText != null
      ? _truncate(fullQuestionText.trim(), 240)
      : null;

  final widgets = <pw.Widget>[
    pw.Container(
      padding: const pw.EdgeInsets.fromLTRB(9, 8, 9, 6),
      decoration: const pw.BoxDecoration(
        color: _kPanelBg,
        border: pw.Border(
          left: pw.BorderSide(color: _kAccentTeal, width: 3.0),
          top: pw.BorderSide(color: _kLightBorder, width: 0.7),
          right: pw.BorderSide(color: _kLightBorder, width: 0.7),
          bottom: pw.BorderSide(color: _kLightBorder, width: 0.5),
        ),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: <pw.Widget>[
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: <pw.Widget>[
              pw.Container(
                padding:
                    const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: pw.BoxDecoration(
                  color: _kAccentTeal,
                  borderRadius: pw.BorderRadius.circular(3),
                ),
                child: pw.Text(
                  sanitizePdfText(badge),
                  style: pw.TextStyle(
                    font: monoFont,
                    fontSize: 8,
                    fontWeight: pw.FontWeight.bold,
                    color: PdfColors.white,
                  ),
                ),
              ),
              pw.SizedBox(width: 7),
              pw.Expanded(
                child: pw.Text(
                  sanitizePdfText(safeTitle),
                  style: pw.TextStyle(
                    fontSize: 10.5,
                    fontWeight: pw.FontWeight.bold,
                    color: _kInk,
                  ),
                ),
              ),
            ],
          ),
          if (safeFullQ != null &&
              safeFullQ != title.trim()) ...<pw.Widget>[
            pw.SizedBox(height: 2),
            pw.Text(
              sanitizePdfText(safeFullQ),
              style: pw.TextStyle(
                fontSize: 7.4,
                color: _kMuted,
                fontStyle: pw.FontStyle.italic,
              ),
            ),
          ],
          if (answer != null) ...<pw.Widget>[
            pw.SizedBox(height: 3.5),
            pw.Text(
              sanitizePdfText(
                'T1 Core Anchors: ${answer.seedCount} · T2 Bridging: ${answer.priority2Count}'
                '${answer.modelUsed != null && answer.modelUsed!.trim().isNotEmpty ? ' · ${answer.modelUsed!.trim()}' : ''}'
                ' · Updated ${_formatDate(answer.generatedAt)}',
              ),
              style: pw.TextStyle(
                font: monoFont,
                fontSize: 6.7,
                color: _kMuted,
              ),
            ),
          ],
        ],
      ),
    ),
  ];

  const bodyGuide = pw.BoxDecoration(
    border: pw.Border(
      left: pw.BorderSide(color: _kLightBorder, width: 1.5),
    ),
  );

  if (converted.isEmpty) {
    widgets.add(
      pw.Container(
        decoration: bodyGuide,
        padding: const pw.EdgeInsets.fromLTRB(9, 5, 4, 4),
        child: pw.Text(
          'Not synthesized yet.',
          style: pw.TextStyle(
            fontSize: 8.2,
            color: _kMuted,
            fontStyle: pw.FontStyle.italic,
          ),
        ),
      ),
    );
  } else {
    final blocks = _buildPdfMarkdownBlocks(converted, monoFont: monoFont);
    for (final block in blocks) {
      widgets.add(
        pw.Container(
          decoration: bodyGuide,
          padding: const pw.EdgeInsets.only(left: 8, top: 1.5, bottom: 2.5),
          child: block,
        ),
      );
    }
  }

  if (extraCitationNumbers.isNotEmpty) {
    widgets.add(
      pw.Container(
        decoration: bodyGuide,
        padding: const pw.EdgeInsets.fromLTRB(8, 3, 4, 3),
        child: pw.Text(
          sanitizePdfText(
            'Cited references: [${extraCitationNumbers.join(', ')}]',
          ),
          style: pw.TextStyle(
            font: monoFont,
            fontSize: 7,
            color: _kSlate,
          ),
        ),
      ),
    );
  }

  return widgets;
}

List<pw.Widget> _buildPdfMarkdownBlocks(
  String markdown, {
  required pw.Font monoFont,
}) {
  final widgets = <pw.Widget>[];
  final lines = markdown.split('\n');
  for (final rawLine in lines) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty) {
      widgets.add(pw.SizedBox(height: 3));
      continue;
    }
    if (trimmed.startsWith('### ') ||
        trimmed.startsWith('## ') ||
        trimmed.startsWith('# ')) {
      final heading = trimmed.replaceFirst(RegExp(r'^#+\s+'), '');
      widgets.add(
        pw.Padding(
          padding: const pw.EdgeInsets.only(top: 3.5, bottom: 1.5),
          child: pw.Text(
            sanitizePdfText(_truncate(heading, 240)),
            style: pw.TextStyle(
              fontSize: 8.8,
              fontWeight: pw.FontWeight.bold,
              color: _kInk,
            ),
          ),
        ),
      );
      continue;
    }
    if (trimmed.startsWith('- ') || trimmed.startsWith('* ')) {
      final itemText = trimmed.substring(2).trim();
      final chunks = splitPdfSafeChunks(itemText, maxChars: 750);
      for (var i = 0; i < chunks.length; i++) {
        widgets.add(
          pw.Padding(
            padding: const pw.EdgeInsets.only(left: 6, bottom: 1.5),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: <pw.Widget>[
                pw.SizedBox(
                  width: 10,
                  child: i == 0
                      ? pw.Text(
                          '-',
                          style: pw.TextStyle(
                            fontSize: 8.2,
                            fontWeight: pw.FontWeight.bold,
                            color: _kAccentTeal,
                          ),
                        )
                      : pw.SizedBox(),
                ),
                pw.Expanded(
                  child: pw.RichText(
                    text: _parsePdfInlineSpans(chunks[i], monoFont: monoFont),
                  ),
                ),
              ],
            ),
          ),
        );
      }
      continue;
    }
    final chunks = splitPdfSafeChunks(trimmed, maxChars: 750);
    for (final chunk in chunks) {
      widgets.add(
        pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 2),
          child: pw.RichText(
            text: _parsePdfInlineSpans(chunk, monoFont: monoFont),
          ),
        ),
      );
    }
  }
  return widgets;
}

pw.TextSpan _parsePdfInlineSpans(
  String input, {
  required pw.Font monoFont,
  double fontSize = 8.2,
  PdfColor color = _kInk,
}) {
  final baseStyle = pw.TextStyle(
    fontSize: fontSize,
    color: color,
    lineSpacing: 1.8,
  );
  final boldStyle = baseStyle.copyWith(fontWeight: pw.FontWeight.bold);
  final codeStyle = baseStyle.copyWith(
    font: monoFont,
    fontSize: fontSize - 0.6,
    color: _kAccentTeal,
  );
  final pattern = RegExp(r'\*\*(.+?)\*\*|`([^`]+)`');
  final spans = <pw.InlineSpan>[];
  var lastEnd = 0;
  for (final match in pattern.allMatches(input)) {
    if (match.start > lastEnd) {
      spans.add(
        pw.TextSpan(
          text: sanitizePdfText(input.substring(lastEnd, match.start)),
          style: baseStyle,
        ),
      );
    }
    final boldText = match.group(1);
    final codeText = match.group(2);
    if (boldText != null) {
      spans.add(
        pw.TextSpan(text: sanitizePdfText(boldText), style: boldStyle),
      );
    } else if (codeText != null) {
      spans.add(
        pw.TextSpan(text: sanitizePdfText(codeText), style: codeStyle),
      );
    }
    lastEnd = match.end;
  }
  if (lastEnd < input.length) {
    spans.add(
      pw.TextSpan(
        text: sanitizePdfText(input.substring(lastEnd)),
        style: baseStyle,
      ),
    );
  }
  return pw.TextSpan(style: baseStyle, children: spans);
}

// --- Vector Area Pareto Frontier Plot ---

pw.Widget _buildVectorParetoPlot({
  required List<ScientificQuestion> plottedQuestions,
  required List<ScientificQuestion> allActiveQuestions,
  required Map<String, String> questionLabelById,
  required PdfPageFormat pageFormat,
  required pw.Font monoBoldFont,
}) {
  final plotWidth = pageFormat.width - 68.0 - 20.0; // margins + card padding
  const plotHeight = 225.0;
  const padLeft = 36.0;
  const padBottom = 30.0;
  const padTop = 14.0;
  const padRight = 18.0;

  final innerW = plotWidth - padLeft - padRight;
  final innerH = plotHeight - padTop - padBottom;

  double xFor(double feas) {
    final norm = ((feas - 0.6) / 4.8).clamp(0.0, 1.0);
    return padLeft + norm * innerW;
  }

  // Note: PdfGraphics origin is bottom-left, so larger impact has larger y.
  double yFor(double imp) {
    final norm = ((imp - 0.6) / 4.8).clamp(0.0, 1.0);
    return padBottom + norm * innerH;
  }

  final hullQuestions = ScientificQuestion.extractSortedParetoHull(
    allActiveQuestions,
  );
  final offsetsById = computeParetoCollisionOffsets(plottedQuestions);
  final jitteredById = <String, ({double x, double y, String label})>{};
  for (final q in plottedQuestions) {
    final j = offsetsById[q.id] ?? (dx: 0.0, dy: 0.0);
    final feas = snapParetoHalfStep(q.feasibilityScore) ?? q.feasibilityScore!;
    final imp = snapParetoHalfStep(q.impactScore) ?? q.impactScore!;
    final px = xFor(feas + j.dx);
    final py = yFor(imp + j.dy);
    jitteredById[q.id] = (x: px, y: py, label: questionLabelById[q.id] ?? 'Q');
  }

  final labelOverlays = <pw.Widget>[];
  for (final q in plottedQuestions) {
    final pt = jitteredById[q.id]!;
    // Convert bottom-up PDF coordinates to top-down Stack positioning.
    final topY = (plotHeight - pt.y) - 10.0;
    final leftX = pt.x + 8.0;
    final clampedLeft = leftX > plotWidth - 26.0 ? pt.x - 24.0 : leftX;
    labelOverlays.add(
      pw.Positioned(
        left: clampedLeft,
        top: topY.clamp(2.0, plotHeight - 14.0),
        child: pw.Text(
          sanitizePdfText(pt.label),
          style: pw.TextStyle(
            font: monoBoldFont,
            fontSize: 6.8,
            color: _kInk,
          ),
        ),
      ),
    );
  }

  return pw.Container(
    padding: const pw.EdgeInsets.all(10),
    decoration: pw.BoxDecoration(
      color: PdfColors.white,
      borderRadius: pw.BorderRadius.circular(5),
      border: pw.Border.all(color: _kBorder, width: 0.8),
    ),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: <pw.Widget>[
        pw.Text(
          'Vector Area Pareto Frontier (Feasibility × Impact)',
          style: pw.TextStyle(
            fontSize: 9.5,
            fontWeight: pw.FontWeight.bold,
            color: _kInk,
          ),
        ),
        pw.SizedBox(height: 2),
        pw.Text(
          'Non-dominated Pareto hull connects highest combined Feasibility and Impact questions. Marker radius scales with momentum.',
          style: const pw.TextStyle(fontSize: 7.2, color: _kMuted),
        ),
        pw.SizedBox(height: 6),
        pw.SizedBox(
          width: plotWidth,
          height: plotHeight,
          child: pw.Stack(
            children: <pw.Widget>[
              pw.CustomPaint(
                size: PdfPoint(plotWidth, plotHeight),
                painter: (PdfGraphics canvas, PdfPoint size) {
                  final midX = xFor(3.0);
                  final midY = yFor(3.0);
                  final x0 = xFor(0.6);
                  final x1 = xFor(5.4);
                  final y0 = yFor(0.6);
                  final y1 = yFor(5.4);

                  // Quadrant shading
                  canvas
                    ..setFillColor(_kQuadLow)
                    ..drawRect(x0, y0, midX - x0, midY - y0)
                    ..fillPath()
                    ..setFillColor(_kQuadQuickWin)
                    ..drawRect(midX, y0, x1 - midX, midY - y0)
                    ..fillPath()
                    ..setFillColor(_kQuadMoonshot)
                    ..drawRect(x0, midY, midX - x0, y1 - midY)
                    ..fillPath()
                    ..setFillColor(_kQuadStrategic)
                    ..drawRect(midX, midY, x1 - midX, y1 - midY)
                    ..fillPath();

                  // Grid lines (1..5)
                  canvas
                    ..setStrokeColor(_kLightBorder)
                    ..setLineWidth(0.5);
                  for (var v = 1; v <= 5; v++) {
                    final gx = xFor(v.toDouble());
                    final gy = yFor(v.toDouble());
                    canvas
                      ..moveTo(gx, y0)
                      ..lineTo(gx, y1)
                      ..strokePath()
                      ..moveTo(x0, gy)
                      ..lineTo(x1, gy)
                      ..strokePath();
                  }

                  // Subtle dashed minor half-step grid lines (1.5, 2.5, 3.5, 4.5)
                  canvas
                    ..setStrokeColor(_kLightBorder)
                    ..setLineWidth(0.35)
                    ..setLineDashPattern(<num>[2, 3]);
                  for (final v in const <double>[1.5, 2.5, 3.5, 4.5]) {
                    final gx = xFor(v);
                    final gy = yFor(v);
                    canvas
                      ..moveTo(gx, y0)
                      ..lineTo(gx, y1)
                      ..strokePath()
                      ..moveTo(x0, gy)
                      ..lineTo(x1, gy)
                      ..strokePath();
                  }
                  canvas.setLineDashPattern(<num>[]);

                  // Outer border / axes
                  canvas
                    ..setStrokeColor(_kSlate)
                    ..setLineWidth(0.9)
                    ..drawRect(x0, y0, x1 - x0, y1 - y0)
                    ..strokePath();

                  // Quadrant divider dashed lines at 3.0
                  canvas
                    ..setStrokeColor(_kBorder)
                    ..setLineWidth(0.7)
                    ..setLineDashPattern(<num>[3, 3])
                    ..moveTo(midX, y0)
                    ..lineTo(midX, y1)
                    ..strokePath()
                    ..moveTo(x0, midY)
                    ..lineTo(x1, midY)
                    ..strokePath()
                    ..setLineDashPattern(<num>[]);

                  // Non-dominated Pareto hull polyline
                  if (hullQuestions.length >= 2) {
                    canvas
                      ..setStrokeColor(_kEmerald)
                      ..setLineWidth(1.6)
                      ..setLineDashPattern(<num>[4, 2]);
                    final first = jitteredById[hullQuestions.first.id];
                    if (first != null) {
                      canvas.moveTo(first.x, first.y);
                      for (final hq in hullQuestions.skip(1)) {
                        final pt = jitteredById[hq.id];
                        if (pt != null) canvas.lineTo(pt.x, pt.y);
                      }
                      canvas.strokePath();
                    }
                    canvas.setLineDashPattern(<num>[]);
                  }

                  // Nodes
                  for (final q in plottedQuestions) {
                    final pt = jitteredById[q.id]!;
                    final radius = 4.2 + (q.momentumScore.clamp(0.0, 1.0) * 3.0);
                    final isBridge = q.tierProfile ==
                            QuestionTierProfile.t1T2Bridge ||
                        q.archetype == QuestionArchetype.paretoBridge;
                    final fillColor = isBridge
                        ? _kEmerald
                        : (q.tierProfile == QuestionTierProfile.t2Outward
                            ? _kAmber
                            : _kIndigo);

                    if (q.isPinned) {
                      canvas
                        ..setStrokeColor(_kGold)
                        ..setLineWidth(1.4)
                        ..drawEllipse(pt.x, pt.y, radius + 2.2, radius + 2.2)
                        ..strokePath();
                    }

                    if (isBridge) {
                      final r = radius + 0.8;
                      canvas
                        ..setFillColor(fillColor)
                        ..moveTo(pt.x, pt.y + r)
                        ..lineTo(pt.x + r, pt.y)
                        ..lineTo(pt.x, pt.y - r)
                        ..lineTo(pt.x - r, pt.y)
                        ..closePath()
                        ..fillPath()
                        ..setStrokeColor(PdfColors.white)
                        ..setLineWidth(0.7)
                        ..moveTo(pt.x, pt.y + r)
                        ..lineTo(pt.x + r, pt.y)
                        ..lineTo(pt.x, pt.y - r)
                        ..lineTo(pt.x - r, pt.y)
                        ..closePath()
                        ..strokePath();
                    } else {
                      canvas
                        ..setFillColor(fillColor)
                        ..drawEllipse(pt.x, pt.y, radius, radius)
                        ..fillPath()
                        ..setStrokeColor(PdfColors.white)
                        ..setLineWidth(0.7)
                        ..drawEllipse(pt.x, pt.y, radius, radius)
                        ..strokePath();
                    }
                  }
                },
              ),
              // Quadrant labels
              pw.Positioned(
                left: padLeft + 6,
                top: padTop + 4,
                child: pw.Text(
                  'MOONSHOTS',
                  style: const pw.TextStyle(fontSize: 6, color: _kAmber),
                ),
              ),
              pw.Positioned(
                right: padRight + 6,
                top: padTop + 4,
                child: pw.Text(
                  'STRATEGIC PARETO ZONE',
                  style: pw.TextStyle(
                    fontSize: 6,
                    fontWeight: pw.FontWeight.bold,
                    color: _kEmerald,
                  ),
                ),
              ),
              pw.Positioned(
                right: padRight + 6,
                bottom: padBottom + 4,
                child: pw.Text(
                  'QUICK WINS',
                  style: const pw.TextStyle(fontSize: 6, color: _kAccentTeal),
                ),
              ),
              // X ticks
              for (var v = 1; v <= 5; v++)
                pw.Positioned(
                  left: xFor(v.toDouble()) - 3,
                  bottom: padBottom - 12,
                  child: pw.Text(
                    '$v',
                    style: const pw.TextStyle(fontSize: 7, color: _kMuted),
                  ),
                ),
              // Y ticks
              for (var v = 1; v <= 5; v++)
                pw.Positioned(
                  left: padLeft - 12,
                  top: (plotHeight - yFor(v.toDouble())) - 4.5,
                  child: pw.Text(
                    '$v',
                    style: const pw.TextStyle(fontSize: 7, color: _kMuted),
                  ),
                ),
              // Axis titles
              pw.Positioned(
                left: padLeft + (innerW / 2) - 34,
                bottom: 2,
                child: pw.Text(
                  'Feasibility (1-5)',
                  style: pw.TextStyle(
                    fontSize: 7.5,
                    fontWeight: pw.FontWeight.bold,
                    color: _kSlate,
                  ),
                ),
              ),
              pw.Positioned(
                left: 0,
                top: plotHeight / 2 - 22,
                child: pw.Transform.rotateBox(
                  angle: math.pi / 2,
                  child: pw.Text(
                    'Impact (1-5)',
                    style: pw.TextStyle(
                      fontSize: 7.5,
                      fontWeight: pw.FontWeight.bold,
                      color: _kSlate,
                    ),
                  ),
                ),
              ),
              ...labelOverlays,
            ],
          ),
        ),
        pw.SizedBox(height: 6),
        pw.Wrap(
          spacing: 12,
          runSpacing: 4,
          children: <pw.Widget>[
            _buildLegendChip('T1 Core', _kIndigo),
            _buildLegendChip('T1 × T2 Bridge (diamond)', _kEmerald),
            _buildLegendChip('T2 Outward', _kAmber),
            _buildLegendChip('Pinned ring', _kGold),
            _buildLegendChip('Pareto hull (dashed)', _kEmerald),
          ],
        ),
      ],
    ),
  );
}

pw.Widget _buildLegendChip(String label, PdfColor color) {
  return pw.Row(
    mainAxisSize: pw.MainAxisSize.min,
    children: <pw.Widget>[
      pw.Container(
        width: 6,
        height: 6,
        decoration: pw.BoxDecoration(
          color: color,
          shape: pw.BoxShape.circle,
        ),
      ),
      pw.SizedBox(width: 4),
      pw.Text(
        sanitizePdfText(label),
        style: const pw.TextStyle(fontSize: 6.8, color: _kSlate),
      ),
    ],
  );
}

// --- Frontier Question Cards ---

List<pw.Widget> _buildFrontierQuestionWidgets({
  required String label,
  required ScientificQuestion question,
  required AcademicCitationMapper citationMapper,
  required pw.Font monoFont,
  required pw.Font monoBoldFont,
}) {
  final bridge = question.bridgeRecipe;
  final sortedEvidence = List<QuestionEvidenceItem>.from(question.evidence)
    ..sort((QuestionEvidenceItem a, QuestionEvidenceItem b) {
      final da = (a.workPublishedAt ?? a.createdAt).toUtc();
      final db = (b.workPublishedAt ?? b.createdAt).toUtc();
      return da.compareTo(db);
    });
  final accentColor =
      question.isParetoNonDominated ? _kEmerald : _kLightBorder;
  final evidenceGuide = pw.BoxDecoration(
    border: pw.Border(
      left: pw.BorderSide(
        color: accentColor,
        width: question.isParetoNonDominated ? 1.8 : 1.3,
      ),
    ),
  );

  final widgets = <pw.Widget>[
    pw.Container(
      padding: const pw.EdgeInsets.all(9),
      decoration: pw.BoxDecoration(
        color: PdfColors.white,
        borderRadius: pw.BorderRadius.circular(5),
        border: pw.Border.all(
          color: accentColor,
          width: question.isParetoNonDominated ? 1.1 : 0.7,
        ),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: <pw.Widget>[
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: <pw.Widget>[
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(
                  horizontal: 5.5,
                  vertical: 2,
                ),
                decoration: pw.BoxDecoration(
                  color: question.isParetoNonDominated ? _kEmerald : _kIndigo,
                  borderRadius: pw.BorderRadius.circular(3),
                ),
                child: pw.Text(
                  sanitizePdfText(label),
                  style: pw.TextStyle(
                    font: monoBoldFont,
                    fontSize: 7.5,
                    color: PdfColors.white,
                  ),
                ),
              ),
              pw.SizedBox(width: 7),
              pw.Expanded(
                child: pw.Text(
                  sanitizePdfText(_truncate(question.questionText, 420)),
                  style: pw.TextStyle(
                    fontSize: 9.4,
                    fontWeight: pw.FontWeight.bold,
                    color: _kInk,
                  ),
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 5),
          pw.Wrap(
            spacing: 5,
            runSpacing: 3,
            children: <pw.Widget>[
              _buildPdfTag(question.status.label, _kAccentTeal),
              if (question.isPinned) _buildPdfTag('Pinned', _kGold),
              if (question.isParetoNonDominated)
                _buildPdfTag('Pareto Frontier', _kEmerald),
              if (question.archetype != null)
                _buildPdfTag(question.archetype!.label, _kIndigo),
              if (question.tierProfile != null)
                _buildPdfTag(question.tierProfile!.label, _kSlate),
              _buildPdfTag(
                'Impact: ${formatParetoScore(question.impactScore)}/5',
                _kInk,
              ),
              _buildPdfTag(
                'Feasibility: ${formatParetoScore(question.feasibilityScore)}/5',
                _kInk,
              ),
              _buildPdfTag(
                'Momentum: ${question.momentumScore.toStringAsFixed(2)}',
                _kSlate,
              ),
            ],
          ),
          if (question.rationale != null &&
              question.rationale!.trim().isNotEmpty) ...<pw.Widget>[
            pw.SizedBox(height: 5),
            pw.Text(
              sanitizePdfText(_truncate(question.rationale!.trim(), 850)),
              style: const pw.TextStyle(
                fontSize: 7.9,
                lineSpacing: 1.6,
                color: _kSlate,
              ),
            ),
          ],
          if (question.unlockSummary != null &&
              question.unlockSummary!.trim().isNotEmpty) ...<pw.Widget>[
            pw.SizedBox(height: 4),
            pw.RichText(
              text: pw.TextSpan(
                style: const pw.TextStyle(fontSize: 7.7, color: _kInk),
                children: <pw.InlineSpan>[
                  pw.TextSpan(
                    text: 'Why Now / Unlocks: ',
                    style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
                  ),
                  pw.TextSpan(
                    text: sanitizePdfText(
                      _truncate(question.unlockSummary!.trim(), 500),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (question.firstWedge != null &&
              question.firstWedge!.trim().isNotEmpty) ...<pw.Widget>[
            pw.SizedBox(height: 3),
            pw.RichText(
              text: pw.TextSpan(
                style: const pw.TextStyle(fontSize: 7.7, color: _kInk),
                children: <pw.InlineSpan>[
                  pw.TextSpan(
                    text: 'First Wedge: ',
                    style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
                  ),
                  pw.TextSpan(
                    text: sanitizePdfText(
                      _truncate(question.firstWedge!.trim(), 500),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (bridge != null && bridge.isNotEmpty) ...<pw.Widget>[
            pw.SizedBox(height: 5),
            pw.Container(
              padding: const pw.EdgeInsets.all(6),
              decoration: pw.BoxDecoration(
                color: _kQuadStrategic,
                borderRadius: pw.BorderRadius.circular(4),
                border: pw.Border.all(
                  color: const PdfColor.fromInt(0xFFA7F3D0),
                  width: 0.7,
                ),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: <pw.Widget>[
                  pw.Text(
                    'CHASSIS × INTRUSION BRIDGE RECIPE',
                    style: pw.TextStyle(
                      font: monoBoldFont,
                      fontSize: 6.4,
                      color: _kEmerald,
                    ),
                  ),
                  if (bridge.t1Chassis.isNotEmpty)
                    pw.Text(
                      sanitizePdfText(
                        'T1 Chassis: ${_truncate(bridge.t1Chassis, 320)}',
                      ),
                      style: const pw.TextStyle(fontSize: 7.3, color: _kInk),
                    ),
                  if (bridge.t2Intrusion.isNotEmpty)
                    pw.Text(
                      sanitizePdfText(
                        'T2 Intrusion: ${_truncate(bridge.t2Intrusion, 320)}',
                      ),
                      style: const pw.TextStyle(fontSize: 7.3, color: _kInk),
                    ),
                  if (bridge.droppedLeap.isNotEmpty)
                    pw.Text(
                      sanitizePdfText(
                        'Dropped Leap: ${_truncate(bridge.droppedLeap, 320)}',
                      ),
                      style: const pw.TextStyle(fontSize: 7.3, color: _kSlate),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    ),
  ];

  if (sortedEvidence.isNotEmpty) {
    widgets.add(
      pw.Container(
        decoration: evidenceGuide,
        padding: const pw.EdgeInsets.fromLTRB(9, 4, 4, 2),
        child: pw.Text(
          'HINDSIGHT EVIDENCE TIMELINE (PUBLISHED_AT ORDER)',
          style: pw.TextStyle(
            font: monoBoldFont,
            fontSize: 6.3,
            color: _kMuted,
          ),
        ),
      ),
    );
    for (final ev in sortedEvidence) {
      widgets.add(
        pw.Container(
          decoration: evidenceGuide,
          padding: const pw.EdgeInsets.only(left: 9, right: 4),
          child: _buildEvidenceTimelineRow(
            ev: ev,
            citationMapper: citationMapper,
            monoFont: monoFont,
          ),
        ),
      );
    }
  }

  return widgets;
}

pw.Widget _buildEvidenceTimelineRow({
  required QuestionEvidenceItem ev,
  required AcademicCitationMapper citationMapper,
  required pw.Font monoFont,
}) {
  final citNum = citationMapper.registerWorkId(ev.workId);
  final citTag = citNum != null ? '[$citNum]' : '';
  final pubDate = ev.workPublishedAt != null
      ? '${ev.workPublishedAt!.year}'
      : 'n.d.';
  final tierLabel = ev.corpusTier != null
      ? (ev.corpusTier == CorpusTier.coreAnchor ? 'T1' : 'T2')
      : '';
  final note = sanitizePdfText(_truncate(ev.findingNote.trim(), 500));
  final shortAuthor = ev.work?.shortAuthorYearLabel() ?? '';

  return pw.Padding(
    padding: const pw.EdgeInsets.only(bottom: 2.2),
    child: pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: <pw.Widget>[
        pw.SizedBox(
          width: 44,
          child: pw.Text(
            sanitizePdfText('$pubDate $citTag'.trim()),
            style: pw.TextStyle(
              font: monoFont,
              fontSize: 6.8,
              color: _kAccentTeal,
            ),
          ),
        ),
        pw.Expanded(
          child: pw.RichText(
            text: pw.TextSpan(
              style: const pw.TextStyle(fontSize: 7.3, color: _kSlate),
              children: <pw.InlineSpan>[
                pw.TextSpan(
                  text: sanitizePdfText(
                    '${ev.evidenceRole.label}'
                    '${tierLabel.isNotEmpty ? ' · $tierLabel' : ''}'
                    '${shortAuthor.isNotEmpty ? ' ($shortAuthor)' : ''}: ',
                  ),
                  style: pw.TextStyle(
                    fontWeight: pw.FontWeight.bold,
                    color: _kInk,
                  ),
                ),
                pw.TextSpan(text: note),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

pw.Widget _buildPdfTag(String text, PdfColor color) {
  return pw.Container(
    padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
    decoration: pw.BoxDecoration(
      color: _kPanelBg,
      borderRadius: pw.BorderRadius.circular(3),
      border: pw.Border.all(color: _kBorder, width: 0.5),
    ),
    child: pw.Text(
      sanitizePdfText(text),
      style: pw.TextStyle(
        fontSize: 6.6,
        fontWeight: pw.FontWeight.bold,
        color: color,
      ),
    ),
  );
}

// --- Part III: Genealogy & Negative Boundaries ---

List<pw.Widget> _buildGenealogyAndBoundariesWidgets({
  required List<ScientificQuestion> allQuestions,
  required List<ScientificQuestion> retiredQuestions,
  required List<AreaCandidate> excludedBoundaries,
  required Map<String, String> questionLabelById,
  required AcademicCitationMapper citationMapper,
  required pw.Font monoFont,
}) {
  final uniqueEdges = <String, QuestionLineageEdge>{};
  for (final q in allQuestions) {
    for (final e in q.parentEdges) {
      uniqueEdges['${e.parentQuestionId}->${e.childQuestionId}'] = e;
    }
    for (final e in q.childEdges) {
      uniqueEdges['${e.parentQuestionId}->${e.childQuestionId}'] = e;
    }
  }
  final edges = uniqueEdges.values.toList()
    ..sort(
      (QuestionLineageEdge a, QuestionLineageEdge b) =>
          a.createdAt.compareTo(b.createdAt),
    );

  const guide = pw.BoxDecoration(
    border: pw.Border(
      left: pw.BorderSide(color: _kLightBorder, width: 1.5),
    ),
  );
  final children = <pw.Widget>[];

  if (edges.isNotEmpty) {
    children.add(
      pw.Container(
        decoration: guide,
        padding: const pw.EdgeInsets.fromLTRB(9, 2, 4, 3),
        child: pw.Text(
          'Lineage DAG Transitions (${edges.length})',
          style: pw.TextStyle(
            fontSize: 9,
            fontWeight: pw.FontWeight.bold,
            color: _kInk,
          ),
        ),
      ),
    );
    for (final e in edges) {
      final parentLbl = questionLabelById[e.parentQuestionId] ??
          _truncate(e.parentQuestionId, 8);
      final childLbl = questionLabelById[e.childQuestionId] ??
          _truncate(e.childQuestionId, 8);
      children.add(
        pw.Container(
          decoration: guide,
          padding: const pw.EdgeInsets.fromLTRB(9, 0, 4, 2.5),
          child: pw.Text(
            sanitizePdfText(
              _truncate(
                '$parentLbl --[${e.relationType.label}]--> $childLbl'
                '${e.rationale != null && e.rationale!.trim().isNotEmpty ? ': ${e.rationale!.trim()}' : ''}',
                420,
              ),
            ),
            style: pw.TextStyle(
              font: monoFont,
              fontSize: 7,
              color: _kSlate,
            ),
          ),
        ),
      );
    }
    children.add(pw.SizedBox(height: 6));
  }

  if (retiredQuestions.isNotEmpty) {
    children.add(
      pw.Container(
        decoration: guide,
        padding: const pw.EdgeInsets.fromLTRB(9, 2, 4, 3),
        child: pw.Text(
          'Resolved, Retired & Dismissed Questions (${retiredQuestions.length})',
          style: pw.TextStyle(
            fontSize: 9,
            fontWeight: pw.FontWeight.bold,
            color: _kInk,
          ),
        ),
      ),
    );
    for (final q in retiredQuestions) {
      final lbl = questionLabelById[q.id] ?? 'H';
      final reason = q.boundaryReason?.trim() ?? '';
      children.add(
        pw.Container(
          decoration: guide,
          padding: const pw.EdgeInsets.fromLTRB(9, 0, 4, 3),
          child: pw.RichText(
            text: pw.TextSpan(
              style: const pw.TextStyle(fontSize: 7.6, color: _kSlate),
              children: <pw.InlineSpan>[
                pw.TextSpan(
                  text: sanitizePdfText('$lbl [${q.status.label}] '),
                  style: pw.TextStyle(
                    fontWeight: pw.FontWeight.bold,
                    color: q.status == QuestionStatus.dismissed
                        ? _kRose
                        : _kMuted,
                  ),
                ),
                pw.TextSpan(
                  text: sanitizePdfText(_truncate(q.questionText, 360)),
                ),
                if (reason.isNotEmpty)
                  pw.TextSpan(
                    text: sanitizePdfText(
                      ' (Boundary: ${_truncate(reason, 220)})',
                    ),
                    style: pw.TextStyle(
                      fontStyle: pw.FontStyle.italic,
                      color: _kRose,
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    }
    children.add(pw.SizedBox(height: 6));
  }

  if (excludedBoundaries.isNotEmpty) {
    children.add(
      pw.Container(
        decoration: guide,
        padding: const pw.EdgeInsets.fromLTRB(9, 2, 4, 3),
        child: pw.Text(
          'Negative Boundary Literature (${excludedBoundaries.length})',
          style: pw.TextStyle(
            fontSize: 9,
            fontWeight: pw.FontWeight.bold,
            color: _kInk,
          ),
        ),
      ),
    );
    for (final c in excludedBoundaries.take(25)) {
      final title = c.work?.title ?? 'Work ${_truncate(c.workId, 8)}';
      final year = c.work?.publishedAt?.year;
      final reason = c.excludeReason?.trim() ?? '';
      final cit = citationMapper.registerWorkId(c.workId);
      children.add(
        pw.Container(
          decoration: guide,
          padding: const pw.EdgeInsets.fromLTRB(9, 0, 4, 2.5),
          child: pw.Text(
            sanitizePdfText(
              _truncate(
                '- ${cit != null ? '[$cit] ' : ''}$title'
                '${year != null ? ' ($year)' : ''}'
                '${reason.isNotEmpty ? ' - Excluded: $reason' : ''}',
                420,
              ),
            ),
            style: const pw.TextStyle(fontSize: 7.5, color: _kSlate),
          ),
        ),
      );
    }
  }

  if (children.isEmpty) {
    return <pw.Widget>[
      _buildMutedNotice(
        'No lineage transitions, retired questions, or negative boundary exclusions recorded yet.',
      ),
    ];
  }

  return children;
}

// --- Appendix: Per-Paper Extraction Matrix ---

List<pw.Widget> _buildExtractionMatrixWidgets({
  required List<IncludedPaperItem> includedPapers,
  required List<AreaExtractionQuestion> extractionQuestions,
  required List<PaperQuestionAnswer> paperQuestionAnswers,
  required AcademicCitationMapper citationMapper,
}) {
  final activeEqs = extractionQuestions
      .where((AreaExtractionQuestion q) => q.isActive)
      .toList()
    ..sort(
      (AreaExtractionQuestion a, AreaExtractionQuestion b) =>
          a.displayOrder.compareTo(b.displayOrder),
    );
  if (includedPapers.isEmpty || activeEqs.isEmpty) {
    return <pw.Widget>[
      _buildMutedNotice(
        'No active extraction questions or included papers available for the extraction matrix.',
      ),
    ];
  }

  // Cap visible columns for legible print layout.
  final cols = activeEqs.take(4).toList();
  final answerLookup = <String, String>{};
  for (final ans in paperQuestionAnswers) {
    answerLookup['${ans.workId}::${ans.questionId}'] = ans.answerText;
  }

  final headers = <String>[
    'Paper',
    for (final q in cols) sanitizePdfText(_truncate(q.label, 24)),
  ];

  final dataRows = <List<String>>[];
  for (final item in includedPapers) {
    final cit = citationMapper.registerWorkId(item.workId);
    final shortLabel = item.work?.shortAuthorYearLabel(tier: item.corpusTier) ??
        _truncate(item.workId, 8);
    final firstCol = sanitizePdfText(
      '${cit != null ? '[$cit] ' : ''}$shortLabel',
    );
    dataRows.add(<String>[
      firstCol,
      for (final q in cols)
        sanitizePdfText(
          _truncate(answerLookup['${item.workId}::${q.id}'] ?? '-', 140),
        ),
    ]);
  }

  final colWidths = <int, pw.TableColumnWidth>{
    0: const pw.FlexColumnWidth(1.3),
    for (var i = 0; i < cols.length; i++)
      i + 1: const pw.FlexColumnWidth(2.0),
  };

  // Emit tables directly as top-level MultiPage children (never inside Column)
  // in 20-row chunks so package:pdf lays out strictly in linear time.
  const chunkSize = 20;
  final widgets = <pw.Widget>[
    if (activeEqs.length > cols.length) ...<pw.Widget>[
      pw.Text(
        sanitizePdfText(
          'Showing first ${cols.length} of ${activeEqs.length} active extraction columns for print legibility.',
        ),
        style: pw.TextStyle(
          fontSize: 7,
          color: _kMuted,
          fontStyle: pw.FontStyle.italic,
        ),
      ),
      pw.SizedBox(height: 4),
    ],
  ];

  for (var start = 0; start < dataRows.length; start += chunkSize) {
    final end = math.min(start + chunkSize, dataRows.length);
    final chunkRows = dataRows.sublist(start, end);
    widgets.add(
      pw.TableHelper.fromTextArray(
        headers: headers,
        headerCount: 1,
        data: chunkRows,
        columnWidths: colWidths,
        border: pw.TableBorder.all(color: _kLightBorder, width: 0.5),
        headerDecoration: const pw.BoxDecoration(color: _kCoverBg),
        headerStyle: pw.TextStyle(
          fontSize: 7.2,
          fontWeight: pw.FontWeight.bold,
          color: PdfColors.white,
        ),
        cellStyle: const pw.TextStyle(fontSize: 6.8, color: _kInk),
        cellPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 4),
        oddRowDecoration: const pw.BoxDecoration(color: _kPanelBg),
        headerAlignment: pw.Alignment.centerLeft,
        cellAlignment: pw.Alignment.topLeft,
      ),
    );
    if (end < dataRows.length) {
      widgets.add(pw.SizedBox(height: 6));
    }
  }

  return widgets;
}

// --- Unified Hyperlinked Bibliography ---

List<pw.Widget> _buildBibliographyWidgets({
  required List<String> orderedWorkIds,
  required Map<String, IncludedPaperItem> paperById,
  required Map<String, AreaCandidate> excludedByWorkId,
  required List<ScientificQuestion> frontierQuestions,
  required pw.Font monoBoldFont,
}) {
  final evidenceWorkById = <String, Work>{};
  for (final q in frontierQuestions) {
    for (final ev in q.evidence) {
      if (ev.work != null) evidenceWorkById[ev.workId] = ev.work!;
    }
  }

  final rows = <pw.Widget>[];
  for (var i = 0; i < orderedWorkIds.length; i++) {
    final workId = orderedWorkIds[i];
    final inc = paperById[workId];
    final exc = excludedByWorkId[workId];
    final work = inc?.work ?? exc?.work ?? evidenceWorkById[workId];
    final tier = inc?.corpusTier ??
        (exc != null ? CorpusTier.negativeBoundary : null);

    final (String tierTag, PdfColor tierColor) = switch (tier) {
      CorpusTier.coreAnchor => ('[T1 Core Anchor]', _kAmber),
      CorpusTier.peripheralBridging => ('[T2 Bridging]', _kAccentTeal),
      CorpusTier.negativeBoundary => ('[Negative Boundary]', _kRose),
      null => ('', _kMuted),
    };

    final authors = work?.formattedAuthors ?? 'Unknown authors';
    final year = work?.publishedAt?.year;
    final title = _truncate(work?.title ?? 'Paper ${_truncate(workId, 8)}', 350);
    final venue = work?.venue?.trim();
    final url = work?.primaryUrl;
    final doi = work?.doi?.trim();
    final arxiv = work?.arxivId?.trim();
    final linkLabel = (doi != null && doi.isNotEmpty)
        ? 'doi:$doi'
        : ((arxiv != null && arxiv.isNotEmpty)
            ? 'arXiv:$arxiv'
            : (url != null ? url.toString() : ''));

    rows.add(
      pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 4.5),
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: <pw.Widget>[
            pw.SizedBox(
              width: 24,
              child: pw.Text(
                '[${i + 1}]',
                style: pw.TextStyle(
                  font: monoBoldFont,
                  fontSize: 7.2,
                  color: _kInk,
                ),
              ),
            ),
            pw.Expanded(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: <pw.Widget>[
                  pw.RichText(
                    text: pw.TextSpan(
                      style: const pw.TextStyle(fontSize: 7.5, color: _kInk),
                      children: <pw.InlineSpan>[
                        if (tierTag.isNotEmpty)
                          pw.TextSpan(
                            text: sanitizePdfText('$tierTag '),
                            style: pw.TextStyle(
                              fontWeight: pw.FontWeight.bold,
                              color: tierColor,
                              fontSize: 6.8,
                            ),
                          ),
                        pw.TextSpan(
                          text: sanitizePdfText(
                            '$authors${year != null ? ' ($year)' : ''}. ',
                          ),
                          style: const pw.TextStyle(color: _kSlate),
                        ),
                        pw.TextSpan(
                          text: sanitizePdfText(title),
                          style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
                        ),
                        if (venue != null && venue.isNotEmpty)
                          pw.TextSpan(
                            text: sanitizePdfText('. $venue'),
                            style: pw.TextStyle(
                              fontStyle: pw.FontStyle.italic,
                              color: _kSlate,
                            ),
                          ),
                        pw.TextSpan(text: '.'),
                      ],
                    ),
                  ),
                  if (url != null && linkLabel.isNotEmpty)
                    pw.UrlLink(
                      destination: url.toString(),
                      child: pw.Text(
                        sanitizePdfText(linkLabel),
                        style: const pw.TextStyle(
                          fontSize: 6.8,
                          color: _kAccentTeal,
                          decoration: pw.TextDecoration.underline,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  return rows;
}

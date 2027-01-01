import 'dart:math' as math;
import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/llm_defaults.dart';
import '../models/skim_models.dart';
import '../widgets/pdf_export_options_dialog.dart';
import 'pareto_layout.dart';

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

String _disambiguationSuffix(int index) {
  var n = index;
  final chars = <int>[];
  do {
    chars.add(0x61 + (n % 26));
    n = (n ~/ 26) - 1;
  } while (n >= 0);
  return String.fromCharCodes(chars.reversed);
}

String _deriveCitationTitleStem(String title) {
  final clean = title.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (clean.isEmpty) return '';
  final brief = deriveBriefQuestionTitle(clean, maxChars: 28)
      .replaceFirst(RegExp(r'…$'), '')
      .replaceFirst(RegExp(r'[,.;:]+$'), '')
      .trim();
  return brief;
}

/// Assigns deterministic descriptive academic citations
/// (`[FirstAuthor et al., Year]`, `[FirstAuthor, Year]`,
/// `[Lovelace et al., 2025a; Turing, 2026]`) to recognized `work_id` UUIDs
/// across the monograph, frontier timeline, negative boundaries, and
/// alphabetical unified bibliography.
class AcademicCitationMapper {
  AcademicCitationMapper({
    Map<String, Work>? workById,
    Set<String>? knownWorkIds,
  })  : _workByLowerId = <String, Work>{
          if (workById != null)
            for (final entry in workById.entries)
              entry.key.trim().toLowerCase(): entry.value,
        },
        _knownWorkIds = knownWorkIds?.map((String id) => id.trim().toLowerCase())
                .where((String id) => id.isNotEmpty)
                .toSet();

  final Map<String, Work> _workByLowerId;
  final Set<String>? _knownWorkIds;
  final Map<String, int> _indexByLowerId = <String, int>{};
  final Map<String, String> _canonicalIdByLower = <String, String>{};
  final List<String> _orderedWorkIds = <String>[];
  Map<String, String>? _cachedLabelsByLower;

  /// Ordered canonical work IDs in first-seen registration order.
  List<String> get orderedWorkIds =>
      List<String>.unmodifiable(_orderedWorkIds);

  /// Registered canonical work IDs sorted alphabetically by resolved citation
  /// label (case-insensitive), then by `workId`.
  List<String> get sortedWorkIds {
    final labels = _ensureLabels();
    final ids = List<String>.from(_orderedWorkIds);
    ids.sort((String a, String b) {
      final la = (labels[a.toLowerCase()] ?? a).toLowerCase();
      final lb = (labels[b.toLowerCase()] ?? b).toLowerCase();
      final byLabel = la.compareTo(lb);
      if (byLabel != 0) return byLabel;
      return a.toLowerCase().compareTo(b.toLowerCase());
    });
    return List<String>.unmodifiable(ids);
  }

  /// Read-only mapping of canonical `work_id` -> 1-based registration number.
  Map<String, int> get numberByWorkId => Map<String, int>.unmodifiable(
        <String, int>{
          for (final entry in _indexByLowerId.entries)
            _canonicalIdByLower[entry.key]!: entry.value,
        },
      );

  /// Read-only mapping of canonical `work_id` -> resolved citation label
  /// (without enclosing brackets, e.g. `Lovelace et al., 2025a`).
  Map<String, String> get labelByWorkId {
    final labels = _ensureLabels();
    return Map<String, String>.unmodifiable(<String, String>{
      for (final entry in _canonicalIdByLower.entries)
        entry.value: labels[entry.key] ?? _fallbackRefLabel(entry.key),
    });
  }

  /// Returns true when [workId] is recognized (or all UUIDs are accepted).
  bool isKnown(String workId) {
    final lower = workId.trim().toLowerCase();
    if (!_kSingleUuidRegex.hasMatch(lower)) return false;
    final known = _knownWorkIds;
    return known == null || known.contains(lower);
  }

  /// Registers [workId] and returns its 1-based registration number, or `null`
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
    _cachedLabelsByLower = null;
    return next;
  }

  /// Registers all recognized UUID tokens appearing in [input] without
  /// modifying text (useful for pre-scanning so `a`/`b`/`c` disambiguation
  /// is finalized before rendering early sections).
  void scanAndRegisterInlineCitations(String input) {
    if (input.isEmpty) return;
    for (final match in kPdfInlineUuidListRegex.allMatches(input)) {
      final inner = match.group(1) ?? '';
      for (final rawId in inner.split(RegExp(r'\s*[,;]\s*'))) {
        final trimmed = rawId.trim();
        if (trimmed.isNotEmpty) {
          registerWorkId(trimmed);
        }
      }
    }
  }

  /// Returns the resolved citation label for [workId] (without brackets),
  /// registering it if allowed. Returns `null` if rejected by [knownWorkIds].
  String? citationLabelFor(String workId) {
    final numVal = registerWorkId(workId);
    if (numVal == null) return null;
    final lower = workId.trim().toLowerCase();
    return _ensureLabels()[lower] ?? _fallbackRefLabel(lower);
  }

  String _fallbackRefLabel(String lowerId) {
    final prefix = lowerId.length >= 8 ? lowerId.substring(0, 8) : lowerId;
    return 'Ref $prefix';
  }

  ({String stem, String year, bool supportsSuffix}) _basePartsFor(
    String lowerId,
  ) {
    final work = _workByLowerId[lowerId];
    if (work == null) {
      return (
        stem: _fallbackRefLabel(lowerId),
        year: '',
        supportsSuffix: false,
      );
    }
    final nonEmptyAuthors = work.authors
        .map((Author a) => a.name.trim())
        .where((String n) => n.isNotEmpty)
        .length;
    final yearStr =
        work.publishedAt != null ? '${work.publishedAt!.year}' : 'n.d.';
    if (nonEmptyAuthors >= 2) {
      return (
        stem: '${work.firstAuthorLastName} et al.',
        year: yearStr,
        supportsSuffix: true,
      );
    }
    if (nonEmptyAuthors == 1) {
      return (
        stem: work.firstAuthorLastName,
        year: yearStr,
        supportsSuffix: true,
      );
    }
    final titleStem = _deriveCitationTitleStem(work.title);
    if (titleStem.isNotEmpty) {
      return (
        stem: titleStem,
        year: yearStr,
        supportsSuffix: true,
      );
    }
    return (
      stem: _fallbackRefLabel(lowerId),
      year: '',
      supportsSuffix: false,
    );
  }

  Map<String, String> _ensureLabels() {
    final cached = _cachedLabelsByLower;
    if (cached != null) return cached;

    final groups = <String, List<String>>{};
    final partsByLower = <String, ({String stem, String year, bool supportsSuffix})>{};
    for (final lower in _indexByLowerId.keys) {
      final parts = _basePartsFor(lower);
      partsByLower[lower] = parts;
      if (parts.supportsSuffix) {
        final key = '${parts.stem.toLowerCase()}::${parts.year.toLowerCase()}';
        groups.putIfAbsent(key, () => <String>[]).add(lower);
      }
    }

    final resolved = <String, String>{};
    for (final lower in _indexByLowerId.keys) {
      final parts = partsByLower[lower]!;
      if (!parts.supportsSuffix) {
        resolved[lower] = parts.stem;
        continue;
      }
      final key = '${parts.stem.toLowerCase()}::${parts.year.toLowerCase()}';
      final members = groups[key]!;
      if (members.length == 1) {
        resolved[lower] = '${parts.stem}, ${parts.year}';
      } else {
        final sortedMembers = List<String>.from(members)
          ..sort((String a, String b) {
            final ta = (_workByLowerId[a]?.title ?? '').toLowerCase();
            final tb = (_workByLowerId[b]?.title ?? '').toLowerCase();
            final byTitle = ta.compareTo(tb);
            if (byTitle != 0) return byTitle;
            return a.compareTo(b);
          });
        final idx = sortedMembers.indexOf(lower);
        final suffix = _disambiguationSuffix(idx);
        resolved[lower] = '${parts.stem}, ${parts.year}$suffix';
      }
    }

    _cachedLabelsByLower = resolved;
    return resolved;
  }

  /// Replaces inline `[uuid]` and `[uuid1, uuid2]` tokens in [input] with
  /// descriptive academic citations like `[Lovelace et al., 2025a; Turing, 2026]`.
  String replaceInlineCitations(String input) {
    if (input.isEmpty) return input;
    // Register all recognized UUIDs in this string first so disambiguation
    // suffixes apply consistently even within a single call.
    scanAndRegisterInlineCitations(input);
    final labels = _ensureLabels();
    return input.replaceAllMapped(kPdfInlineUuidListRegex, (Match match) {
      final inner = match.group(1) ?? '';
      final rawIds = inner
          .split(RegExp(r'\s*[,;]\s*'))
          .map((String s) => s.trim())
          .where((String s) => s.isNotEmpty)
          .toList();
      final resolvedLabels = <String>[];
      final seenLower = <String>{};
      for (final rawId in rawIds) {
        final lower = rawId.toLowerCase();
        if (!_indexByLowerId.containsKey(lower)) continue;
        if (!seenLower.add(lower)) continue;
        resolvedLabels.add(labels[lower] ?? _fallbackRefLabel(lower));
      }
      if (resolvedLabels.isEmpty) {
        return match.group(0) ?? '';
      }
      resolvedLabels.sort(
        (String a, String b) => a.toLowerCase().compareTo(b.toLowerCase()),
      );
      return '[${resolvedLabels.join('; ')}]';
    });
  }
}

/// Pure helper mapping inline `[work_id]` tokens to descriptive citations.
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
  final workById = <String, Work>{
    for (final q in frontierQuestions)
      for (final e in q.evidence)
        if (e.work != null) e.workId: e.work!,
    for (final c in excludedBoundaries)
      if (c.work != null) c.workId: c.work!,
    for (final item in includedPapers)
      if (item.work != null) item.workId: item.work!,
  };

  // Allow citations to resolve to included papers, excluded boundaries, or evidence works.
  final knownWorkIds = <String>{
    for (final item in includedPapers) item.workId,
    for (final c in excludedBoundaries) c.workId,
    for (final q in frontierQuestions)
      for (final e in q.evidence) e.workId,
  };
  final citationMapper = AcademicCitationMapper(
    workById: workById,
    knownWorkIds: knownWorkIds,
  );

  // Corpus telemetry
  final t1Papers = includedPapers
      .where((IncludedPaperItem p) => p.corpusTier == CorpusTier.coreAnchor)
      .toList();
  final t2Papers = includedPapers
      .where(
        (IncludedPaperItem p) => p.corpusTier == CorpusTier.peripheralBridging,
      )
      .toList();
  final t1Count = t1Papers.length;
  final t2Count = t2Papers.length;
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

  // Canonical Q#/H# labels & Pareto frontier evaluation shared with the GUI
  final frontierEval = evaluateParetoFrontier(frontierQuestions);
  final flaggedQuestions = <ScientificQuestion>[
    for (final q in frontierQuestions)
      q.copyWith(
        isParetoNonDominated: frontierEval.strictNonDominatedIds.contains(q.id),
      ),
  ];
  final canonicalLabels = assignCanonicalQuestionLabels(flaggedQuestions);
  final activeQuestions = canonicalLabels.sortedActive;
  final retiredQuestions = canonicalLabels.sortedHistorical;
  final questionLabelById = canonicalLabels.labelById;
  final questionById = <String, ScientificQuestion>{
    for (final q in flaggedQuestions) q.id: q,
  };
  final pinnedCount =
      activeQuestions.where((ScientificQuestion q) => q.isPinned).length;

  // Pre-scan all text that will be rendered so deterministic a/b/c
  // disambiguation suffixes match across Part I, II, III, Appendix, and References.
  if (options.includeAreaDecomposition) {
    for (final q in orderedSynthesis) {
      final ans = synthesisAnswers[q.id];
      if (ans == null) continue;
      citationMapper.scanAndRegisterInlineCitations(ans.answerMarkdown);
      for (final wid in ans.citedWorkIds) {
        citationMapper.registerWorkId(wid);
      }
    }
  }
  if (options.includeParetoAndFrontier) {
    for (final q in activeQuestions) {
      citationMapper
        ..scanAndRegisterInlineCitations(q.rationale ?? '')
        ..scanAndRegisterInlineCitations(q.impactRationale ?? '')
        ..scanAndRegisterInlineCitations(q.feasibilityRationale ?? '')
        ..scanAndRegisterInlineCitations(q.unlockSummary ?? '')
        ..scanAndRegisterInlineCitations(q.firstWedge ?? '');
      final br = q.bridgeRecipe;
      if (br != null) {
        citationMapper
          ..scanAndRegisterInlineCitations(br.t1Chassis)
          ..scanAndRegisterInlineCitations(br.t2Intrusion)
          ..scanAndRegisterInlineCitations(br.droppedLeap);
      }
      for (final ev in q.evidence) {
        citationMapper.registerWorkId(ev.workId);
        citationMapper.scanAndRegisterInlineCitations(ev.findingNote);
      }
    }
  }
  if (options.includeGenealogyAndBoundaries) {
    for (final q in flaggedQuestions) {
      for (final e in q.parentEdges) {
        citationMapper.scanAndRegisterInlineCitations(e.rationale ?? '');
      }
      for (final e in q.childEdges) {
        citationMapper.scanAndRegisterInlineCitations(e.rationale ?? '');
      }
    }
    for (final q in retiredQuestions) {
      citationMapper.scanAndRegisterInlineCitations(q.boundaryReason ?? '');
    }
    for (final c in excludedBoundaries.take(25)) {
      citationMapper.registerWorkId(c.workId);
      citationMapper.scanAndRegisterInlineCitations(c.excludeReason ?? '');
    }
  }
  if (options.includeExtractionMatrix) {
    final hasActiveEqs =
        extractionQuestions.any((AreaExtractionQuestion q) => q.isActive);
    if (hasActiveEqs) {
      for (final item in includedPapers) {
        citationMapper.registerWorkId(item.workId);
      }
    }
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
    pw.SizedBox(height: 14),
    ..._buildAreaDefinitionSection(
      area: area,
      t1Papers: t1Papers,
      t2Papers: t2Papers,
      excludedBoundaries: excludedBoundaries,
      monoFont: monoFont,
    ),
    pw.SizedBox(height: 12),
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
      final collisionLayout = computeSharedParetoLayout(
        activeQuestions,
        labels: canonicalLabels,
      );
      contentWidgets.add(
        _buildVectorParetoPlot(
          plottedQuestions: plotted,
          frontierEval: frontierEval,
          collisionLayout: collisionLayout,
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
        questionById: questionById,
        citationMapper: citationMapper,
        monoFont: monoFont,
        monoBoldFont: monoBoldFont,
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
  final sortedBibliographyIds = citationMapper.sortedWorkIds;
  if (sortedBibliographyIds.isNotEmpty) {
    contentWidgets.add(
      _buildPartHeader(
        kicker: 'REFERENCES',
        title: 'Unified Bibliography (${sortedBibliographyIds.length})',
        subtitle:
            'Alphabetical reference index tagged by corpus tier with clickable DOI / arXiv / source links.',
      ),
    );
    contentWidgets.addAll(
      _buildBibliographyWidgets(
        sortedWorkIds: sortedBibliographyIds,
        citationMapper: citationMapper,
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
                style: const pw.TextStyle(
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
                style: const pw.TextStyle(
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
          style: const pw.TextStyle(
            fontSize: 20,
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.white,
          ),
        ),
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
            style: const pw.TextStyle(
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
          style: const pw.TextStyle(
            fontSize: 7,
            fontWeight: pw.FontWeight.bold,
            color: _kAccentTeal,
            letterSpacing: 1.0,
          ),
        ),
        pw.SizedBox(height: 1),
        pw.Text(
          sanitizePdfText(title),
          style: const pw.TextStyle(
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

List<pw.Widget> _buildAreaDefinitionSection({
  required ScientificArea area,
  required List<IncludedPaperItem> t1Papers,
  required List<IncludedPaperItem> t2Papers,
  required List<AreaCandidate> excludedBoundaries,
  required pw.Font monoFont,
}) {
  const scopeGuide = pw.BoxDecoration(
    border: pw.Border(
      left: pw.BorderSide(color: _kAccentTeal, width: 1.6),
    ),
  );

  final widgets = <pw.Widget>[
    _buildPartHeader(
      kicker: 'SCOPE & EPISTEMIC ARCHITECTURE',
      title: 'Area Definition & Epistemic Scope',
      subtitle:
          'Untruncated research definition, corpus tier architecture, question horizon, and curation boundaries.',
    ),
  ];

  // Full, untruncated area.description in page-safe chunks.
  final desc = area.description.trim();
  if (desc.isNotEmpty) {
    widgets.add(
      pw.Container(
        decoration: scopeGuide,
        padding: const pw.EdgeInsets.fromLTRB(9, 2, 4, 2),
        child: pw.Text(
          'Research Area Definition',
          style: const pw.TextStyle(
            fontSize: 9,
            fontWeight: pw.FontWeight.bold,
            color: _kInk,
          ),
        ),
      ),
    );
    for (final paragraph in desc.split(RegExp(r'\n\s*\n'))) {
      final cleanPara = paragraph.trim();
      if (cleanPara.isEmpty) continue;
      for (final chunk in splitPdfSafeChunks(cleanPara, maxChars: 750)) {
        widgets.add(
          pw.Container(
            decoration: scopeGuide,
            padding: const pw.EdgeInsets.fromLTRB(9, 1.5, 4, 2.5),
            child: pw.Text(
              sanitizePdfText(chunk),
              style: const pw.TextStyle(
                fontSize: 8.2,
                lineSpacing: 1.8,
                color: _kSlate,
              ),
            ),
          ),
        );
      }
    }
    widgets.add(pw.SizedBox(height: 6));
  }

  // Flagship T1 anchors (up to 6: seeds first, then newest publishedAt).
  final flagshipT1 = List<IncludedPaperItem>.from(t1Papers)
    ..sort((IncludedPaperItem a, IncludedPaperItem b) {
      if (a.candidate.isSeed != b.candidate.isSeed) {
        return a.candidate.isSeed ? -1 : 1;
      }
      final da = a.work?.publishedAt?.toUtc() ?? DateTime.utc(1900);
      final db = b.work?.publishedAt?.toUtc() ?? DateTime.utc(1900);
      final byDate = db.compareTo(da);
      if (byDate != 0) return byDate;
      return (a.work?.title ?? '').compareTo(b.work?.title ?? '');
    });
  final t1FulltextCount = t1Papers
      .where((IncludedPaperItem p) => p.analysisDepth == AnalysisDepth.fullText)
      .length;
  final t2FulltextCount = t2Papers
      .where((IncludedPaperItem p) => p.analysisDepth == AnalysisDepth.fullText)
      .length;

  widgets.add(
    pw.Container(
      decoration: scopeGuide,
      padding: const pw.EdgeInsets.fromLTRB(9, 2, 4, 2),
      child: pw.Text(
        'Epistemic Corpus Architecture',
        style: const pw.TextStyle(
          fontSize: 9,
          fontWeight: pw.FontWeight.bold,
          color: _kInk,
        ),
      ),
    ),
  );
  widgets.add(
    pw.Container(
      decoration: scopeGuide,
      padding: const pw.EdgeInsets.fromLTRB(9, 1.5, 4, 2),
      child: pw.RichText(
        text: pw.TextSpan(
          style: const pw.TextStyle(fontSize: 7.9, color: _kSlate, lineSpacing: 1.5),
          children: <pw.InlineSpan>[
            pw.TextSpan(
              text: sanitizePdfText(
                'Tier 1 · Core Anchors (Defining): ${t1Papers.length}'
                ' ($t1FulltextCount full-text). ',
              ),
              style: const pw.TextStyle(
                fontWeight: pw.FontWeight.bold,
                color: _kAmber,
              ),
            ),
            pw.TextSpan(
              text: sanitizePdfText(CorpusTier.coreAnchor.epistemicRole),
            ),
          ],
        ),
      ),
    ),
  );
  for (final item in flagshipT1.take(6)) {
    final work = item.work;
    final authorYear = work != null
        ? work.shortAuthorYearLabel()
        : _truncate(item.workId, 8);
    final title = work?.title ?? 'Untitled paper';
    widgets.add(
      pw.Container(
        decoration: scopeGuide,
        padding: const pw.EdgeInsets.fromLTRB(16, 0.5, 4, 1.5),
        child: pw.Text(
          sanitizePdfText('- $authorYear — $title'),
          style: const pw.TextStyle(fontSize: 7.3, color: _kInk),
        ),
      ),
    );
  }
  widgets.add(
    pw.Container(
      decoration: scopeGuide,
      padding: const pw.EdgeInsets.fromLTRB(9, 2.5, 4, 2),
      child: pw.RichText(
        text: pw.TextSpan(
          style: const pw.TextStyle(fontSize: 7.9, color: _kSlate, lineSpacing: 1.5),
          children: <pw.InlineSpan>[
            pw.TextSpan(
              text: sanitizePdfText(
                'Tier 2 · Peripheral / Partial (Bridging): ${t2Papers.length}'
                ' ($t2FulltextCount full-text). ',
              ),
              style: const pw.TextStyle(
                fontWeight: pw.FontWeight.bold,
                color: _kAccentTeal,
              ),
            ),
            pw.TextSpan(
              text: sanitizePdfText(
                '${CorpusTier.peripheralBridging.epistemicRole} '
                '${CorpusTier.peripheralBridging.synthesisRole}',
              ),
            ),
          ],
        ),
      ),
    ),
  );
  widgets.add(
    pw.Container(
      decoration: scopeGuide,
      padding: const pw.EdgeInsets.fromLTRB(9, 1.5, 4, 3),
      child: pw.RichText(
        text: pw.TextSpan(
          style: const pw.TextStyle(fontSize: 7.9, color: _kSlate, lineSpacing: 1.5),
          children: <pw.InlineSpan>[
            pw.TextSpan(
              text: sanitizePdfText(
                'Negative Boundaries: ${excludedBoundaries.length} excluded works. ',
              ),
              style: const pw.TextStyle(
                fontWeight: pw.FontWeight.bold,
                color: _kRose,
              ),
            ),
            pw.TextSpan(
              text: sanitizePdfText(CorpusTier.negativeBoundary.synthesisRole),
            ),
          ],
        ),
      ),
    ),
  );

  void addMetaRow(String label, String value) {
    final chunks = splitPdfSafeChunks(value, maxChars: 600);
    for (var i = 0; i < chunks.length; i++) {
      widgets.add(
        pw.Container(
          decoration: scopeGuide,
          padding: const pw.EdgeInsets.fromLTRB(9, 1, 4, 1.5),
          child: pw.RichText(
            text: pw.TextSpan(
              style: const pw.TextStyle(fontSize: 7.6, color: _kSlate),
              children: <pw.InlineSpan>[
                if (i == 0)
                  pw.TextSpan(
                    text: sanitizePdfText('$label: '),
                    style: pw.TextStyle(
                      font: monoFont,
                      fontSize: 7.1,
                      fontWeight: pw.FontWeight.bold,
                      color: _kInk,
                    ),
                  ),
                pw.TextSpan(text: sanitizePdfText(chunks[i])),
              ],
            ),
          ),
        ),
      );
    }
  }

  widgets.add(pw.SizedBox(height: 3));
  addMetaRow(
    'Question Horizon',
    '${area.questionHorizon.label} — ${area.questionHorizon.subtitle}',
  );
  if (area.keywords.isNotEmpty) {
    addMetaRow('Keywords', area.keywords.join(', '));
  }
  if (area.arxivCategories.isNotEmpty) {
    addMetaRow('arXiv Categories', area.arxivCategories.join(', '));
  }
  if (area.biorxivCategories.isNotEmpty) {
    addMetaRow('bioRxiv Categories', area.biorxivCategories.join(', '));
  }
  if (area.excludeTerms.isNotEmpty) {
    addMetaRow('Exclude Terms', area.excludeTerms.join(', '));
  }
  if (area.frontierConstraints.isNotEmpty) {
    addMetaRow('Frontier Constraints', area.frontierConstraints.join('; '));
  }

  return widgets;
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
      style: const pw.TextStyle(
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
  final extraCitationLabels = <String>[];
  if (answer != null) {
    final seenLower = <String>{};
    for (final wid in answer.citedWorkIds) {
      final lbl = citationMapper.citationLabelFor(wid);
      if (lbl != null && seenLower.add(wid.trim().toLowerCase())) {
        extraCitationLabels.add(lbl);
      }
    }
    extraCitationLabels.sort(
      (String a, String b) => a.toLowerCase().compareTo(b.toLowerCase()),
    );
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
                  style: const pw.TextStyle(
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
              style: const pw.TextStyle(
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
          style: const pw.TextStyle(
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

  if (extraCitationLabels.isNotEmpty) {
    final refsText = 'Cited references: [${extraCitationLabels.join('; ')}]';
    for (final chunk in splitPdfSafeChunks(refsText, maxChars: 750)) {
      widgets.add(
        pw.Container(
          decoration: bodyGuide,
          padding: const pw.EdgeInsets.fromLTRB(8, 2.5, 4, 2.5),
          child: pw.Text(
            sanitizePdfText(chunk),
            style: pw.TextStyle(
              font: monoFont,
              fontSize: 6.8,
              color: _kSlate,
            ),
          ),
        ),
      );
    }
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
            style: const pw.TextStyle(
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
                          style: const pw.TextStyle(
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
  required ParetoFrontierEvaluation frontierEval,
  required SharedParetoCollisionLayout collisionLayout,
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
  const innerH = plotHeight - padTop - padBottom;

  double xFor(double feas) {
    final norm = ((feas - 0.6) / 4.8).clamp(0.0, 1.0);
    return padLeft + norm * innerW;
  }

  // Note: PdfGraphics origin is bottom-left, so larger impact has larger y.
  double yFor(double imp) {
    final norm = ((imp - 0.6) / 4.8).clamp(0.0, 1.0);
    return padBottom + norm * innerH;
  }

  final plottedById = <String, ({double x, double y, double radius, String label})>{};
  for (final q in plottedQuestions) {
    final offset = collisionLayout.offsetsById[q.id] ?? (dx: 0.0, dy: 0.0);
    final feas = snapParetoHalfStep(q.feasibilityScore) ?? q.feasibilityScore!;
    final imp = snapParetoHalfStep(q.impactScore) ?? q.impactScore!;
    final px = xFor(feas + offset.dx);
    final py = yFor(imp + offset.dy);
    final radius = 7.2 + (q.momentumScore.clamp(0.0, 1.0) * 2.0);
    plottedById[q.id] = (
      x: px,
      y: py,
      radius: radius,
      label: questionLabelById[q.id] ?? 'Q',
    );
  }

  final labelOverlays = <pw.Widget>[];
  for (final q in plottedQuestions) {
    final pt = plottedById[q.id]!;
    // Center Q# label directly inside marker (matching GUI).
    const boxW = 22.0;
    const boxH = 10.0;
    final topY = (plotHeight - pt.y) - (boxH / 2.0);
    final leftX = pt.x - (boxW / 2.0);
    labelOverlays.add(
      pw.Positioned(
        left: leftX,
        top: topY,
        child: pw.SizedBox(
          width: boxW,
          height: boxH,
          child: pw.Center(
            child: pw.Text(
              sanitizePdfText(pt.label),
              style: pw.TextStyle(
                font: monoBoldFont,
                fontSize: pt.label.length >= 3 ? 5.0 : 5.6,
                color: PdfColors.white,
              ),
            ),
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
          style: const pw.TextStyle(
            fontSize: 9.5,
            fontWeight: pw.FontWeight.bold,
            color: _kInk,
          ),
        ),
        pw.SizedBox(height: 2),
        pw.Text(
          'Weak upper-envelope frontier connects exact unjittered vertices with dashed axis extensions. Marker size scales with momentum.',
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

                  // Subtle dashed axis-envelope boundary extensions
                  final vertices = frontierEval.frontierVertices;
                  final leftExt = frontierEval.leftAxisExtensionStart;
                  final bottomExt = frontierEval.bottomAxisExtensionEnd;
                  if (vertices.isNotEmpty && (leftExt != null || bottomExt != null)) {
                    canvas
                      ..setStrokeColor(_kEmerald)
                      ..setLineWidth(1.0)
                      ..setLineDashPattern(<num>[3, 3]);
                    if (leftExt != null) {
                      canvas
                        ..moveTo(xFor(leftExt.feasibility), yFor(leftExt.impact))
                        ..lineTo(
                          xFor(vertices.first.feasibility),
                          yFor(vertices.first.impact),
                        )
                        ..strokePath();
                    }
                    if (bottomExt != null) {
                      canvas
                        ..moveTo(
                          xFor(vertices.last.feasibility),
                          yFor(vertices.last.impact),
                        )
                        ..lineTo(
                          xFor(bottomExt.feasibility),
                          yFor(bottomExt.impact),
                        )
                        ..strokePath();
                    }
                    canvas.setLineDashPattern(<num>[]);
                  }

                  // Crisp straight piecewise-linear frontier polyline through exact unjittered vertices
                  if (vertices.length >= 2) {
                    canvas
                      ..setStrokeColor(_kEmerald)
                      ..setLineWidth(1.8)
                      ..moveTo(
                        xFor(vertices.first.feasibility),
                        yFor(vertices.first.impact),
                      );
                    for (final vertex in vertices.skip(1)) {
                      canvas.lineTo(
                        xFor(vertex.feasibility),
                        yFor(vertex.impact),
                      );
                    }
                    canvas.strokePath();
                  }

                  // Small center anchor dots at exact unjittered coordinates for colliding clusters
                  for (final center in collisionLayout.collidingCenters) {
                    final cx = xFor(center.feasibility);
                    final cy = yFor(center.impact);
                    canvas
                      ..setFillColor(_kSlate)
                      ..drawEllipse(cx, cy, 1.8, 1.8)
                      ..fillPath()
                      ..setStrokeColor(PdfColors.white)
                      ..setLineWidth(0.5)
                      ..drawEllipse(cx, cy, 1.8, 1.8)
                      ..strokePath();
                  }

                  // Nodes
                  for (final q in plottedQuestions) {
                    final pt = plottedById[q.id]!;
                    final radius = pt.radius;
                    final isBridge = q.tierProfile ==
                            QuestionTierProfile.t1T2Bridge ||
                        q.archetype == QuestionArchetype.paretoBridge;
                    final isOnWeakFrontier =
                        frontierEval.weakFrontierIds.contains(q.id);
                    final fillColor = isBridge
                        ? _kEmerald
                        : (q.tierProfile == QuestionTierProfile.t2Outward
                            ? _kAmber
                            : _kIndigo);
                    final ringColor = isOnWeakFrontier ? _kEmerald : PdfColors.white;

                    if (q.isPinned) {
                      canvas
                        ..setStrokeColor(_kGold)
                        ..setLineWidth(1.5)
                        ..drawEllipse(pt.x, pt.y, radius + 2.4, radius + 2.4)
                        ..strokePath();
                    }

                    if (isBridge) {
                      final r = radius + 1.8;
                      canvas
                        ..setFillColor(fillColor)
                        ..moveTo(pt.x, pt.y + r)
                        ..lineTo(pt.x + r, pt.y)
                        ..lineTo(pt.x, pt.y - r)
                        ..lineTo(pt.x - r, pt.y)
                        ..closePath()
                        ..fillPath()
                        ..setStrokeColor(ringColor)
                        ..setLineWidth(isOnWeakFrontier ? 1.1 : 0.8)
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
                        ..setStrokeColor(ringColor)
                        ..setLineWidth(isOnWeakFrontier ? 1.1 : 0.8)
                        ..drawEllipse(pt.x, pt.y, radius, radius)
                        ..strokePath();
                    }
                  }
                },
              ),
              // All 4 quadrant labels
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
                  style: const pw.TextStyle(
                    fontSize: 6,
                    fontWeight: pw.FontWeight.bold,
                    color: _kEmerald,
                  ),
                ),
              ),
              pw.Positioned(
                left: padLeft + 6,
                bottom: padBottom + 4,
                child: pw.Text(
                  'LOW LEVERAGE',
                  style: const pw.TextStyle(fontSize: 6, color: _kMuted),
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
                  style: const pw.TextStyle(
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
                  // PDF uses y-up coordinates: +pi/2 rotates counter-clockwise
                  // (matrix `0 1 -1 0`), reading bottom-to-top like the GUI.
                  angle: math.pi / 2,
                  child: pw.Text(
                    'Impact (1-5)',
                    style: const pw.TextStyle(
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
            _buildLegendChip('Frontier polyline + dashed axis extensions', _kEmerald),
            if (collisionLayout.collidingCenters.isNotEmpty)
              _buildLegendChip('Exact colliding center', _kSlate),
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
                  sanitizePdfText('[$label]'),
                  style: pw.TextStyle(
                    font: monoBoldFont,
                    fontSize: 7.5,
                    color: PdfColors.white,
                  ),
                ),
              ),
              pw.SizedBox(width: 7),
              pw.Expanded(
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: <pw.Widget>[
                    pw.Text(
                      sanitizePdfText(_truncate(question.displayTitle, 220)),
                      style: const pw.TextStyle(
                        fontSize: 9.4,
                        fontWeight: pw.FontWeight.bold,
                        color: _kInk,
                      ),
                    ),
                    if (question.hasDistinctFullQuestion) ...<pw.Widget>[
                      pw.SizedBox(height: 2),
                      pw.Text(
                        sanitizePdfText(_truncate(question.questionText, 480)),
                        style: const pw.TextStyle(
                          fontSize: 7.8,
                          lineSpacing: 1.5,
                          color: _kSlate,
                        ),
                      ),
                    ],
                  ],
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
              sanitizePdfText(
                _truncate(
                  citationMapper.replaceInlineCitations(
                    question.rationale!.trim(),
                  ),
                  850,
                ),
              ),
              style: const pw.TextStyle(
                fontSize: 7.9,
                lineSpacing: 1.6,
                color: _kSlate,
              ),
            ),
          ],
          if (question.impactRationale != null &&
              question.impactRationale!.trim().isNotEmpty) ...<pw.Widget>[
            pw.SizedBox(height: 3.5),
            pw.RichText(
              text: pw.TextSpan(
                style: const pw.TextStyle(fontSize: 7.5, color: _kSlate),
                children: <pw.InlineSpan>[
                  const pw.TextSpan(
                    text: 'Impact Rationale: ',
                    style: pw.TextStyle(
                      fontWeight: pw.FontWeight.bold,
                      color: _kInk,
                    ),
                  ),
                  pw.TextSpan(
                    text: sanitizePdfText(
                      _truncate(
                        citationMapper.replaceInlineCitations(
                          question.impactRationale!.trim(),
                        ),
                        420,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (question.feasibilityRationale != null &&
              question.feasibilityRationale!.trim().isNotEmpty) ...<pw.Widget>[
            pw.SizedBox(height: 2.5),
            pw.RichText(
              text: pw.TextSpan(
                style: const pw.TextStyle(fontSize: 7.5, color: _kSlate),
                children: <pw.InlineSpan>[
                  const pw.TextSpan(
                    text: 'Feasibility Rationale: ',
                    style: pw.TextStyle(
                      fontWeight: pw.FontWeight.bold,
                      color: _kInk,
                    ),
                  ),
                  pw.TextSpan(
                    text: sanitizePdfText(
                      _truncate(
                        citationMapper.replaceInlineCitations(
                          question.feasibilityRationale!.trim(),
                        ),
                        420,
                      ),
                    ),
                  ),
                ],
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
                  const pw.TextSpan(
                    text: 'Why Now / Unlocks: ',
                    style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
                  ),
                  pw.TextSpan(
                    text: sanitizePdfText(
                      _truncate(
                        citationMapper.replaceInlineCitations(
                          question.unlockSummary!.trim(),
                        ),
                        500,
                      ),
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
                  const pw.TextSpan(
                    text: 'First Wedge: ',
                    style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
                  ),
                  pw.TextSpan(
                    text: sanitizePdfText(
                      _truncate(
                        citationMapper.replaceInlineCitations(
                          question.firstWedge!.trim(),
                        ),
                        500,
                      ),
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
                        'T1 Chassis: ${_truncate(citationMapper.replaceInlineCitations(bridge.t1Chassis), 320)}',
                      ),
                      style: const pw.TextStyle(fontSize: 7.3, color: _kInk),
                    ),
                  if (bridge.t2Intrusion.isNotEmpty)
                    pw.Text(
                      sanitizePdfText(
                        'T2 Intrusion: ${_truncate(citationMapper.replaceInlineCitations(bridge.t2Intrusion), 320)}',
                      ),
                      style: const pw.TextStyle(fontSize: 7.3, color: _kInk),
                    ),
                  if (bridge.droppedLeap.isNotEmpty)
                    pw.Text(
                      sanitizePdfText(
                        'Dropped Leap: ${_truncate(citationMapper.replaceInlineCitations(bridge.droppedLeap), 320)}',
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
  final citLabel = citationMapper.citationLabelFor(ev.workId);
  final citTag = citLabel != null ? '[$citLabel]' : '';
  final pubDate = ev.workPublishedAt != null
      ? '${ev.workPublishedAt!.year}'
      : 'n.d.';
  final tierLabel = ev.corpusTier != null
      ? (ev.corpusTier == CorpusTier.coreAnchor ? 'T1' : 'T2')
      : '';
  final note = sanitizePdfText(
    _truncate(
      citationMapper.replaceInlineCitations(ev.findingNote.trim()),
      500,
    ),
  );

  return pw.Padding(
    padding: const pw.EdgeInsets.only(bottom: 2.2),
    child: pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: <pw.Widget>[
        pw.SizedBox(
          width: 30,
          child: pw.Text(
            sanitizePdfText(pubDate),
            style: pw.TextStyle(
              font: monoFont,
              fontSize: 6.7,
              color: _kMuted,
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
                    '${citTag.isNotEmpty ? ' $citTag' : ''}: ',
                  ),
                  style: const pw.TextStyle(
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
  required Map<String, ScientificQuestion> questionById,
  required AcademicCitationMapper citationMapper,
  required pw.Font monoFont,
  required pw.Font monoBoldFont,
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
      _buildLineageMiniDagWidget(
        edges: edges,
        questionLabelById: questionLabelById,
        questionById: questionById,
        monoBoldFont: monoBoldFont,
      ),
    );
    children.add(pw.SizedBox(height: 8));
    children.add(
      pw.Container(
        decoration: guide,
        padding: const pw.EdgeInsets.fromLTRB(9, 2, 4, 3),
        child: pw.Text(
          'Lineage DAG Transitions (${edges.length})',
          style: const pw.TextStyle(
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
      final parentQ = questionById[e.parentQuestionId];
      final childQ = questionById[e.childQuestionId];
      final parentTitle =
          parentQ != null ? ' ("${_truncate(parentQ.displayTitle, 44)}")' : '';
      final childTitle =
          childQ != null ? ' ("${_truncate(childQ.displayTitle, 44)}")' : '';
      final rawRationale = e.rationale?.trim() ?? '';
      final rationale = rawRationale.isNotEmpty
          ? ': ${citationMapper.replaceInlineCitations(rawRationale)}'
          : '';
      children.add(
        pw.Container(
          decoration: guide,
          padding: const pw.EdgeInsets.fromLTRB(9, 0, 4, 2.5),
          child: pw.Text(
            sanitizePdfText(
              _truncate(
                '$parentLbl$parentTitle --[${e.relationType.label}]--> '
                '$childLbl$childTitle$rationale',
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
          style: const pw.TextStyle(
            fontSize: 9,
            fontWeight: pw.FontWeight.bold,
            color: _kInk,
          ),
        ),
      ),
    );
    for (final q in retiredQuestions) {
      final lbl = questionLabelById[q.id] ?? 'H';
      final rawReason = q.boundaryReason?.trim() ?? '';
      final reason = rawReason.isNotEmpty
          ? citationMapper.replaceInlineCitations(rawReason)
          : '';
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
                    style: const pw.TextStyle(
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
          style: const pw.TextStyle(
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
      final rawReason = c.excludeReason?.trim() ?? '';
      final reason = rawReason.isNotEmpty
          ? citationMapper.replaceInlineCitations(rawReason)
          : '';
      final cit = citationMapper.citationLabelFor(c.workId);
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

/// Compact vector lineage mini-DAG strictly capped at `<= 210 pt` tall so it
/// stays safely page-bound inside `pw.MultiPage`.
pw.Widget _buildLineageMiniDagWidget({
  required List<QuestionLineageEdge> edges,
  required Map<String, String> questionLabelById,
  required Map<String, ScientificQuestion> questionById,
  required pw.Font monoBoldFont,
}) {
  // Collect connected node IDs preserving discovery order, capped for readability.
  final allConnectedIds = <String>{};
  for (final e in edges) {
    allConnectedIds
      ..add(e.parentQuestionId)
      ..add(e.childQuestionId);
  }
  const maxNodes = 16;
  final visibleNodeIds = <String>[];
  final visibleSet = <String>{};
  for (final e in edges) {
    if (visibleSet.add(e.parentQuestionId)) {
      visibleNodeIds.add(e.parentQuestionId);
      if (visibleNodeIds.length >= maxNodes) break;
    }
    if (visibleSet.add(e.childQuestionId)) {
      visibleNodeIds.add(e.childQuestionId);
      if (visibleNodeIds.length >= maxNodes) break;
    }
  }
  final visibleEdges = <QuestionLineageEdge>[
    for (final e in edges)
      if (visibleSet.contains(e.parentQuestionId) &&
          visibleSet.contains(e.childQuestionId))
        e,
  ];

  // Layered longest-path column depth (cycle-safe bound).
  final depthById = <String, int>{
    for (final id in visibleNodeIds) id: 0,
  };
  for (var pass = 0; pass < visibleNodeIds.length; pass++) {
    var changed = false;
    for (final e in visibleEdges) {
      final pd = depthById[e.parentQuestionId] ?? 0;
      final cd = depthById[e.childQuestionId] ?? 0;
      if (cd < pd + 1) {
        depthById[e.childQuestionId] = pd + 1;
        changed = true;
      }
    }
    if (!changed) break;
  }

  final columns = <int, List<String>>{};
  var maxDepth = 0;
  for (final id in visibleNodeIds) {
    final d = depthById[id] ?? 0;
    if (d > maxDepth) maxDepth = d;
    columns.putIfAbsent(d, () => <String>[]).add(id);
  }
  for (final col in columns.values) {
    col.sort((String a, String b) {
      final la = questionLabelById[a] ?? a;
      final lb = questionLabelById[b] ?? b;
      return la.compareTo(lb);
    });
  }

  var maxRows = 1;
  for (final col in columns.values) {
    if (col.length > maxRows) maxRows = col.length;
  }

  // Strictly keep canvas + header card <= 210 pt total height.
  const canvasWidth = 490.0;
  final canvasHeight = (maxRows * 30.0 + 18.0).clamp(72.0, 162.0);
  final colCount = maxDepth + 1;
  const padX = 10.0;
  const padY = 10.0;
  final colGap = colCount > 1 ? 18.0 : 0.0;
  final usableW = canvasWidth - padX * 2 - colGap * (colCount - 1);
  final nodeW = (usableW / colCount).clamp(56.0, 128.0);
  final rowSlotH = (canvasHeight - padY * 2) / maxRows;
  final nodeH = (rowSlotH - 5.0).clamp(18.0, 26.0);
  final totalSpanW = colCount * nodeW + (colCount - 1) * colGap;
  final startX = (canvasWidth - totalSpanW) / 2.0;

  final rectById = <String, ({double x, double y, double w, double h})>{};
  for (var colIdx = 0; colIdx <= maxDepth; colIdx++) {
    final nodes = columns[colIdx] ?? const <String>[];
    final colTotalH = nodes.length * rowSlotH;
    final startY = (canvasHeight - colTotalH) / 2.0 + (rowSlotH - nodeH) / 2.0;
    final x = startX + colIdx * (nodeW + colGap);
    for (var rowIdx = 0; rowIdx < nodes.length; rowIdx++) {
      final y = startY + rowIdx * rowSlotH;
      rectById[nodes[rowIdx]] = (x: x, y: y, w: nodeW, h: nodeH);
    }
  }

  return pw.Container(
    padding: const pw.EdgeInsets.fromLTRB(10, 8, 10, 8),
    decoration: pw.BoxDecoration(
      color: _kPanelBg,
      borderRadius: pw.BorderRadius.circular(5),
      border: pw.Border.all(color: _kBorder, width: 0.7),
    ),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: <pw.Widget>[
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: <pw.Widget>[
            pw.Text(
              'Lineage Mini-DAG',
              style: const pw.TextStyle(
                fontSize: 8.6,
                fontWeight: pw.FontWeight.bold,
                color: _kInk,
              ),
            ),
            pw.Text(
              sanitizePdfText(
                allConnectedIds.length > visibleNodeIds.length
                    ? 'Showing ${visibleNodeIds.length} of ${allConnectedIds.length} connected nodes'
                    : '${visibleNodeIds.length} nodes · ${visibleEdges.length} edges',
              ),
              style: const pw.TextStyle(fontSize: 6.5, color: _kMuted),
            ),
          ],
        ),
        pw.SizedBox(height: 6),
        pw.SizedBox(
          width: canvasWidth,
          height: canvasHeight,
          child: pw.Stack(
            children: <pw.Widget>[
              pw.CustomPaint(
                size: PdfPoint(canvasWidth, canvasHeight),
                painter: (PdfGraphics canvas, PdfPoint size) {
                  for (final e in visibleEdges) {
                    final from = rectById[e.parentQuestionId];
                    final to = rectById[e.childQuestionId];
                    if (from == null || to == null) continue;
                    final strokeColor = switch (e.relationType) {
                      LineageRelationType.bridgedInto => _kEmerald,
                      LineageRelationType.splitInto => _kAmber,
                      LineageRelationType.mergedInto => _kIndigo,
                      LineageRelationType.branchedInto => _kAccentTeal,
                    };
                    // Convert top-down coordinates to PDF bottom-up canvas coordinates.
                    final x1 = from.x + from.w;
                    final y1 = canvasHeight - (from.y + from.h / 2.0);
                    final x2 = to.x;
                    final y2 = canvasHeight - (to.y + to.h / 2.0);

                    canvas
                      ..setStrokeColor(strokeColor)
                      ..setLineWidth(1.0);
                    if (x2 >= x1) {
                      final midX = (x1 + x2) / 2.0;
                      canvas
                        ..moveTo(x1, y1)
                        ..curveTo(midX, y1, midX, y2, x2, y2)
                        ..strokePath();
                      // Arrowhead pointing right
                      canvas
                        ..setFillColor(strokeColor)
                        ..moveTo(x2, y2)
                        ..lineTo(x2 - 4.0, y2 + 2.2)
                        ..lineTo(x2 - 4.0, y2 - 2.2)
                        ..closePath()
                        ..fillPath();
                    } else {
                      final ax = from.x + from.w / 2.0;
                      final ay = canvasHeight - (from.y + from.h);
                      final bx = to.x + to.w / 2.0;
                      final by = canvasHeight - to.y;
                      canvas
                        ..moveTo(ax, ay)
                        ..lineTo(bx, by)
                        ..strokePath();
                    }
                  }
                },
              ),
              for (final id in visibleNodeIds)
                () {
                  final r = rectById[id]!;
                  final q = questionById[id];
                  final lbl = questionLabelById[id] ?? _truncate(id, 4);
                  final isRetired = q != null && !q.isActiveFrontier;
                  final isBridge = q != null &&
                      (q.tierProfile == QuestionTierProfile.t1T2Bridge ||
                          q.archetype == QuestionArchetype.paretoBridge);
                  final borderColor = isRetired
                      ? _kMuted
                      : (isBridge
                          ? _kEmerald
                          : (q?.tierProfile == QuestionTierProfile.t2Outward
                              ? _kAmber
                              : _kIndigo));
                  final bgColor = isRetired
                      ? const PdfColor.fromInt(0xFFF1F5F9)
                      : (isBridge ? _kQuadStrategic : PdfColors.white);
                  final titleSnippet = q != null
                      ? _truncate(q.displayTitle, nodeW > 95 ? 24 : 13)
                      : '';
                  return pw.Positioned(
                    left: r.x,
                    top: r.y,
                    child: pw.Container(
                      width: r.w,
                      height: r.h,
                      padding: const pw.EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 1.5,
                      ),
                      decoration: pw.BoxDecoration(
                        color: bgColor,
                        borderRadius: pw.BorderRadius.circular(3.5),
                        border: pw.Border.all(color: borderColor, width: 0.8),
                      ),
                      child: pw.Row(
                        children: <pw.Widget>[
                          pw.Text(
                            sanitizePdfText(lbl),
                            style: pw.TextStyle(
                              font: monoBoldFont,
                              fontSize: 5.8,
                              color: borderColor,
                            ),
                          ),
                          if (titleSnippet.isNotEmpty) ...<pw.Widget>[
                            pw.SizedBox(width: 3),
                            pw.Expanded(
                              child: pw.Text(
                                sanitizePdfText(titleSnippet),
                                maxLines: 1,
                                style: const pw.TextStyle(
                                  fontSize: 5.4,
                                  color: _kInk,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                }(),
            ],
          ),
        ),
      ],
    ),
  );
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
    final cit = citationMapper.citationLabelFor(item.workId);
    final tierTag = item.corpusTier == CorpusTier.coreAnchor ? 'T1' : 'T2';
    final firstCol = sanitizePdfText(
      cit != null ? '[$cit] ($tierTag)' : _truncate(item.workId, 8),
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
        style: const pw.TextStyle(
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
        headerStyle: const pw.TextStyle(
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
  required List<String> sortedWorkIds,
  required AcademicCitationMapper citationMapper,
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
  for (final workId in sortedWorkIds) {
    final inc = paperById[workId];
    final exc = excludedByWorkId[workId];
    final work = inc?.work ?? exc?.work ?? evidenceWorkById[workId];
    final tier = inc?.corpusTier ??
        (exc != null ? CorpusTier.negativeBoundary : null);
    final citLabel = citationMapper.citationLabelFor(workId) ??
        _truncate(workId, 8);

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
        padding: const pw.EdgeInsets.only(bottom: 5),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: <pw.Widget>[
            pw.RichText(
              text: pw.TextSpan(
                style: const pw.TextStyle(fontSize: 7.5, color: _kInk),
                children: <pw.InlineSpan>[
                  pw.TextSpan(
                    text: sanitizePdfText('[$citLabel] '),
                    style: pw.TextStyle(
                      font: monoBoldFont,
                      fontSize: 7.1,
                      color: _kInk,
                    ),
                  ),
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
                    style: const pw.TextStyle(fontWeight: pw.FontWeight.bold),
                  ),
                  if (venue != null && venue.isNotEmpty)
                    pw.TextSpan(
                      text: sanitizePdfText('. $venue'),
                      style: const pw.TextStyle(
                        fontStyle: pw.FontStyle.italic,
                        color: _kSlate,
                      ),
                    ),
                  const pw.TextSpan(text: '.'),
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
    );
  }

  return rows;
}

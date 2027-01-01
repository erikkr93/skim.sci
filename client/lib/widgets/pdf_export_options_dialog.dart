import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';

import '../theme/skim_theme.dart';

enum PdfDossierPageFormat {
  a4('A4', '210 × 297 mm'),
  letter('US Letter', '8.5 × 11 in');

  const PdfDossierPageFormat(this.label, this.dimensionsLabel);
  final String label;
  final String dimensionsLabel;

  PdfPageFormat get pdfPageFormat =>
      this == PdfDossierPageFormat.a4 ? PdfPageFormat.a4 : PdfPageFormat.letter;
}

enum PdfDossierAction {
  share,
  preview,
}

/// Configuration returned by [PdfExportOptionsDialog].
class PdfDossierOptions {
  const PdfDossierOptions({
    this.pageFormat = PdfDossierPageFormat.a4,
    this.includeAreaDecomposition = true,
    this.includeParetoAndFrontier = true,
    this.includeGenealogyAndBoundaries = true,
    this.includeExtractionMatrix = true,
    this.action = PdfDossierAction.share,
  });

  final PdfDossierPageFormat pageFormat;
  final bool includeAreaDecomposition;
  final bool includeParetoAndFrontier;
  final bool includeGenealogyAndBoundaries;
  final bool includeExtractionMatrix;
  final PdfDossierAction action;

  bool get hasAnySection =>
      includeAreaDecomposition ||
      includeParetoAndFrontier ||
      includeGenealogyAndBoundaries ||
      includeExtractionMatrix;

  PdfDossierOptions copyWith({
    PdfDossierPageFormat? pageFormat,
    bool? includeAreaDecomposition,
    bool? includeParetoAndFrontier,
    bool? includeGenealogyAndBoundaries,
    bool? includeExtractionMatrix,
    PdfDossierAction? action,
  }) {
    return PdfDossierOptions(
      pageFormat: pageFormat ?? this.pageFormat,
      includeAreaDecomposition:
          includeAreaDecomposition ?? this.includeAreaDecomposition,
      includeParetoAndFrontier:
          includeParetoAndFrontier ?? this.includeParetoAndFrontier,
      includeGenealogyAndBoundaries:
          includeGenealogyAndBoundaries ?? this.includeGenealogyAndBoundaries,
      includeExtractionMatrix:
          includeExtractionMatrix ?? this.includeExtractionMatrix,
      action: action ?? this.action,
    );
  }
}

/// Modal dialog for configuring client-side vector PDF dossier export.
class PdfExportOptionsDialog extends StatefulWidget {
  const PdfExportOptionsDialog({
    super.key,
    required this.areaName,
    this.initialOptions = const PdfDossierOptions(),
    this.synthesisSectionCount,
    this.activeQuestionCount,
    this.excludedBoundaryCount,
    this.extractionQuestionCount,
    this.paperCount,
  });

  final String areaName;
  final PdfDossierOptions initialOptions;
  final int? synthesisSectionCount;
  final int? activeQuestionCount;
  final int? excludedBoundaryCount;
  final int? extractionQuestionCount;
  final int? paperCount;

  static Future<PdfDossierOptions?> show(
    BuildContext context, {
    required String areaName,
    PdfDossierOptions initialOptions = const PdfDossierOptions(),
    int? synthesisSectionCount,
    int? activeQuestionCount,
    int? excludedBoundaryCount,
    int? extractionQuestionCount,
    int? paperCount,
  }) {
    return showDialog<PdfDossierOptions>(
      context: context,
      builder: (BuildContext ctx) => PdfExportOptionsDialog(
        areaName: areaName,
        initialOptions: initialOptions,
        synthesisSectionCount: synthesisSectionCount,
        activeQuestionCount: activeQuestionCount,
        excludedBoundaryCount: excludedBoundaryCount,
        extractionQuestionCount: extractionQuestionCount,
        paperCount: paperCount,
      ),
    );
  }

  @override
  State<PdfExportOptionsDialog> createState() => _PdfExportOptionsDialogState();
}

class _PdfExportOptionsDialogState extends State<PdfExportOptionsDialog> {
  late PdfDossierPageFormat _pageFormat;
  late bool _includeAreaDecomposition;
  late bool _includeParetoAndFrontier;
  late bool _includeGenealogyAndBoundaries;
  late bool _includeExtractionMatrix;

  @override
  void initState() {
    super.initState();
    _pageFormat = widget.initialOptions.pageFormat;
    _includeAreaDecomposition = widget.initialOptions.includeAreaDecomposition;
    _includeParetoAndFrontier = widget.initialOptions.includeParetoAndFrontier;
    _includeGenealogyAndBoundaries =
        widget.initialOptions.includeGenealogyAndBoundaries;
    _includeExtractionMatrix = widget.initialOptions.includeExtractionMatrix;
  }

  bool get _hasAnySection =>
      _includeAreaDecomposition ||
      _includeParetoAndFrontier ||
      _includeGenealogyAndBoundaries ||
      _includeExtractionMatrix;

  void _submit(PdfDossierAction action) {
    if (!_hasAnySection) return;
    Navigator.of(context).pop(
      PdfDossierOptions(
        pageFormat: _pageFormat,
        includeAreaDecomposition: _includeAreaDecomposition,
        includeParetoAndFrontier: _includeParetoAndFrontier,
        includeGenealogyAndBoundaries: _includeGenealogyAndBoundaries,
        includeExtractionMatrix: _includeExtractionMatrix,
        action: action,
      ),
    );
  }

  String _formatCountSuffix(int? count, String singular, String plural) {
    if (count == null) return '';
    return ' ($count ${count == 1 ? singular : plural})';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    final decompSubtitle =
        '§1–§4 canonical sections & custom queries with numeric citations'
        '${_formatCountSuffix(widget.synthesisSectionCount, 'section', 'sections')}';
    final paretoSubtitle =
        'Vector Impact × Feasibility hull plot & ranked Q1–Qk cards'
        '${_formatCountSuffix(widget.activeQuestionCount, 'active question', 'active questions')}';
    final genealogySubtitle =
        'Lineage DAG edges, retired nodes & excluded negative boundaries'
        '${_formatCountSuffix(widget.excludedBoundaryCount, 'excluded work', 'excluded works')}';
    final matrixSubtitle = 'Structured per-paper answers across included corpus'
        '${widget.paperCount != null && widget.extractionQuestionCount != null ? ' (${widget.paperCount} × ${widget.extractionQuestionCount})' : ''}';

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(22, 20, 14, 6),
      contentPadding: const EdgeInsets.fromLTRB(22, 10, 22, 8),
      actionsPadding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
      title: Row(
        children: <Widget>[
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: scheme.primary.withValues(alpha: 0.28),
              ),
            ),
            child: Icon(
              Icons.picture_as_pdf_outlined,
              size: 18,
              color: scheme.primary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('Export PDF Dossier', style: theme.textTheme.titleLarge),
                Text(
                  widget.areaName,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: skimColors.subtleText,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Close',
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('Page format', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final format in PdfDossierPageFormat.values)
                    ChoiceChip(
                      label: Text('${format.label} · ${format.dimensionsLabel}'),
                      selected: _pageFormat == format,
                      onSelected: (bool selected) {
                        if (!selected) return;
                        setState(() => _pageFormat = format);
                      },
                    ),
                ],
              ),
              const SizedBox(height: 18),
              Text('Included sections', style: theme.textTheme.titleSmall),
              const SizedBox(height: 6),
              Material(
                color: skimColors.elevatedBg.withValues(alpha: 0.45),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: skimColors.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: <Widget>[
                    CheckboxListTile(
                      key: const Key('pdf_toggle_area_decomposition'),
                      value: _includeAreaDecomposition,
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text('Part I · Area Decomposition Monograph'),
                      subtitle: Text(decompSubtitle),
                      onChanged: (bool? v) {
                        setState(
                          () => _includeAreaDecomposition = v ?? false,
                        );
                      },
                    ),
                    Divider(height: 1, color: skimColors.border),
                    CheckboxListTile(
                      key: const Key('pdf_toggle_pareto_frontier'),
                      value: _includeParetoAndFrontier,
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text('Part II · Pareto Plot & Frontier Agenda'),
                      subtitle: Text(paretoSubtitle),
                      onChanged: (bool? v) {
                        setState(
                          () => _includeParetoAndFrontier = v ?? false,
                        );
                      },
                    ),
                    Divider(height: 1, color: skimColors.border),
                    CheckboxListTile(
                      key: const Key('pdf_toggle_genealogy_boundaries'),
                      value: _includeGenealogyAndBoundaries,
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text('Part III · Genealogy & Boundaries'),
                      subtitle: Text(genealogySubtitle),
                      onChanged: (bool? v) {
                        setState(
                          () => _includeGenealogyAndBoundaries = v ?? false,
                        );
                      },
                    ),
                    Divider(height: 1, color: skimColors.border),
                    CheckboxListTile(
                      key: const Key('pdf_toggle_extraction_matrix'),
                      value: _includeExtractionMatrix,
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text('Appendix · Per-Paper Extraction Matrix'),
                      subtitle: Text(matrixSubtitle),
                      onChanged: (bool? v) {
                        setState(
                          () => _includeExtractionMatrix = v ?? false,
                        );
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: skimColors.elevatedBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: skimColors.border),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      Icons.offline_bolt_outlined,
                      size: 16,
                      color: skimColors.subtleText,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Generated 100% locally with vector graphics and hyperlinked [T1]/[T2] DOI bibliography. No backend upload required.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: skimColors.subtleText,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (!_hasAnySection) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  'Select at least one section to export.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: skimColors.exclude,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        OutlinedButton.icon(
          key: const Key('pdf_action_preview'),
          onPressed: _hasAnySection
              ? () => _submit(PdfDossierAction.preview)
              : null,
          icon: const Icon(Icons.print_outlined, size: 17),
          label: const Text(kIsWeb ? 'Open / Print' : 'Preview / Print'),
        ),
        FilledButton.icon(
          key: const Key('pdf_action_share'),
          onPressed: _hasAnySection
              ? () => _submit(PdfDossierAction.share)
              : null,
          icon: const Icon(Icons.share_outlined, size: 17),
          label: const Text(kIsWeb ? 'Download PDF' : 'Share / Save PDF'),
        ),
      ],
    );
  }
}

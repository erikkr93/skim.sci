import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/skim_models.dart';
import '../theme/skim_theme.dart';
import 'area_suggestions_dialog.dart';

class AreaFormResult {
  const AreaFormResult({
    required this.name,
    required this.description,
    required this.queryConfig,
    required this.scanEnabled,
  });

  final String name;
  final String description;
  final Map<String, dynamic> queryConfig;
  final bool scanEnabled;
}

class AreaEditorDialog extends StatefulWidget {
  const AreaEditorDialog({super.key, this.existing});

  final ScientificArea? existing;

  static Future<AreaFormResult?> show(
    BuildContext context, {
    ScientificArea? existing,
  }) {
    return showDialog<AreaFormResult>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext ctx) => AreaEditorDialog(existing: existing),
    );
  }

  @override
  State<AreaEditorDialog> createState() => _AreaEditorDialogState();
}

class _AreaEditorDialogState extends State<AreaEditorDialog> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();

  late final TextEditingController _nameController;
  late final TextEditingController _descriptionController;
  late final TextEditingController _keywordsController;
  late final TextEditingController _excludeTermsController;
  late final TextEditingController _arxivCategoriesController;
  late final TextEditingController _biorxivCategoriesController;
  late final TextEditingController _searchQueriesController;
  late bool _scanEnabled;
  late bool _autoDeclineEnabled;
  late double _autoDeclineThreshold;

  @override
  void initState() {
    super.initState();
    final area = widget.existing;
    _nameController = TextEditingController(text: area?.name ?? '');
    _descriptionController =
        TextEditingController(text: area?.description ?? '');
    _keywordsController =
        TextEditingController(text: area?.keywords.join(', ') ?? '');
    _excludeTermsController =
        TextEditingController(text: area?.excludeTerms.join(', ') ?? '');
    _arxivCategoriesController =
        TextEditingController(text: area?.arxivCategories.join(', ') ?? '');
    _biorxivCategoriesController =
        TextEditingController(text: area?.biorxivCategories.join(', ') ?? '');
    _searchQueriesController =
        TextEditingController(text: area?.searchQueries.join('\n') ?? '');
    _scanEnabled = area?.scanEnabled ?? true;
    final savedThreshold = area?.autoDeclineThreshold;
    _autoDeclineEnabled = savedThreshold != null;
    _autoDeclineThreshold = (savedThreshold ?? 0.55).clamp(0.20, 0.90);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _descriptionController.dispose();
    _keywordsController.dispose();
    _excludeTermsController.dispose();
    _arxivCategoriesController.dispose();
    _biorxivCategoriesController.dispose();
    _searchQueriesController.dispose();
    super.dispose();
  }

  List<String> _splitCsv(String input) {
    return input
        .split(',')
        .map((String s) => s.trim())
        .where((String s) => s.isNotEmpty)
        .toList();
  }

  List<String> _splitLines(String input) {
    return input
        .split('\n')
        .map((String s) => s.trim())
        .where((String s) => s.isNotEmpty)
        .toList();
  }

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final existingConfig = Map<String, dynamic>.from(
      widget.existing?.queryConfig ?? const <String, dynamic>{},
    );

    final keywords = _splitCsv(_keywordsController.text);
    final excludeTerms = _splitCsv(_excludeTermsController.text);
    final arxivCategories = _splitCsv(_arxivCategoriesController.text);
    final biorxivCategories = _splitCsv(_biorxivCategoriesController.text);

    existingConfig['keywords'] = keywords;
    existingConfig['exclude_terms'] = excludeTerms;
    if (arxivCategories.isNotEmpty) {
      existingConfig['arxiv_categories'] = arxivCategories;
    } else {
      existingConfig.remove('arxiv_categories');
    }
    if (biorxivCategories.isNotEmpty) {
      existingConfig['biorxiv_categories'] = biorxivCategories;
    } else {
      existingConfig.remove('biorxiv_categories');
    }
    final searchQueries = _splitLines(_searchQueriesController.text);
    if (searchQueries.isNotEmpty) {
      existingConfig['search_queries'] = searchQueries;
    } else {
      existingConfig.remove('search_queries');
    }
    if (_autoDeclineEnabled) {
      existingConfig['auto_decline_threshold'] =
          double.parse(_autoDeclineThreshold.toStringAsFixed(2));
    } else {
      existingConfig.remove('auto_decline_threshold');
    }

    Navigator.of(context).pop(
      AreaFormResult(
        name: _nameController.text.trim(),
        description: _descriptionController.text.trim(),
        queryConfig: existingConfig,
        scanEnabled: _scanEnabled,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    final isEditing = existing != null;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final monoStyle = theme.textTheme.bodyMedium?.copyWith(
      fontFamily: SkimTheme.monoFontFamily,
    );

    final shortId = existing != null
        ? (existing.id.length > 8 ? existing.id.substring(0, 8) : existing.id)
        : null;
    final updatedLabel = existing != null
        ? DateFormat.yMMMd().format(existing.updatedAt.toLocal())
        : null;

    return AlertDialog(
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                isEditing
                    ? Icons.tune_rounded
                    : Icons.add_circle_outline_rounded,
                size: 22,
                color: scheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  isEditing ? 'Edit scientific area' : 'New scientific area',
                ),
              ),
            ],
          ),
          if (shortId != null && updatedLabel != null) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              'ID $shortId · Updated $updatedLabel',
              style: theme.textTheme.labelSmall?.copyWith(
                fontFamily: SkimTheme.monoFontFamily,
                color: skimColors.subtleText,
                fontFeatures: const <FontFeature>[
                  FontFeature.tabularFigures(),
                ],
              ),
            ),
          ],
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540),
        child: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  const _DialogSectionLabel(label: 'CORE IDENTITY'),
                  const SizedBox(height: 8),
                  TextFormField(
                    controller: _nameController,
                    decoration: const InputDecoration(
                      labelText: 'Area name',
                      hintText: 'e.g. Protein diffusion & design',
                    ),
                    textInputAction: TextInputAction.next,
                    validator: (String? value) {
                      if (value == null || value.trim().isEmpty) {
                        return 'Please enter an area name.';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _descriptionController,
                    decoration: const InputDecoration(
                      labelText: 'Research scope (natural language)',
                      hintText:
                          'Describe the questions, methods, and frontiers you want tracked daily.',
                      alignLabelWithHint: true,
                    ),
                    minLines: 3,
                    maxLines: 5,
                    validator: (String? value) {
                      if (value == null || value.trim().length < 10) {
                        return 'Please write a brief description (at least 10 characters).';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 18),
                  const _DialogSectionLabel(label: 'DISCOVERY FILTERS'),
                  const SizedBox(height: 8),
                  TextFormField(
                    controller: _keywordsController,
                    decoration: const InputDecoration(
                      labelText: 'Keywords (comma-separated)',
                      hintText: 'flow matching, de novo binders, SE(3)',
                    ),
                    textInputAction: TextInputAction.next,
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _excludeTermsController,
                    decoration: const InputDecoration(
                      labelText: 'Exclude terms (comma-separated)',
                      hintText: 'survey, benchmark only, clinical trial',
                    ),
                    textInputAction: TextInputAction.next,
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _arxivCategoriesController,
                    style: monoStyle,
                    decoration: const InputDecoration(
                      labelText: 'arXiv categories (optional, comma-separated)',
                      hintText: 'q-bio.BM, cs.LG',
                    ),
                    textInputAction: TextInputAction.next,
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _biorxivCategoriesController,
                    decoration: const InputDecoration(
                      labelText:
                          'bioRxiv categories (optional, comma-separated)',
                      hintText: 'bioinformatics, neuroscience, genomics',
                    ),
                    textInputAction: TextInputAction.next,
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _searchQueriesController,
                    style: monoStyle,
                    decoration: const InputDecoration(
                      labelText:
                          'Search queries (one per line — leave empty for auto-generation)',
                      hintText:
                          'protein diffusion design\nSE(3) flow matching binders',
                      alignLabelWithHint: true,
                    ),
                    minLines: 3,
                    maxLines: 5,
                  ),
                  const SizedBox(height: 18),
                  const _DialogSectionLabel(label: 'PIPELINE AUTOMATION'),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: skimColors.elevatedBg.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: skimColors.border),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        if (isEditing) ...<Widget>[
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            leading: Icon(
                              Icons.auto_fix_high_outlined,
                              size: 20,
                              color: scheme.primary,
                            ),
                            title: const Text(
                              'Suggest refinements from Core Anchors & feedback…',
                            ),
                            subtitle: Text(
                              'Review and edit non-destructive proposals before updating scope or queries.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: skimColors.subtleText,
                              ),
                            ),
                            trailing: Icon(
                              Icons.chevron_right_rounded,
                              color: skimColors.subtleText,
                            ),
                            onTap: () async {
                              final accepted = await AreaSuggestionsDialog.show(
                                context,
                                area: existing,
                              );
                              if (accepted != null && mounted) {
                                Navigator.of(context).pop();
                              }
                            },
                          ),
                          Divider(height: 8, color: skimColors.border),
                        ],
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: const Text('Daily discovery scan enabled'),
                          subtitle: Text(
                            'Each area is scanned and analyzed independently.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: skimColors.subtleText,
                            ),
                          ),
                          value: _scanEnabled,
                          onChanged: (bool value) =>
                              setState(() => _scanEnabled = value),
                        ),
                        Divider(height: 8, color: skimColors.border),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: const Text('Auto-decline low-match papers'),
                          subtitle: Text(
                            'Papers below this match % are recorded as auto-declined so they will not reappear on future scans.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: skimColors.subtleText,
                            ),
                          ),
                          value: _autoDeclineEnabled,
                          onChanged: (bool value) =>
                              setState(() => _autoDeclineEnabled = value),
                        ),
                        if (_autoDeclineEnabled)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Row(
                              children: <Widget>[
                                Text(
                                  'Auto-decline below ${(_autoDeclineThreshold * 100).round()}%',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    fontWeight: FontWeight.w600,
                                    fontFeatures: const <FontFeature>[
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Slider(
                                    value: _autoDeclineThreshold,
                                    min: 0.20,
                                    max: 0.90,
                                    divisions: 14,
                                    label:
                                        '${(_autoDeclineThreshold * 100).round()}%',
                                    onChanged: (double value) => setState(
                                      () => _autoDeclineThreshold = value,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(isEditing ? 'Save changes' : 'Create area'),
        ),
      ],
    );
  }
}

class _DialogSectionLabel extends StatelessWidget {
  const _DialogSectionLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final skimColors = SkimColors.of(context);
    return Text(
      label,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.9,
        color: skimColors.subtleText,
      ),
    );
  }
}

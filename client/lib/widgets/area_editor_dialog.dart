import 'package:flutter/material.dart';

import '../models/skim_models.dart';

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
  bool _regenerateQueries = false;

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
    if (_regenerateQueries) {
      existingConfig.remove('search_queries');
    } else {
      final searchQueries = _splitLines(_searchQueriesController.text);
      if (searchQueries.isNotEmpty) {
        existingConfig['search_queries'] = searchQueries;
      } else {
        existingConfig.remove('search_queries');
      }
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
    final isEditing = widget.existing != null;
    final theme = Theme.of(context);

    return AlertDialog(
      title: Text(isEditing ? 'Edit scientific area' : 'New scientific area'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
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
                const SizedBox(height: 14),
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
                    labelText: 'bioRxiv categories (optional, comma-separated)',
                    hintText: 'bioinformatics, neuroscience, genomics',
                  ),
                  textInputAction: TextInputAction.next,
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _searchQueriesController,
                  enabled: !_regenerateQueries,
                  decoration: InputDecoration(
                    labelText:
                        'Search queries (one per line — leave empty for auto-generation)',
                    hintText: 'protein diffusion design\nSE(3) flow matching binders',
                    alignLabelWithHint: true,
                    helperText: _regenerateQueries
                        ? 'Saved queries will be cleared and regenerated on the next scan.'
                        : null,
                  ),
                  minLines: 3,
                  maxLines: 5,
                ),
                if (isEditing) ...<Widget>[
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: const Text('Regenerate search queries on next scan'),
                    subtitle: Text(
                      'Clears saved search_queries so fresh queries are generated.',
                      style: theme.textTheme.bodySmall,
                    ),
                    value: _regenerateQueries,
                    onChanged: (bool? value) =>
                        setState(() => _regenerateQueries = value ?? false),
                  ),
                ],
                const SizedBox(height: 12),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Daily discovery scan enabled'),
                  subtitle: Text(
                    'Each area is scanned and analyzed independently.',
                    style: theme.textTheme.bodySmall,
                  ),
                  value: _scanEnabled,
                  onChanged: (bool value) =>
                      setState(() => _scanEnabled = value),
                ),
              ],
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

import 'package:flutter/material.dart';

import '../models/skim_models.dart';
import '../theme/skim_theme.dart';
import 'status_badges.dart';

class SeedPaperFormResult {
  const SeedPaperFormResult({
    this.doi,
    this.arxivId,
    this.title,
  });

  final String? doi;
  final String? arxivId;
  final String? title;
}

class SeedPaperDialog extends StatefulWidget {
  const SeedPaperDialog({super.key, required this.areaName});

  final String areaName;

  static Future<SeedPaperFormResult?> show(
    BuildContext context, {
    required String areaName,
  }) {
    return showDialog<SeedPaperFormResult>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext ctx) => SeedPaperDialog(areaName: areaName),
    );
  }

  @override
  State<SeedPaperDialog> createState() => _SeedPaperDialogState();
}

class _SeedPaperDialogState extends State<SeedPaperDialog> {
  static final RegExp _doiPrefixPattern = RegExp(
    r'^(?:https?://(?:dx\.)?doi\.org/|doi:\s*)',
    caseSensitive: false,
  );
  static final RegExp _arxivPrefixPattern = RegExp(
    r'^(?:https?://(?:export\.)?arxiv\.org/(?:abs|pdf)/|arxiv:\s*)',
    caseSensitive: false,
  );
  static final RegExp _pdfSuffixPattern = RegExp(
    r'\.pdf$',
    caseSensitive: false,
  );

  final TextEditingController _doiController = TextEditingController();
  final TextEditingController _arxivIdController = TextEditingController();
  final TextEditingController _titleController = TextEditingController();
  String? _validationError;

  @override
  void dispose() {
    _doiController.dispose();
    _arxivIdController.dispose();
    _titleController.dispose();
    super.dispose();
  }

  void _clearError() {
    if (_validationError != null) {
      setState(() => _validationError = null);
    }
  }

  String _cleanDoi(String raw) {
    var cleaned = raw.trim().replaceFirst(_doiPrefixPattern, '').trim();
    while (cleaned.endsWith('/')) {
      cleaned = cleaned.substring(0, cleaned.length - 1).trim();
    }
    return cleaned;
  }

  String _cleanArxivId(String raw) {
    var cleaned = raw.trim().replaceFirst(_arxivPrefixPattern, '').trim();
    final queryIdx = cleaned.indexOf('?');
    if (queryIdx != -1) {
      cleaned = cleaned.substring(0, queryIdx);
    }
    final hashIdx = cleaned.indexOf('#');
    if (hashIdx != -1) {
      cleaned = cleaned.substring(0, hashIdx);
    }
    cleaned = cleaned.replaceFirst(_pdfSuffixPattern, '').trim();
    while (cleaned.endsWith('/')) {
      cleaned = cleaned.substring(0, cleaned.length - 1).trim();
    }
    return cleaned;
  }

  void _submit() {
    var rawDoi = _doiController.text.trim();
    var rawArxiv = _arxivIdController.text.trim();
    final title = _titleController.text.trim();

    // If a user pasted an arXiv URL/prefix into the DOI field while arXiv is empty,
    // route it cleanly to arXiv (and vice versa for DOI URLs pasted into arXiv).
    if (rawArxiv.isEmpty && _arxivPrefixPattern.hasMatch(rawDoi)) {
      rawArxiv = rawDoi;
      rawDoi = '';
    } else if (rawDoi.isEmpty &&
        (_doiPrefixPattern.hasMatch(rawArxiv) || rawArxiv.startsWith('10.'))) {
      rawDoi = rawArxiv;
      rawArxiv = '';
    }

    final doi = _cleanDoi(rawDoi);
    final arxivId = _cleanArxivId(rawArxiv);

    if (doi.isEmpty && arxivId.isEmpty) {
      setState(() {
        _validationError = 'Please enter a DOI or an arXiv ID (or paste its URL).';
      });
      return;
    }

    Navigator.of(context).pop(
      SeedPaperFormResult(
        doi: doi.isNotEmpty ? doi : null,
        arxivId: arxivId.isNotEmpty ? arxivId : null,
        title: title.isNotEmpty ? title : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final errorText = _validationError;
    final monoInputStyle = theme.textTheme.bodyMedium?.copyWith(
      fontFamily: SkimTheme.monoFontFamily,
    );

    return AlertDialog(
      title: Row(
        children: <Widget>[
          Icon(Icons.bookmark_add_outlined, size: 22, color: scheme.primary),
          const SizedBox(width: 10),
          const Expanded(child: Text('Add Core Anchor paper')),
          const SizedBox(width: 8),
          const CorpusTierBadge(
            tier: CorpusTier.coreAnchor,
            compact: true,
            labelOverride: 'Tier 1 · Defining',
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  'Anchor discovery and synthesis for "${widget.areaName}" with a Core Anchor (Tier 1 · Defining) paper that squarely defines the canonical problem space and baselines. '
                  'Enter a DOI or arXiv ID — full doi.org and arxiv.org URLs are stripped automatically.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: skimColors.subtleText,
                  ),
                ),
                const SizedBox(height: 16),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _doiController,
                  builder: (
                    BuildContext context,
                    TextEditingValue value,
                    Widget? _,
                  ) {
                    return TextField(
                      controller: _doiController,
                      style: monoInputStyle,
                      decoration: InputDecoration(
                        labelText: 'DOI',
                        hintText: '10.1038/... or https://doi.org/...',
                        prefixIcon: const Icon(Icons.link_rounded, size: 18),
                        suffixIcon: value.text.isNotEmpty
                            ? IconButton(
                                tooltip: 'Clear DOI',
                                icon: const Icon(Icons.close, size: 16),
                                onPressed: () {
                                  _doiController.clear();
                                  _clearError();
                                },
                              )
                            : null,
                      ),
                      textInputAction: TextInputAction.next,
                      onChanged: (String _) => _clearError(),
                    );
                  },
                ),
                const SizedBox(height: 14),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _arxivIdController,
                  builder: (
                    BuildContext context,
                    TextEditingValue value,
                    Widget? _,
                  ) {
                    return TextField(
                      controller: _arxivIdController,
                      style: monoInputStyle,
                      decoration: InputDecoration(
                        labelText: 'arXiv ID',
                        hintText: '2501.12345 or https://arxiv.org/abs/...',
                        prefixIcon: const Icon(Icons.tag_rounded, size: 18),
                        suffixIcon: value.text.isNotEmpty
                            ? IconButton(
                                tooltip: 'Clear arXiv ID',
                                icon: const Icon(Icons.close, size: 16),
                                onPressed: () {
                                  _arxivIdController.clear();
                                  _clearError();
                                },
                              )
                            : null,
                      ),
                      textInputAction: TextInputAction.next,
                      onChanged: (String _) => _clearError(),
                    );
                  },
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _titleController,
                  decoration: const InputDecoration(
                    labelText: 'Optional title',
                    hintText: 'Hydrated automatically on next scan if omitted',
                    prefixIcon: Icon(Icons.article_outlined, size: 18),
                  ),
                  textInputAction: TextInputAction.done,
                  onSubmitted: (String _) => _submit(),
                ),
                if (errorText != null) ...<Widget>[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: skimColors.exclude.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: skimColors.exclude.withValues(alpha: 0.36),
                      ),
                    ),
                    child: Row(
                      children: <Widget>[
                        Icon(
                          Icons.error_outline_rounded,
                          size: 16,
                          color: skimColors.exclude,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            errorText,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: skimColors.exclude,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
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
        FilledButton.icon(
          onPressed: _submit,
          icon: const Icon(Icons.add, size: 18),
          label: const Text('Add Core Anchor'),
        ),
      ],
    );
  }
}

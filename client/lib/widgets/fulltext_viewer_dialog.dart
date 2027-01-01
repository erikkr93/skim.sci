import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/skim_models.dart';
import '../theme/skim_theme.dart';
import 'status_badges.dart';

/// In-app reader for stored Markdown full-text files (`works/<id>/fulltext.md`).
class FulltextViewerDialog extends StatefulWidget {
  const FulltextViewerDialog({
    super.key,
    required this.title,
    required this.source,
    required this.storagePath,
    required this.markdownText,
    this.onRemove,
  });

  final String title;
  final FulltextSource source;
  final String storagePath;
  final String markdownText;
  final Future<void> Function()? onRemove;

  static Future<void> show(
    BuildContext context, {
    required String title,
    required FulltextSource source,
    required String storagePath,
    required String markdownText,
    Future<void> Function()? onRemove,
  }) {
    return showDialog<void>(
      context: context,
      builder: (BuildContext ctx) => FulltextViewerDialog(
        title: title,
        source: source,
        storagePath: storagePath,
        markdownText: markdownText,
        onRemove: onRemove,
      ),
    );
  }

  @override
  State<FulltextViewerDialog> createState() => _FulltextViewerDialogState();
}

class _FulltextViewerDialogState extends State<FulltextViewerDialog> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  bool _removing = false;

  late final List<String> _paragraphs;
  late final int _wordCount;
  late final int _charCount;

  @override
  void initState() {
    super.initState();
    final trimmed = widget.markdownText.trim();
    _charCount = trimmed.length;
    _wordCount = trimmed.isEmpty
        ? 0
        : trimmed.split(RegExp(r'\s+')).where((String w) => w.isNotEmpty).length;
    _paragraphs = trimmed.isEmpty
        ? const <String>[]
        : trimmed
            .split(RegExp(r'\n\s*\n'))
            .map((String p) => p.trim())
            .where((String p) => p.isNotEmpty)
            .toList();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _copyAll() async {
    await Clipboard.setData(ClipboardData(text: widget.markdownText));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        const SnackBar(
          duration: Duration(seconds: 2),
          content: Text('Full text copied to clipboard.'),
        ),
      );
  }

  Future<void> _handleRemove() async {
    final onRemove = widget.onRemove;
    if (onRemove == null || _removing) return;
    setState(() => _removing = true);
    try {
      await onRemove();
      if (mounted) {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) {
        setState(() => _removing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final needle = _query.trim().toLowerCase();
    final filteredParagraphs = needle.isEmpty
        ? _paragraphs
        : _paragraphs
            .where((String p) => p.toLowerCase().contains(needle))
            .toList();
    final displayedText = filteredParagraphs.join('\n\n');

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(22, 18, 14, 8),
      contentPadding: const EdgeInsets.fromLTRB(22, 6, 22, 8),
      actionsPadding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
      title: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  widget.title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    StatusPill(
                      label: widget.source.label,
                      color: skimColors.info,
                      compact: true,
                    ),
                    Text(
                      '$_wordCount words · $_charCount chars',
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontFamily: SkimTheme.monoFontFamily,
                        color: skimColors.subtleText,
                      ),
                    ),
                    if (widget.storagePath.trim().isNotEmpty)
                      Text(
                        widget.storagePath,
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontFamily: SkimTheme.monoFontFamily,
                          color: skimColors.subtleText,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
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
      content: SizedBox(
        width: 780,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              TextField(
                controller: _searchController,
                onChanged: (String value) => setState(() => _query = value),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'Filter paragraphs…',
                  prefixIcon: const Icon(Icons.search_rounded, size: 18),
                  suffixIcon: _query.isNotEmpty
                      ? IconButton(
                          tooltip: 'Clear filter',
                          visualDensity: VisualDensity.compact,
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                          icon: const Icon(Icons.close_rounded, size: 16),
                        )
                      : null,
                ),
              ),
              if (needle.isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                Text(
                  '${filteredParagraphs.length} of ${_paragraphs.length} '
                  'paragraph${_paragraphs.length == 1 ? '' : 's'} match',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: skimColors.subtleText,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Flexible(
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: skimColors.elevatedBg,
                    borderRadius: const BorderRadius.all(Radius.circular(10)),
                    border: Border.all(color: skimColors.border),
                  ),
                  child: displayedText.isEmpty
                      ? Center(
                          child: Text(
                            needle.isEmpty
                                ? 'Stored full text is empty.'
                                : 'No paragraphs match "${_query.trim()}".',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: skimColors.subtleText,
                            ),
                          ),
                        )
                      : SingleChildScrollView(
                          child: SelectableText(
                            displayedText,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              height: 1.5,
                              color: theme.colorScheme.onSurface,
                            ),
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        if (widget.onRemove != null)
          TextButton.icon(
            onPressed: _removing ? null : _handleRemove,
            style: TextButton.styleFrom(
              foregroundColor: skimColors.exclude,
            ),
            icon: _removing
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.delete_outline_rounded, size: 18),
            label: Text(_removing ? 'Removing...' : 'Remove full text'),
          ),
        OutlinedButton.icon(
          onPressed: widget.markdownText.trim().isEmpty ? null : _copyAll,
          icon: const Icon(Icons.copy_rounded, size: 17),
          label: const Text('Copy full text'),
        ),
        FilledButton.tonal(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

import 'package:flutter/material.dart';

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

  void _submit() {
    final doi = _doiController.text.trim();
    final arxivId = _arxivIdController.text.trim();
    final title = _titleController.text.trim();

    if (doi.isEmpty && arxivId.isEmpty) {
      setState(() {
        _validationError = 'Please enter a DOI or an arXiv ID.';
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
    final errorText = _validationError;

    return AlertDialog(
      title: const Text('Add seed paper'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                'Anchor discovery for "${widget.areaName}" with a known paper. '
                'Provide at least a DOI or an arXiv ID.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _doiController,
                decoration: const InputDecoration(
                  labelText: 'DOI',
                  hintText: '10.1038/...',
                ),
                textInputAction: TextInputAction.next,
                onChanged: (String _) => _clearError(),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _arxivIdController,
                decoration: const InputDecoration(
                  labelText: 'arXiv ID',
                  hintText: '2501.12345',
                ),
                textInputAction: TextInputAction.next,
                onChanged: (String _) => _clearError(),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _titleController,
                decoration: const InputDecoration(
                  labelText: 'Optional title',
                  hintText: 'Hydrated automatically on next scan if omitted',
                ),
                textInputAction: TextInputAction.done,
                onSubmitted: (String _) => _submit(),
              ),
              if (errorText != null) ...<Widget>[
                const SizedBox(height: 12),
                Text(
                  errorText,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                    fontWeight: FontWeight.w600,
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
        FilledButton(
          onPressed: _submit,
          child: const Text('Add seed'),
        ),
      ],
    );
  }
}

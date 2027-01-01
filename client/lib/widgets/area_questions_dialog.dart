import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import 'status_badges.dart';

String _slugifyQuestionKey(String raw) {
  final lower = raw.trim().toLowerCase();
  final replaced = lower.replaceAll(RegExp(r'[^a-z0-9]+'), '_');
  var trimmed = replaced.replaceAll(RegExp(r'^_+|_+$'), '');
  if (trimmed.isEmpty) {
    return 'custom_${DateTime.now().millisecondsSinceEpoch}';
  }
  if (trimmed.length > 48) {
    trimmed = trimmed.substring(0, 48).replaceAll(RegExp(r'_+$'), '');
  }
  return trimmed.isEmpty
      ? 'custom_${DateTime.now().millisecondsSinceEpoch}'
      : trimmed;
}

String _uniqueQuestionKey(String raw, Set<String> existingKeys) {
  final base = _slugifyQuestionKey(raw);
  if (!existingKeys.contains(base)) return base;
  var counter = 2;
  while (existingKeys.contains('${base}_$counter')) {
    counter++;
  }
  return '${base}_$counter';
}

/// Modal dialog for managing per-paper extraction questions and area-wide
/// synthesis questions for a [ScientificArea].
class AreaQuestionsDialog extends StatelessWidget {
  const AreaQuestionsDialog({super.key, required this.area});

  final ScientificArea area;

  static Future<void> show(
    BuildContext context, {
    required ScientificArea area,
    int initialTabIndex = 0,
  }) {
    return showDialog<void>(
      context: context,
      builder: (BuildContext ctx) => DefaultTabController(
        length: 2,
        initialIndex: initialTabIndex.clamp(0, 1),
        child: AreaQuestionsDialog(area: area),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      backgroundColor: skimColors.cardBg,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: skimColors.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: 680,
          maxHeight: 640,
        ),
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
              child: Row(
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
                      Icons.quiz_outlined,
                      size: 18,
                      color: scheme.primary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Area questions',
                          style: theme.textTheme.titleLarge,
                        ),
                        Text(
                          area.name,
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
            ),
            TabBar(
              tabs: const <Tab>[
                Tab(
                  icon: Icon(Icons.table_chart_outlined, size: 18),
                  text: 'Per-paper table',
                ),
                Tab(
                  icon: Icon(Icons.auto_awesome_outlined, size: 18),
                  text: 'Area synthesis',
                ),
              ],
              labelColor: scheme.primary,
              unselectedLabelColor: skimColors.subtleText,
              indicatorColor: scheme.primary,
            ),
            Divider(height: 1, color: skimColors.border),
            Expanded(
              child: TabBarView(
                children: <Widget>[
                  _ExtractionQuestionsTab(area: area),
                  _SynthesisQuestionsTab(area: area),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ExtractionQuestionsTab extends ConsumerStatefulWidget {
  const _ExtractionQuestionsTab({required this.area});

  final ScientificArea area;

  @override
  ConsumerState<_ExtractionQuestionsTab> createState() =>
      _ExtractionQuestionsTabState();
}

class _ExtractionQuestionsTabState
    extends ConsumerState<_ExtractionQuestionsTab> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _labelController = TextEditingController();
  final TextEditingController _promptController = TextEditingController();
  final Set<String> _busyIds = <String>{};
  bool _isAdding = false;

  @override
  void dispose() {
    _labelController.dispose();
    _promptController.dispose();
    super.dispose();
  }

  Future<void> _toggleActive(
    AreaExtractionQuestion question,
    bool isActive,
  ) async {
    if (_busyIds.contains(question.id)) return;
    setState(() => _busyIds.add(question.id));
    try {
      await ref.read(skimRepositoryProvider).upsertExtractionQuestion(
            areaId: widget.area.id,
            id: question.id,
            key: question.key,
            label: question.label,
            questionText: question.questionText,
            displayOrder: question.displayOrder,
            isActive: isActive,
          );
      ref.invalidate(extractionQuestionsProvider(widget.area.id));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not update question: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _busyIds.remove(question.id));
      }
    }
  }

  Future<void> _deleteQuestion(AreaExtractionQuestion question) async {
    if (question.isDefault || _busyIds.contains(question.id)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) {
        final errScheme = Theme.of(ctx).colorScheme;
        return AlertDialog(
          title: const Text('Delete extraction question?'),
          content: Text(
            'Remove the "${question.label}" column from future paper extractions?',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: errScheme.error,
                foregroundColor: errScheme.onError,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busyIds.add(question.id));
    try {
      await ref
          .read(skimRepositoryProvider)
          .deleteExtractionQuestion(question.id);
      ref.invalidate(extractionQuestionsProvider(widget.area.id));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Deleted "${question.label}".')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not delete question: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _busyIds.remove(question.id));
      }
    }
  }

  Future<void> _addQuestion(List<AreaExtractionQuestion> existing) async {
    final formState = _formKey.currentState;
    if (formState == null || !formState.validate() || _isAdding) return;

    final label = _labelController.text.trim();
    final prompt = _promptController.text.trim();
    final existingKeys =
        existing.map((AreaExtractionQuestion q) => q.key).toSet();
    final key = _uniqueQuestionKey(label, existingKeys);
    var maxOrder = 0;
    for (final q in existing) {
      if (q.displayOrder > maxOrder) maxOrder = q.displayOrder;
    }

    setState(() => _isAdding = true);
    try {
      await ref.read(skimRepositoryProvider).upsertExtractionQuestion(
            areaId: widget.area.id,
            key: key,
            label: label,
            questionText: prompt,
            displayOrder: maxOrder + 10,
            isActive: true,
          );
      ref.invalidate(extractionQuestionsProvider(widget.area.id));
      _labelController.clear();
      _promptController.clear();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Added extraction column "$label".')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not add question: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _isAdding = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final questionsAsync =
        ref.watch(extractionQuestionsProvider(widget.area.id));
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    return questionsAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (Object error, StackTrace _) => _QuestionsErrorState(
        message: 'Could not load extraction questions: $error',
        onRetry: () =>
            ref.invalidate(extractionQuestionsProvider(widget.area.id)),
      ),
      data: (List<AreaExtractionQuestion> questions) {
        final activeCount =
            questions.where((AreaExtractionQuestion q) => q.isActive).length;

        return ListView(
          padding: const EdgeInsets.all(16),
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    'Active questions become structured columns extracted for every included paper.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: skimColors.subtleText,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                StatusPill(
                  label: '$activeCount/${questions.length} active',
                  color: scheme.primary,
                  compact: true,
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (questions.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  'No extraction questions configured yet. Add one below.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: skimColors.subtleText,
                  ),
                ),
              )
            else
              for (final q in questions) ...<Widget>[
                _QuestionTile(
                  title: q.label,
                  keySlug: q.key,
                  subtitle: q.questionText,
                  isDefault: q.isDefault,
                  isActive: q.isActive,
                  isBusy: _busyIds.contains(q.id),
                  onToggle: (bool val) => _toggleActive(q, val),
                  onDelete: q.isDefault ? null : () => _deleteQuestion(q),
                ),
                const SizedBox(height: 8),
              ],
            const SizedBox(height: 12),
            Divider(color: skimColors.border),
            const SizedBox(height: 12),
            Form(
              key: _formKey,
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: skimColors.elevatedBg.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: skimColors.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Text(
                      'Add extraction column',
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 10),
                    TextFormField(
                      controller: _labelController,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'Column label',
                        hintText: 'e.g. Dataset, Effect size, Model family',
                        isDense: true,
                      ),
                      validator: (String? value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Enter a short column label.';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 10),
                    TextFormField(
                      controller: _promptController,
                      minLines: 2,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'Question prompt',
                        hintText:
                            'e.g. What primary dataset or cohort did the authors evaluate on?',
                        isDense: true,
                      ),
                      validator: (String? value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Enter the question prompt to extract.';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton.icon(
                        onPressed:
                            _isAdding ? null : () => _addQuestion(questions),
                        icon: _isAdding
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.add, size: 18),
                        label: Text(_isAdding ? 'Adding...' : 'Add question'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _SynthesisQuestionsTab extends ConsumerStatefulWidget {
  const _SynthesisQuestionsTab({required this.area});

  final ScientificArea area;

  @override
  ConsumerState<_SynthesisQuestionsTab> createState() =>
      _SynthesisQuestionsTabState();
}

class _SynthesisQuestionsTabState
    extends ConsumerState<_SynthesisQuestionsTab> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _questionController = TextEditingController();
  final Set<String> _busyIds = <String>{};
  bool _isAdding = false;

  @override
  void dispose() {
    _questionController.dispose();
    super.dispose();
  }

  Future<void> _toggleActive(
    AreaSynthesisQuestion question,
    bool isActive,
  ) async {
    if (_busyIds.contains(question.id)) return;
    setState(() => _busyIds.add(question.id));
    try {
      await ref.read(skimRepositoryProvider).upsertSynthesisQuestion(
            areaId: widget.area.id,
            id: question.id,
            key: question.key,
            questionText: question.questionText,
            displayOrder: question.displayOrder,
            isActive: isActive,
          );
      ref.invalidate(synthesisQuestionsProvider(widget.area.id));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not update synthesis question: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _busyIds.remove(question.id));
      }
    }
  }

  Future<void> _deleteQuestion(AreaSynthesisQuestion question) async {
    if (question.isDefault || _busyIds.contains(question.id)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) {
        final errScheme = Theme.of(ctx).colorScheme;
        return AlertDialog(
          title: const Text('Delete synthesis question?'),
          content: const Text(
            'Remove this macro question and stop synthesizing answers for it?',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: errScheme.error,
                foregroundColor: errScheme.onError,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busyIds.add(question.id));
    try {
      await ref
          .read(skimRepositoryProvider)
          .deleteSynthesisQuestion(question.id);
      ref.invalidate(synthesisQuestionsProvider(widget.area.id));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Deleted synthesis question.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not delete synthesis question: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _busyIds.remove(question.id));
      }
    }
  }

  Future<void> _addQuestion(List<AreaSynthesisQuestion> existing) async {
    final formState = _formKey.currentState;
    if (formState == null || !formState.validate() || _isAdding) return;

    final questionText = _questionController.text.trim();
    final existingKeys =
        existing.map((AreaSynthesisQuestion q) => q.key).toSet();
    final key = _uniqueQuestionKey(questionText, existingKeys);
    var maxOrder = 0;
    for (final q in existing) {
      if (q.displayOrder > maxOrder) maxOrder = q.displayOrder;
    }

    setState(() => _isAdding = true);
    try {
      await ref.read(skimRepositoryProvider).upsertSynthesisQuestion(
            areaId: widget.area.id,
            key: key,
            questionText: questionText,
            displayOrder: maxOrder + 10,
            isActive: true,
          );
      ref.invalidate(synthesisQuestionsProvider(widget.area.id));
      _questionController.clear();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Added area synthesis question.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not add synthesis question: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _isAdding = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final questionsAsync =
        ref.watch(synthesisQuestionsProvider(widget.area.id));
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);

    return questionsAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (Object error, StackTrace _) => _QuestionsErrorState(
        message: 'Could not load synthesis questions: $error',
        onRetry: () =>
            ref.invalidate(synthesisQuestionsProvider(widget.area.id)),
      ),
      data: (List<AreaSynthesisQuestion> questions) {
        final activeCount =
            questions.where((AreaSynthesisQuestion q) => q.isActive).length;

        return ListView(
          padding: const EdgeInsets.all(16),
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    'Active macro questions are answered across your Core Anchors (Tier 1 · Defining) and Peripheral / Partial (Tier 2 · Bridging) papers in the Insights tab.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: skimColors.subtleText,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                StatusPill(
                  label: '$activeCount/${questions.length} active',
                  color: skimColors.frontier,
                  compact: true,
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (questions.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  'No synthesis questions configured yet. Add one below.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: skimColors.subtleText,
                  ),
                ),
              )
            else
              for (final q in questions) ...<Widget>[
                _QuestionTile(
                  title: q.questionText,
                  keySlug: q.key,
                  isDefault: q.isDefault,
                  isActive: q.isActive,
                  isBusy: _busyIds.contains(q.id),
                  onToggle: (bool val) => _toggleActive(q, val),
                  onDelete: q.isDefault ? null : () => _deleteQuestion(q),
                ),
                const SizedBox(height: 8),
              ],
            const SizedBox(height: 12),
            Divider(color: skimColors.border),
            const SizedBox(height: 12),
            Form(
              key: _formKey,
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: skimColors.elevatedBg.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: skimColors.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Text(
                      'Add synthesis question',
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 10),
                    TextFormField(
                      controller: _questionController,
                      minLines: 2,
                      maxLines: 4,
                      decoration: const InputDecoration(
                        labelText: 'Question text',
                        hintText:
                            'e.g. Which experimental bottlenecks remain unresolved across these papers?',
                        isDense: true,
                      ),
                      validator: (String? value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Enter a synthesis question.';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton.icon(
                        onPressed:
                            _isAdding ? null : () => _addQuestion(questions),
                        icon: _isAdding
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.add, size: 18),
                        label: Text(_isAdding ? 'Adding...' : 'Add question'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _QuestionTile extends StatelessWidget {
  const _QuestionTile({
    required this.title,
    required this.keySlug,
    this.subtitle,
    required this.isDefault,
    required this.isActive,
    required this.isBusy,
    required this.onToggle,
    this.onDelete,
  });

  final String title;
  final String keySlug;
  final String? subtitle;
  final bool isDefault;
  final bool isActive;
  final bool isBusy;
  final ValueChanged<bool> onToggle;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final description = subtitle;
    final deleteCallback = onDelete;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: isActive
            ? skimColors.cardBg
            : skimColors.elevatedBg.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isActive
              ? scheme.primary.withValues(alpha: 0.35)
              : skimColors.border,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Expanded(
            child: Opacity(
              opacity: isActive ? 1.0 : 0.6,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      Text(
                        title,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: skimColors.elevatedBg,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: skimColors.border),
                        ),
                        child: Text(
                          keySlug,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontFamily: SkimTheme.monoFontFamily,
                            fontSize: 10.5,
                            color: skimColors.subtleText,
                          ),
                        ),
                      ),
                      if (isDefault)
                        StatusPill(
                          label: 'Default',
                          color: skimColors.neutral,
                          compact: true,
                        ),
                    ],
                  ),
                  if (description != null && description.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 4),
                    Text(
                      description,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: skimColors.subtleText,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (deleteCallback != null)
            IconButton(
              tooltip: 'Delete question',
              onPressed: isBusy ? null : deleteCallback,
              icon: Icon(
                Icons.delete_outline,
                size: 20,
                color: skimColors.exclude,
              ),
            ),
          Switch(
            value: isActive,
            onChanged: isBusy ? null : onToggle,
          ),
        ],
      ),
    );
  }
}

class _QuestionsErrorState extends StatelessWidget {
  const _QuestionsErrorState({
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final skimColors = SkimColors.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.error_outline,
              size: 36,
              color: skimColors.exclude,
            ),
            const SizedBox(height: 10),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton.tonal(
              onPressed: onRetry,
              child: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }
}

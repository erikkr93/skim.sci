import 'package:flutter/material.dart';

import '../models/skim_models.dart';
import '../theme/skim_theme.dart';
import 'status_badges.dart';

typedef SaveFrontierConfigCallback = Future<void> Function({
  required QuestionHorizon horizon,
  required List<String> frontierConstraints,
});

/// Bottom sheet / dialog for configuring per-area [QuestionHorizon],
/// `frontierConstraints`, and inspecting dismissed negative boundary questions.
class FrontierHorizonSheet extends StatefulWidget {
  const FrontierHorizonSheet({
    super.key,
    required this.area,
    required this.dismissedQuestions,
    required this.onSave,
    this.onDiscussBoundary,
  });

  final ScientificArea area;
  final List<ScientificQuestion> dismissedQuestions;
  final SaveFrontierConfigCallback onSave;
  final ValueChanged<ScientificQuestion>? onDiscussBoundary;

  static Future<bool?> show(
    BuildContext context, {
    required ScientificArea area,
    required List<ScientificQuestion> dismissedQuestions,
    required SaveFrontierConfigCallback onSave,
    ValueChanged<ScientificQuestion>? onDiscussBoundary,
  }) {
    final isWide = MediaQuery.sizeOf(context).width >= 720;
    if (isWide) {
      return showDialog<bool>(
        context: context,
        builder: (BuildContext ctx) => Dialog(
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560, maxHeight: 720),
            child: FrontierHorizonSheet(
              area: area,
              dismissedQuestions: dismissedQuestions,
              onSave: onSave,
              onDiscussBoundary: onDiscussBoundary,
            ),
          ),
        ),
      );
    }
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (BuildContext ctx) => FrontierHorizonSheet(
        area: area,
        dismissedQuestions: dismissedQuestions,
        onSave: onSave,
        onDiscussBoundary: onDiscussBoundary,
      ),
    );
  }

  @override
  State<FrontierHorizonSheet> createState() => _FrontierHorizonSheetState();
}

class _FrontierHorizonSheetState extends State<FrontierHorizonSheet> {
  final TextEditingController _constraintController = TextEditingController();
  late QuestionHorizon _horizon = widget.area.questionHorizon;
  late final List<String> _constraints =
      List<String>.from(widget.area.frontierConstraints);
  bool _isSaving = false;
  String? _errorText;

  @override
  void dispose() {
    _constraintController.dispose();
    super.dispose();
  }

  void _addConstraint([String? raw]) {
    final value = (raw ?? _constraintController.text).trim();
    if (value.isEmpty) return;
    final exists = _constraints.any(
      (String c) => c.toLowerCase() == value.toLowerCase(),
    );
    if (!exists) {
      setState(() => _constraints.add(value));
    }
    if (raw == null) {
      _constraintController.clear();
    }
  }

  Future<void> _save() async {
    if (_isSaving) return;
    final pending = _constraintController.text.trim();
    if (pending.isNotEmpty) {
      _addConstraint(pending);
      _constraintController.clear();
    }
    setState(() {
      _isSaving = true;
      _errorText = null;
    });
    try {
      await widget.onSave(
        horizon: _horizon,
        frontierConstraints: List<String>.unmodifiable(_constraints),
      );
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _errorText = '$e');
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 16, 20, 16 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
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
                    Icons.tune_rounded,
                    size: 18,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Question Horizon & Boundary Rules',
                        style: theme.textTheme.titleMedium,
                      ),
                      Text(
                        widget.area.name,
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
                  onPressed: () => Navigator.of(context).pop(false),
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              'Question Horizon',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 4),
            Text(
              'Calibrates granularity for future xhigh Frontier runs while preserving the ≥2-paper cross-synthesis floor and falsifiable first wedge ceiling.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: skimColors.subtleText,
              ),
            ),
            const SizedBox(height: 10),
            for (final option in QuestionHorizon.values) ...<Widget>[
              _HorizonOptionTile(
                option: option,
                selected: _horizon == option,
                onTap: () => setState(() => _horizon = option),
              ),
              const SizedBox(height: 8),
            ],
            const SizedBox(height: 12),
            Text(
              'Frontier Boundary Rules',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 4),
            Text(
              'Explicit negative constraints or focus rules injected into Stage 2 synthesis.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: skimColors.subtleText,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    key: const ValueKey<String>('frontier_constraint_input'),
                    controller: _constraintController,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _addConstraint(),
                    decoration: const InputDecoration(
                      hintText: 'e.g. Exclude purely clinical trial protocols',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: () => _addConstraint(),
                  icon: const Icon(Icons.add_rounded, size: 17),
                  label: const Text('Add'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (_constraints.isEmpty)
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: skimColors.elevatedBg.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: skimColors.border),
                ),
                child: Text(
                  'No explicit boundary rules configured yet.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: skimColors.subtleText,
                  ),
                ),
              )
            else
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: <Widget>[
                  for (final rule in _constraints)
                    InputChip(
                      label: Text(rule),
                      onDeleted: () =>
                          setState(() => _constraints.remove(rule)),
                    ),
                ],
              ),
            const SizedBox(height: 18),
            Divider(color: skimColors.border),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Icon(
                  Icons.block_rounded,
                  size: 16,
                  color: skimColors.exclude,
                ),
                const SizedBox(width: 6),
                Text(
                  'Dismissed Negative Boundaries (${widget.dismissedQuestions.length})',
                  style: theme.textTheme.titleSmall,
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (widget.dismissedQuestions.isEmpty)
              Text(
                'No dismissed frontier questions yet. Dismissing a question with a rationale records negative boundary memory here.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: skimColors.subtleText,
                ),
              )
            else
              for (final q in widget.dismissedQuestions) ...<Widget>[
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: skimColors.exclude.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: skimColors.exclude.withValues(alpha: 0.25),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          const QuestionStatusBadge(
                            status: QuestionStatus.dismissed,
                            compact: true,
                          ),
                          const Spacer(),
                          if (q.boundaryReason != null &&
                              q.boundaryReason!.trim().isNotEmpty)
                            TextButton.icon(
                              onPressed: () =>
                                  _addConstraint(q.boundaryReason!.trim()),
                              icon: const Icon(
                                Icons.add_circle_outline_rounded,
                                size: 14,
                              ),
                              label: const Text('Add as rule'),
                            ),
                          if (widget.onDiscussBoundary != null)
                            IconButton(
                              tooltip: 'Discuss in Chat',
                              visualDensity: VisualDensity.compact,
                              iconSize: 16,
                              onPressed: () {
                                Navigator.of(context).pop(false);
                                widget.onDiscussBoundary!(q);
                              },
                              icon: const Icon(Icons.forum_outlined),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        q.questionText,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (q.boundaryReason != null &&
                          q.boundaryReason!.trim().isNotEmpty) ...<Widget>[
                        const SizedBox(height: 4),
                        Text(
                          'Boundary reason: ${q.boundaryReason!.trim()}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: skimColors.exclude,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            if (_errorText != null) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                _errorText!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: skimColors.exclude,
                ),
              ),
            ],
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              children: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: const Text('Cancel'),
                ),
                FilledButton.icon(
                  key: const ValueKey<String>('frontier_horizon_save_button'),
                  onPressed: _isSaving ? null : _save,
                  icon: _isSaving
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.check_rounded, size: 17),
                  label: const Text('Save configuration'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _HorizonOptionTile extends StatelessWidget {
  const _HorizonOptionTile({
    required this.option,
    required this.selected,
    required this.onTap,
  });

  final QuestionHorizon option;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    return Material(
      color: selected
          ? scheme.primary.withValues(alpha: 0.10)
          : skimColors.elevatedBg.withValues(alpha: 0.45),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(11),
        side: BorderSide(
          color: selected ? scheme.primary : skimColors.border,
          width: selected ? 1.4 : 1.0,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: <Widget>[
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 18,
                color: selected ? scheme.primary : skimColors.subtleText,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      option.label,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: selected ? scheme.primary : scheme.onSurface,
                      ),
                    ),
                    Text(
                      option.subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: skimColors.subtleText,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

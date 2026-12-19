import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../widgets/status_badges.dart';

class QuestionsScreen extends ConsumerStatefulWidget {
  const QuestionsScreen({super.key, required this.area});

  final ScientificArea area;

  @override
  ConsumerState<QuestionsScreen> createState() => _QuestionsScreenState();
}

class _QuestionsScreenState extends ConsumerState<QuestionsScreen> {
  String _selectedStatusFilter = 'all';

  static const List<(String, String)> _filters = <(String, String)>[
    ('all', 'All'),
    ('open', 'Open'),
    ('active', 'Active'),
    ('partially_addressed', 'Partially addressed'),
    ('resolved', 'Resolved'),
  ];

  @override
  Widget build(BuildContext context) {
    final questionsAsync = ref.watch(questionsProvider(widget.area.id));
    final theme = Theme.of(context);

    return questionsAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (Object error, StackTrace stack) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(
                Icons.error_outline,
                size: 42,
                color: SkimTheme.excludeRed,
              ),
              const SizedBox(height: 12),
              Text('Could not load questions: $error'),
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: () =>
                    ref.invalidate(questionsProvider(widget.area.id)),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      ),
      data: (List<ScientificQuestion> allQuestions) {
        final filtered = _selectedStatusFilter == 'all'
            ? allQuestions
            : allQuestions
                .where(
                  (ScientificQuestion q) =>
                      q.status.value == _selectedStatusFilter,
                )
                .toList();

        return RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(questionsProvider(widget.area.id));
            await ref.read(questionsProvider(widget.area.id).future);
          },
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: <Widget>[
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 860),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: <Widget>[
                          for (final (String value, String label) in _filters)
                            FilterChip(
                              label: Text(label),
                              selected: _selectedStatusFilter == value,
                              onSelected: (bool _) {
                                setState(() => _selectedStatusFilter = value);
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      if (filtered.isEmpty)
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(28),
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Icon(
                                    Icons.psychology_alt_outlined,
                                    size: 46,
                                    color: theme.colorScheme.primary,
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    allQuestions.isEmpty
                                        ? 'No living questions yet'
                                        : 'No questions match this filter',
                                    style: theme.textTheme.titleMedium,
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    allQuestions.isEmpty
                                        ? 'Questions emerge automatically as included papers are deeply analyzed.'
                                        : 'Try selecting a different status filter.',
                                    style: theme.textTheme.bodySmall,
                                    textAlign: TextAlign.center,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        )
                      else
                        for (final question in filtered) ...<Widget>[
                          _QuestionCard(question: question),
                          const SizedBox(height: 12),
                        ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _QuestionCard extends StatelessWidget {
  const _QuestionCard({required this.question});

  final ScientificQuestion question;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final updatedLabel = DateFormat.yMMMd().format(question.updatedAt);

    return Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
        childrenPadding:
            const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        shape: const Border(),
        collapsedShape: const Border(),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                QuestionStatusBadge(status: question.status),
                if (question.momentumScore > 0)
                  StatusPill(
                    label:
                        'Momentum ${question.momentumScore.toStringAsFixed(1)}',
                    color: SkimTheme.seedTeal,
                    icon: Icons.bolt,
                    compact: true,
                  ),
                Text(
                  '${question.events.length} '
                  '${question.events.length == 1 ? 'event' : 'events'} · '
                  'Updated $updatedLabel',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              question.questionText,
              style: theme.textTheme.titleMedium,
            ),
          ],
        ),
        subtitle: question.rationale != null &&
                question.rationale!.trim().isNotEmpty
            ? Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  question.rationale!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              )
            : null,
        children: <Widget>[
          const Divider(),
          const SizedBox(height: 10),
          if (question.events.isEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'No evolution events recorded yet.',
                style: theme.textTheme.bodySmall,
              ),
            )
          else
            Column(
              children: <Widget>[
                for (int i = 0; i < question.events.length; i++)
                  _EventTimelineItem(
                    event: question.events[i],
                    isLast: i == question.events.length - 1,
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _EventTimelineItem extends StatelessWidget {
  const _EventTimelineItem({
    required this.event,
    required this.isLast,
  });

  final QuestionEvent event;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final timestamp = DateFormat.yMMMd().add_Hm().format(event.createdAt.toLocal());
    final color = _eventColor(event.eventType);

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            width: 24,
            child: Column(
              children: <Widget>[
                Container(
                  width: 10,
                  height: 10,
                  margin: const EdgeInsets.only(top: 4),
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
                if (!isLast)
                  Expanded(
                    child: Container(
                      width: 2,
                      color: theme.dividerColor,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: isLast ? 4 : 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      StatusPill(
                        label: event.eventType.label,
                        color: color,
                        compact: true,
                      ),
                      Text(timestamp, style: theme.textTheme.bodySmall),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(event.summary, style: theme.textTheme.bodyMedium),
                  if (event.newText != null &&
                      event.newText!.trim().isNotEmpty &&
                      event.newText != event.previousText) ...<Widget>[
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest
                            .withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        'Updated wording: ${event.newText}',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Color _eventColor(QuestionEventType type) {
    return switch (type) {
      QuestionEventType.created => SkimTheme.seedTeal,
      QuestionEventType.refined => const Color(0xFF0284C7),
      QuestionEventType.evidenceAdded => const Color(0xFF4F46E5),
      QuestionEventType.partiallyAddressed => SkimTheme.deferAmber,
      QuestionEventType.resolved => SkimTheme.includeGreen,
      QuestionEventType.branched => const Color(0xFF7C3AED),
      QuestionEventType.merged => const Color(0xFF475569),
      QuestionEventType.archived => const Color(0xFF64748B),
    };
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../widgets/status_badges.dart';
import 'paper_detail_screen.dart';

class IncludedPapersScreen extends ConsumerWidget {
  const IncludedPapersScreen({super.key, required this.area});

  final ScientificArea area;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final papersAsync = ref.watch(includedPapersProvider(area.id));
    final selectedWorkId = ref.watch(selectedPaperWorkIdProvider);
    final isSplitView = MediaQuery.sizeOf(context).width >= 900;
    final theme = Theme.of(context);

    return papersAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (Object error, StackTrace _) => Center(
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
              Text('Could not load included papers: $error'),
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: () =>
                    ref.invalidate(includedPapersProvider(area.id)),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      ),
      data: (List<IncludedPaperItem> items) {
        if (items.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.library_books_outlined,
                        size: 48,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(height: 14),
                      Text(
                        'No included papers yet',
                        style: theme.textTheme.titleLarge,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Swipe right or press I on papers in the Triage deck to queue them for deep analysis.',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }

        IncludedPaperItem? selectedItem;
        if (selectedWorkId != null) {
          for (final item in items) {
            if (item.workId == selectedWorkId) {
              selectedItem = item;
              break;
            }
          }
        }
        final activeItem = selectedItem ?? items.first;

        final queuedCount = items
            .where(
              (IncludedPaperItem item) =>
                  item.analysisStatus == AnalysisStatus.queued,
            )
            .length;

        final headerBar = _IncludedHeaderBar(
          area: area,
          totalCount: items.length,
          queuedCount: queuedCount,
        );

        final listPane = Column(
          children: <Widget>[
            headerBar,
            const Divider(height: 1),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () async {
                  ref.invalidate(includedPapersProvider(area.id));
                  await ref.read(includedPapersProvider(area.id).future);
                },
                child: ListView.separated(
                  padding: const EdgeInsets.all(14),
                  itemCount: items.length,
                  separatorBuilder: (BuildContext context, int index) =>
                      const SizedBox(height: 10),
                  itemBuilder: (BuildContext ctx, int index) {
                    final item = items[index];
                    final isSelected =
                        isSplitView && item.workId == activeItem.workId;
                    return _IncludedPaperCard(
                      item: item,
                      selected: isSelected,
                      onTap: () {
                        ref.read(selectedPaperWorkIdProvider.notifier).state =
                            item.workId;
                        if (!isSplitView) {
                          Navigator.of(ctx).push(
                            MaterialPageRoute<void>(
                              builder: (BuildContext _) =>
                                  PaperDetailScreen(item: item),
                            ),
                          );
                        }
                      },
                    );
                  },
                ),
              ),
            ),
          ],
        );

        if (!isSplitView) {
          return listPane;
        }

        return Row(
          children: <Widget>[
            SizedBox(
              width: 380,
              child: listPane,
            ),
            const VerticalDivider(width: 1),
            Expanded(
              child: PaperDetailPane(item: activeItem),
            ),
          ],
        );
      },
    );
  }
}

class _IncludedHeaderBar extends ConsumerStatefulWidget {
  const _IncludedHeaderBar({
    required this.area,
    required this.totalCount,
    required this.queuedCount,
  });

  final ScientificArea area;
  final int totalCount;
  final int queuedCount;

  @override
  ConsumerState<_IncludedHeaderBar> createState() => _IncludedHeaderBarState();
}

class _IncludedHeaderBarState extends ConsumerState<_IncludedHeaderBar> {
  bool _triggering = false;

  Future<void> _analyzeNow() async {
    if (_triggering) return;
    setState(() => _triggering = true);
    try {
      await ref.read(skimRepositoryProvider).triggerPipeline(
            mode: 'analyze',
            areaId: widget.area.id,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Deep analysis triggered for "${widget.area.name}" — '
            'results will appear in ~1–2 minutes.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not trigger analysis: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _triggering = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = widget.queuedCount > 0
        ? 'Analyze now (${widget.queuedCount} queued)'
        : 'Analyze now';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              '${widget.totalCount} included'
              '${widget.queuedCount > 0 ? ' · ${widget.queuedCount} queued' : ''}',
              style: theme.textTheme.labelLarge,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.tonalIcon(
            onPressed: _triggering ? null : _analyzeNow,
            icon: _triggering
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.auto_awesome_outlined, size: 18),
            label: Text(_triggering ? 'Triggering...' : label),
          ),
        ],
      ),
    );
  }
}

class _IncludedPaperCard extends StatelessWidget {
  const _IncludedPaperCard({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final IncludedPaperItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final work = item.work;
    final publishedAt = work?.publishedAt;
    final published =
        publishedAt != null ? DateFormat.yMMMd().format(publishedAt) : null;
    final summary = item.analysis?.mainFindingsSummary;

    return Card(
      color: selected ? scheme.primaryContainer.withValues(alpha: 0.35) : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: selected ? scheme.primary : theme.dividerColor,
          width: selected ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: <Widget>[
                  AnalysisStatusBadge(status: item.analysisStatus),
                  AnalysisDepthBadge(depth: item.analysisDepth),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                work?.title ?? 'Untitled paper',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              Text(
                <String>[
                  work?.formattedAuthors ?? 'Unknown authors',
                  if (published != null) published,
                ].join('  ·  '),
                style: theme.textTheme.bodySmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (summary != null && summary.isNotEmpty) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  summary,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

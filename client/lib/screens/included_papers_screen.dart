import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../utils/csv_export.dart';
import '../utils/fulltext_metadata_verifier.dart';
import '../utils/vpn_fulltext_fetcher.dart';
import '../widgets/analysis_options_dialog.dart';
import '../widgets/batch_pdf_upload_dialog.dart';
import '../widgets/status_badges.dart';
import '../widgets/vpn_fulltext_sync_dialog.dart';
import 'paper_detail_screen.dart';

enum _IncludedViewMode { cards, table }

enum IncludedPriorityFilter { all, seeds, priority2 }

enum StatusDepthFilter {
  all,
  missingFulltext,
  needsAnalysis,
  fulltextReady,
  fulltextWarnings,
}

enum IncludedSortMode {
  priorityRecent('Tier & recent'),
  missingFulltext('Missing full text'),
  novelty('Novelty'),
  publishedDate('Published date');

  const IncludedSortMode(this.label);
  final String label;
}

bool _paperNeedsAnalysis(IncludedPaperItem item) {
  final s = item.analysisStatus;
  return s == AnalysisStatus.queued ||
      s == AnalysisStatus.processing ||
      s == AnalysisStatus.failed;
}

bool _paperIsFulltextReadyUpgrade(IncludedPaperItem item) {
  return item.hasStoredFulltext &&
      item.analysisDepth == AnalysisDepth.abstractOnly;
}

bool _paperMatchesQuery(IncludedPaperItem item, String needle) {
  final work = item.work;
  if (work != null) {
    if (work.title.toLowerCase().contains(needle)) return true;
    if (work.formattedAuthors.toLowerCase().contains(needle)) return true;
    if ((work.venue?.toLowerCase() ?? '').contains(needle)) return true;
    if ((work.doi?.toLowerCase() ?? '').contains(needle)) return true;
    if ((work.arxivId?.toLowerCase() ?? '').contains(needle)) return true;
  }
  final analysis = item.analysis;
  if (analysis != null) {
    if ((analysis.mainFindingsSummary?.toLowerCase() ?? '').contains(needle)) {
      return true;
    }
    for (final tag in analysis.methodsTags) {
      if (tag.toLowerCase().contains(needle)) return true;
    }
    for (final ds in analysis.datasetsTags) {
      if (ds.toLowerCase().contains(needle)) return true;
    }
  }
  return false;
}

/// Pure filter and sort helper for Included Papers (shared by Cards, Table, and tests).
List<IncludedPaperItem> filterAndSortIncludedPapers({
  required List<IncludedPaperItem> items,
  IncludedPriorityFilter priorityFilter = IncludedPriorityFilter.all,
  StatusDepthFilter statusDepthFilter = StatusDepthFilter.all,
  IncludedSortMode sortMode = IncludedSortMode.priorityRecent,
  String searchQuery = '',
}) {
  final byPriority = switch (priorityFilter) {
    IncludedPriorityFilter.all => items,
    IncludedPriorityFilter.seeds =>
      items.where((IncludedPaperItem i) => i.isPriority1).toList(),
    IncludedPriorityFilter.priority2 =>
      items.where((IncludedPaperItem i) => !i.isPriority1).toList(),
  };
  final byStatus = switch (statusDepthFilter) {
    StatusDepthFilter.all => byPriority,
    StatusDepthFilter.missingFulltext =>
      byPriority.where((IncludedPaperItem i) => !i.hasStoredFulltext).toList(),
    StatusDepthFilter.needsAnalysis =>
      byPriority.where(_paperNeedsAnalysis).toList(),
    StatusDepthFilter.fulltextReady =>
      byPriority.where(_paperIsFulltextReadyUpgrade).toList(),
    StatusDepthFilter.fulltextWarnings =>
      byPriority.where((IncludedPaperItem i) => i.hasFulltextMismatch).toList(),
  };
  final needle = searchQuery.trim().toLowerCase();
  final filtered = needle.isEmpty
      ? List<IncludedPaperItem>.from(byStatus)
      : byStatus
          .where((IncludedPaperItem item) => _paperMatchesQuery(item, needle))
          .toList();

  int compareDatesDesc(IncludedPaperItem a, IncludedPaperItem b) {
    final da = a.work?.publishedAt;
    final db = b.work?.publishedAt;
    if (da != null && db != null) return db.compareTo(da);
    if (da != null) return -1;
    if (db != null) return 1;
    return 0;
  }

  int compareTitles(IncludedPaperItem a, IncludedPaperItem b) {
    return (a.work?.title ?? '')
        .toLowerCase()
        .compareTo((b.work?.title ?? '').toLowerCase());
  }

  filtered.sort((IncludedPaperItem a, IncludedPaperItem b) {
    switch (sortMode) {
      case IncludedSortMode.priorityRecent:
        if (a.isPriority1 != b.isPriority1) return a.isPriority1 ? -1 : 1;
        final d = compareDatesDesc(a, b);
        if (d != 0) return d;
        return compareTitles(a, b);
      case IncludedSortMode.missingFulltext:
        if (a.hasStoredFulltext != b.hasStoredFulltext) {
          return a.hasStoredFulltext ? 1 : -1;
        }
        if (a.hasStoredFulltext && b.hasStoredFulltext) {
          if (a.hasFulltextMismatch != b.hasFulltextMismatch) {
            return a.hasFulltextMismatch ? -1 : 1;
          }
        }
        if (a.isPriority1 != b.isPriority1) return a.isPriority1 ? -1 : 1;
        if (a.hasStoredFulltext && b.hasStoredFulltext) {
          final aUpgrade = _paperIsFulltextReadyUpgrade(a);
          final bUpgrade = _paperIsFulltextReadyUpgrade(b);
          if (aUpgrade != bUpgrade) return aUpgrade ? -1 : 1;
        }
        final d = compareDatesDesc(a, b);
        if (d != 0) return d;
        return compareTitles(a, b);
      case IncludedSortMode.novelty:
        final na = a.analysis?.noveltyScore;
        final nb = b.analysis?.noveltyScore;
        if (na != null && nb != null && na != nb) {
          return nb.compareTo(na);
        }
        if (na != null && nb == null) return -1;
        if (na == null && nb != null) return 1;
        if (a.isPriority1 != b.isPriority1) return a.isPriority1 ? -1 : 1;
        final d = compareDatesDesc(a, b);
        if (d != 0) return d;
        return compareTitles(a, b);
      case IncludedSortMode.publishedDate:
        final d = compareDatesDesc(a, b);
        if (d != 0) return d;
        if (a.isPriority1 != b.isPriority1) return a.isPriority1 ? -1 : 1;
        return compareTitles(a, b);
    }
  });

  return filtered;
}

enum _FulltextMenuAction { batchPdf, vpnFetch, refresh }

({String value, String label})? _copyableIdentifier(Work? work) {
  if (work == null) return null;
  final rawDoi = work.doi?.trim();
  if (rawDoi != null && rawDoi.isNotEmpty) {
    final clean = rawDoi.replaceFirst(RegExp(r'^https?://doi\.org/'), '');
    return (value: 'https://doi.org/$clean', label: 'DOI');
  }
  final rawArxiv = work.arxivId?.trim();
  if (rawArxiv != null && rawArxiv.isNotEmpty) {
    return (value: 'https://arxiv.org/abs/$rawArxiv', label: 'arXiv URL');
  }
  final url = work.primaryUrl;
  if (url != null) {
    return (value: url.toString(), label: 'paper URL');
  }
  return null;
}

Future<void> _openExternalUri(BuildContext context, Uri uri) async {
  final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Could not open $uri')),
    );
  }
}

Future<void> _copyToClipboard(
  BuildContext context, {
  required String value,
  required String label,
}) async {
  await Clipboard.setData(ClipboardData(text: value));
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 2),
        content: Text('Copied $label: $value'),
      ),
    );
}

class IncludedPapersScreen extends ConsumerStatefulWidget {
  const IncludedPapersScreen({super.key, required this.area});

  final ScientificArea area;

  @override
  ConsumerState<IncludedPapersScreen> createState() =>
      _IncludedPapersScreenState();
}

class _IncludedPapersScreenState extends ConsumerState<IncludedPapersScreen> {
  final TextEditingController _searchController = TextEditingController();
  _IncludedViewMode _viewMode = _IncludedViewMode.cards;
  IncludedPriorityFilter _priorityFilter = IncludedPriorityFilter.all;
  StatusDepthFilter _statusDepthFilter = StatusDepthFilter.all;
  IncludedSortMode _sortMode = IncludedSortMode.priorityRecent;
  String _searchQuery = '';
  final Set<String> _togglingCandidateIds = <String>{};
  static final Set<String> _auditedFulltextKeys = <String>{};
  static const int _kMaxConcurrentFulltextAudits = 2;
  bool _fulltextAuditRunning = false;

  String _fulltextAuditKey(Work work) {
    final path = work.fulltextStoragePath?.trim() ?? '';
    return '${work.id}::$path';
  }

  void _scheduleFulltextAudit(List<IncludedPaperItem> items) {
    if (_fulltextAuditRunning || !mounted) return;
    final pending = <IncludedPaperItem>[
      for (final item in items)
        if (item.hasStoredFulltext &&
            item.work != null &&
            item.work!.fulltextMatch == null &&
            !_auditedFulltextKeys.contains(_fulltextAuditKey(item.work!)))
          item,
    ];
    if (pending.isEmpty) return;
    // Mark queued keys up front so concurrent rebuilds don't duplicate work.
    for (final item in pending) {
      _auditedFulltextKeys.add(_fulltextAuditKey(item.work!));
    }
    _fulltextAuditRunning = true;
    final areaId = widget.area.id;
    _runFulltextAudit(areaId: areaId, items: pending);
  }

  Future<void> _runFulltextAudit({
    required String areaId,
    required List<IncludedPaperItem> items,
  }) async {
    var newlyAudited = 0;
    try {
      final repo = ref.read(skimRepositoryProvider);
      var nextIndex = 0;
      final workerCount = items.length < _kMaxConcurrentFulltextAudits
          ? items.length
          : _kMaxConcurrentFulltextAudits;

      Future<void> worker() async {
        while (mounted && widget.area.id == areaId) {
          final index = nextIndex;
          if (index >= items.length) return;
          nextIndex++;
          final item = items[index];
          final work = item.work;
          if (work == null) continue;
          try {
            final payload = await repo.downloadWorkFulltext(work);
            final match = verifyFulltextMatchesWork(
              bytes: payload.bytes,
              isPdf: payload.isPdf,
              work: work,
            );
            await repo.recordWorkFulltextMatch(
              areaId: areaId,
              workId: work.id,
              match: match,
            );
            newlyAudited++;
          } catch (_) {
            // Best-effort background audit: never interrupt browsing or tests.
          }
        }
      }

      await Future.wait<void>(
        List<Future<void>>.generate(workerCount, (_) => worker()),
      );
      if (newlyAudited > 0 && mounted && widget.area.id == areaId) {
        ref.invalidate(includedPapersProvider(areaId));
      }
    } catch (_) {
      // Guard against uninitialized repository/test environments.
    } finally {
      _fulltextAuditRunning = false;
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() => _searchQuery = '');
  }

  void _resetAllFilters() {
    _searchController.clear();
    setState(() {
      _searchQuery = '';
      _priorityFilter = IncludedPriorityFilter.all;
      _statusDepthFilter = StatusDepthFilter.all;
    });
  }

  Future<void> _togglePriority(IncludedPaperItem item) async {
    final candidateId = item.candidate.id;
    if (_togglingCandidateIds.contains(candidateId)) return;

    final nextPriority = item.isPriority1 ? 2 : 1;
    setState(() => _togglingCandidateIds.add(candidateId));
    try {
      await ref.read(skimRepositoryProvider).setCandidatePriority(
            candidateId: candidateId,
            priority: nextPriority,
          );
      ref.invalidate(includedPapersProvider(widget.area.id));
      ref.invalidate(seedPapersProvider(widget.area.id));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            nextPriority == 1
                ? 'Promoted to Core Anchor (Tier 1 · Defining).'
                : 'Moved to Peripheral / Partial (Tier 2 · Bridging).',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not update priority: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _togglingCandidateIds.remove(candidateId));
      }
    }
  }

  List<IncludedPaperItem> _applyFilterAndSort(List<IncludedPaperItem> items) {
    return filterAndSortIncludedPapers(
      items: items,
      priorityFilter: _priorityFilter,
      statusDepthFilter: _statusDepthFilter,
      sortMode: _sortMode,
      searchQuery: _searchQuery,
    );
  }

  @override
  Widget build(BuildContext context) {
    final area = widget.area;
    final papersAsync = ref.watch(includedPapersProvider(area.id));
    final institutionalSettings = ref.watch(institutionalSettingsProvider);
    final selectedWorkId = ref.watch(selectedPaperWorkIdProvider);
    final isSplitView = MediaQuery.sizeOf(context).width >= 900;
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);

    return papersAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (Object error, StackTrace _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.error_outline,
                size: 42,
                color: skimColors.exclude,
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
                          color: skimColors.subtleText,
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

        final seedWorkIds = items
            .where((IncludedPaperItem item) => item.isPriority1)
            .map((IncludedPaperItem item) => item.workId)
            .toList();
        final allWorkIds =
            items.map((IncludedPaperItem item) => item.workId).toList();
        final seedCount = seedWorkIds.length;
        final p2Count = items.length - seedCount;
        final queuedCount = items
            .where(
              (IncludedPaperItem item) =>
                  item.analysisStatus == AnalysisStatus.queued,
            )
            .length;
        final missingFulltextCount = items
            .where((IncludedPaperItem item) => !item.hasStoredFulltext)
            .length;
        final needsAnalysisCount = items.where(_paperNeedsAnalysis).length;
        final fulltextReadyCount =
            items.where(_paperIsFulltextReadyUpgrade).length;
        final fulltextWarningsCount = items
            .where((IncludedPaperItem item) => item.hasFulltextMismatch)
            .length;
        final hasUnauditedFulltext = items.any(
          (IncludedPaperItem item) =>
              item.hasStoredFulltext &&
              item.work != null &&
              item.work!.fulltextMatch == null &&
              !_auditedFulltextKeys.contains(_fulltextAuditKey(item.work!)),
        );
        if (hasUnauditedFulltext && !_fulltextAuditRunning) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _scheduleFulltextAudit(items);
          });
        }
        final filteredItems = _applyFilterAndSort(items);
        final hasActiveFilter = _searchQuery.trim().isNotEmpty ||
            _priorityFilter != IncludedPriorityFilter.all ||
            _statusDepthFilter != StatusDepthFilter.all;

        final toolbar = _IncludedHeaderBar(
          area: area,
          items: items,
          totalCount: items.length,
          filteredCount: filteredItems.length,
          seedCount: seedCount,
          priority2Count: p2Count,
          queuedCount: queuedCount,
          missingFulltextCount: missingFulltextCount,
          needsAnalysisCount: needsAnalysisCount,
          fulltextReadyCount: fulltextReadyCount,
          fulltextWarningsCount: fulltextWarningsCount,
          seedWorkIds: seedWorkIds,
          allWorkIds: allWorkIds,
          viewMode: _viewMode,
          priorityFilter: _priorityFilter,
          statusDepthFilter: _statusDepthFilter,
          sortMode: _sortMode,
          searchController: _searchController,
          searchQuery: _searchQuery,
          onSearchChanged: (String value) {
            setState(() => _searchQuery = value);
          },
          onClearSearch: _clearSearch,
          onViewModeChanged: (_IncludedViewMode mode) {
            setState(() => _viewMode = mode);
          },
          onPriorityFilterChanged: (IncludedPriorityFilter filter) {
            setState(() => _priorityFilter = filter);
          },
          onStatusDepthFilterChanged: (StatusDepthFilter filter) {
            setState(() => _statusDepthFilter = filter);
          },
          onSortModeChanged: (IncludedSortMode mode) {
            setState(() => _sortMode = mode);
          },
        );

        if (_viewMode == _IncludedViewMode.table) {
          return Column(
            children: <Widget>[
              toolbar,
              const Divider(height: 1),
              Expanded(
                child: _ExtractionTableView(
                  area: area,
                  papers: filteredItems,
                  hasActiveFilter: hasActiveFilter,
                  onResetFilters: _resetAllFilters,
                  togglingCandidateIds: _togglingCandidateIds,
                  onTogglePriority: _togglePriority,
                  onOpenPaper: (IncludedPaperItem item) {
                    ref.read(selectedPaperWorkIdProvider.notifier).state =
                        item.workId;
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (BuildContext _) =>
                            PaperDetailScreen(item: item),
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        }

        IncludedPaperItem? selectedItem;
        if (selectedWorkId != null) {
          for (final item in filteredItems) {
            if (item.workId == selectedWorkId) {
              selectedItem = item;
              break;
            }
          }
        }
        final activeItem = filteredItems.isNotEmpty
            ? (selectedItem ?? filteredItems.first)
            : null;

        final listContent = filteredItems.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        _searchQuery.trim().isNotEmpty
                            ? 'No papers match "${_searchQuery.trim()}".'
                            : _statusDepthFilter ==
                                    StatusDepthFilter.missingFulltext
                                ? 'All papers in this view already have stored full text.'
                                : _statusDepthFilter ==
                                        StatusDepthFilter.needsAnalysis
                                    ? 'No papers currently need analysis.'
                                    : _statusDepthFilter ==
                                            StatusDepthFilter.fulltextReady
                                        ? 'No papers have stored full text awaiting an upgrade.'
                                        : _statusDepthFilter ==
                                                StatusDepthFilter
                                                    .fulltextWarnings
                                            ? 'No full-text mismatch warnings in this view.'
                                            : _priorityFilter ==
                                                    IncludedPriorityFilter.seeds
                                                ? 'No Core Anchor (Tier 1 · Defining) papers yet. Star a paper to promote it.'
                                                : 'No Peripheral / Partial (Tier 2 · Bridging) papers in this area.',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: skimColors.subtleText,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      if (hasActiveFilter) ...<Widget>[
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: _resetAllFilters,
                          icon: const Icon(Icons.filter_alt_off_outlined,
                              size: 16),
                          label: const Text('Clear filters'),
                        ),
                      ],
                    ],
                  ),
                ),
              )
            : RefreshIndicator(
                onRefresh: () async {
                  ref.invalidate(includedPapersProvider(area.id));
                  await ref.read(includedPapersProvider(area.id).future);
                },
                child: ListView.separated(
                  padding: const EdgeInsets.all(14),
                  itemCount: filteredItems.length,
                  separatorBuilder: (BuildContext context, int index) =>
                      const SizedBox(height: 10),
                  itemBuilder: (BuildContext ctx, int index) {
                    final item = filteredItems[index];
                    final isSelected = isSplitView &&
                        activeItem != null &&
                        item.workId == activeItem.workId;
                    return _IncludedPaperCard(
                      item: item,
                      selected: isSelected,
                      institutionalSettings: institutionalSettings,
                      isTogglingPriority:
                          _togglingCandidateIds.contains(item.candidate.id),
                      onTogglePriority: () => _togglePriority(item),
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
              );

        if (!isSplitView) {
          return Column(
            children: <Widget>[
              toolbar,
              const Divider(height: 1),
              Expanded(child: listContent),
            ],
          );
        }

        return Column(
          children: <Widget>[
            toolbar,
            const Divider(height: 1),
            Expanded(
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 400,
                    child: listContent,
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: activeItem != null
                        ? PaperDetailPane(item: activeItem)
                        : Center(
                            child: Text(
                              'Select a paper to view details.',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: skimColors.subtleText,
                              ),
                            ),
                          ),
                  ),
                ],
              ),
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
    required this.items,
    required this.totalCount,
    required this.filteredCount,
    required this.seedCount,
    required this.priority2Count,
    required this.queuedCount,
    required this.missingFulltextCount,
    required this.needsAnalysisCount,
    required this.fulltextReadyCount,
    required this.fulltextWarningsCount,
    required this.seedWorkIds,
    required this.allWorkIds,
    required this.viewMode,
    required this.priorityFilter,
    required this.statusDepthFilter,
    required this.sortMode,
    required this.searchController,
    required this.searchQuery,
    required this.onSearchChanged,
    required this.onClearSearch,
    required this.onViewModeChanged,
    required this.onPriorityFilterChanged,
    required this.onStatusDepthFilterChanged,
    required this.onSortModeChanged,
  });

  final ScientificArea area;
  final List<IncludedPaperItem> items;
  final int totalCount;
  final int filteredCount;
  final int seedCount;
  final int priority2Count;
  final int queuedCount;
  final int missingFulltextCount;
  final int needsAnalysisCount;
  final int fulltextReadyCount;
  final int fulltextWarningsCount;
  final List<String> seedWorkIds;
  final List<String> allWorkIds;
  final _IncludedViewMode viewMode;
  final IncludedPriorityFilter priorityFilter;
  final StatusDepthFilter statusDepthFilter;
  final IncludedSortMode sortMode;
  final TextEditingController searchController;
  final String searchQuery;
  final ValueChanged<String> onSearchChanged;
  final VoidCallback onClearSearch;
  final ValueChanged<_IncludedViewMode> onViewModeChanged;
  final ValueChanged<IncludedPriorityFilter> onPriorityFilterChanged;
  final ValueChanged<StatusDepthFilter> onStatusDepthFilterChanged;
  final ValueChanged<IncludedSortMode> onSortModeChanged;

  @override
  ConsumerState<_IncludedHeaderBar> createState() => _IncludedHeaderBarState();
}

class _IncludedHeaderBarState extends ConsumerState<_IncludedHeaderBar> {
  bool _triggering = false;

  Future<void> _analyzeNow() async {
    if (_triggering) return;
    final options = await AnalysisOptionsDialog.show(
      context,
      areaName: widget.area.name,
      queuedCount: widget.queuedCount,
      seedCount: widget.seedCount,
      totalCount: widget.totalCount,
    );
    if (options == null || !mounted) return;

    setState(() => _triggering = true);
    try {
      final repo = ref.read(skimRepositoryProvider);
      if (options.scope == AnalysisScopeOption.seedsOnly) {
        await repo.queuePapersForReanalysis(
          areaId: widget.area.id,
          workIds: widget.seedWorkIds,
        );
      } else if (options.scope == AnalysisScopeOption.allIncluded) {
        await repo.queuePapersForReanalysis(
          areaId: widget.area.id,
          workIds: widget.allWorkIds,
        );
      }
      final dispatch = await repo.triggerPipeline(
        mode: 'analyze',
        areaId: widget.area.id,
        modelOverride: options.modelOverride,
      );
      final scopeLabel = switch (options.scope) {
        AnalysisScopeOption.seedsOnly => 'Core Anchors (Tier 1)',
        AnalysisScopeOption.allIncluded => 'all included papers',
        AnalysisScopeOption.singlePaper => 'selected paper',
        AnalysisScopeOption.pendingOnly => 'queued & missing Q&A',
      };
      ref.read(pipelineActivityProvider.notifier).recordLaunch(
            areaId: widget.area.id,
            areaName: widget.area.name,
            mode: 'analyze',
            label: scopeLabel,
            dispatchResponse: dispatch,
          );
      ref.invalidate(includedPapersProvider(widget.area.id));
      if (!mounted) return;
      final modelLabel = options.modelOverride;
      final details = modelLabel != null && modelLabel.isNotEmpty
          ? '$scopeLabel · $modelLabel'
          : scopeLabel;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Deep analysis triggered for "${widget.area.name}" ($details) — '
            'results will update automatically when ready.',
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

  void _refreshAreaData() {
    ref.invalidate(includedPapersProvider(widget.area.id));
    ref.invalidate(extractionQuestionsProvider(widget.area.id));
    ref.invalidate(paperQuestionAnswersProvider(widget.area.id));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final areaJob = ref.watch(areaPipelineJobProvider(widget.area.id));
    final isAnalyzingJob =
        areaJob != null && areaJob.isRunning && areaJob.isAnalyzeLike;
    final isFiltered = widget.filteredCount != widget.totalCount;
    final countText = isFiltered
        ? '${widget.filteredCount} of ${widget.totalCount}'
        : '${widget.totalCount}';
    final analyzeLabel = _triggering
        ? 'Triggering...'
        : isAnalyzingJob
            ? 'Analyzing...'
            : (widget.queuedCount > 0
                ? 'Analyze now (${widget.queuedCount})'
                : 'Analyze now');

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // Row 1: Count, search, view toggle, Full text menu, Analyze CTA
          Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: <Widget>[
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: skimColors.elevatedBg,
                      borderRadius: const BorderRadius.all(Radius.circular(999)),
                      border: Border.all(color: skimColors.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          countText,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: theme.colorScheme.onSurface,
                            fontFamily: SkimTheme.monoFontFamily,
                            fontFeatures: const <FontFeature>[
                              FontFeature.tabularFigures(),
                            ],
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'papers',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: skimColors.subtleText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 200,
                      maxWidth: 300,
                    ),
                    child: SizedBox(
                      height: 36,
                      child: TextField(
                        controller: widget.searchController,
                        onChanged: widget.onSearchChanged,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurface,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: 'Filter title, author, DOI, tag…',
                          prefixIcon: const Icon(
                            Icons.search_rounded,
                            size: 17,
                          ),
                          prefixIconConstraints: const BoxConstraints(
                            minWidth: 34,
                            minHeight: 34,
                          ),
                          suffixIcon: widget.searchQuery.isNotEmpty
                              ? IconButton(
                                  tooltip: 'Clear search',
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  onPressed: widget.onClearSearch,
                                  icon: const Icon(
                                    Icons.close_rounded,
                                    size: 16,
                                  ),
                                )
                              : null,
                          suffixIconConstraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  SegmentedButton<_IncludedViewMode>(
                    showSelectedIcon: false,
                    style: const ButtonStyle(
                      visualDensity: VisualDensity.compact,
                    ),
                    segments: const <ButtonSegment<_IncludedViewMode>>[
                      ButtonSegment<_IncludedViewMode>(
                        value: _IncludedViewMode.cards,
                        icon: Icon(Icons.view_agenda_outlined, size: 16),
                        label: Text('Cards'),
                      ),
                      ButtonSegment<_IncludedViewMode>(
                        value: _IncludedViewMode.table,
                        icon: Icon(Icons.table_chart_outlined, size: 16),
                        label: Text('Table'),
                      ),
                    ],
                    selected: <_IncludedViewMode>{widget.viewMode},
                    onSelectionChanged: (Set<_IncludedViewMode> selection) {
                      if (selection.isNotEmpty) {
                        widget.onViewModeChanged(selection.first);
                      }
                    },
                  ),
                  PopupMenuButton<_FulltextMenuAction>(
                    tooltip: 'Full text & refresh tools',
                    onSelected: (_FulltextMenuAction action) {
                      switch (action) {
                        case _FulltextMenuAction.batchPdf:
                          BatchPdfUploadDialog.show(
                            context,
                            area: widget.area,
                            papers: widget.items,
                          );
                        case _FulltextMenuAction.vpnFetch:
                          VpnFulltextSyncDialog.show(
                            context,
                            area: widget.area,
                            papers: widget.items,
                          );
                        case _FulltextMenuAction.refresh:
                          _refreshAreaData();
                      }
                    },
                    itemBuilder: (BuildContext context) =>
                        <PopupMenuEntry<_FulltextMenuAction>>[
                      const PopupMenuItem<_FulltextMenuAction>(
                        value: _FulltextMenuAction.batchPdf,
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.upload_file_outlined, size: 18),
                          title: Text('Batch PDFs'),
                          subtitle: Text('Match & upload downloaded PDFs'),
                        ),
                      ),
                      PopupMenuItem<_FulltextMenuAction>(
                        value: _FulltextMenuAction.vpnFetch,
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            isNativeVpnFetchSupported
                                ? Icons.vpn_lock_outlined
                                : Icons.account_balance_outlined,
                            size: 18,
                          ),
                          title: Text(
                            isNativeVpnFetchSupported
                                ? 'Fetch (VPN)'
                                : 'Library access',
                          ),
                          subtitle: Text(
                            isNativeVpnFetchSupported
                                ? 'Sync full text via TDM / VPN'
                                : 'Institutional proxy & PDF workflow',
                          ),
                        ),
                      ),
                      const PopupMenuDivider(),
                      const PopupMenuItem<_FulltextMenuAction>(
                        value: _FulltextMenuAction.refresh,
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.refresh_rounded, size: 18),
                          title: Text('Refresh'),
                        ),
                      ),
                    ],
                    child: IgnorePointer(
                      child: OutlinedButton.icon(
                        onPressed: () {},
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        icon: const Icon(
                          Icons.library_add_outlined,
                          size: 17,
                        ),
                        label: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            const Text('Full text'),
                            const SizedBox(width: 2),
                            const Icon(
                              Icons.arrow_drop_down_rounded,
                              size: 18,
                            ),
                            if (widget.fulltextReadyCount > 0) ...<Widget>[
                              const SizedBox(width: 4),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: skimColors.info.withValues(
                                    alpha: 0.16,
                                  ),
                                  borderRadius: const BorderRadius.all(
                                    Radius.circular(999),
                                  ),
                                ),
                                child: Text(
                                  '${widget.fulltextReadyCount}',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: skimColors.info,
                                    fontFamily: SkimTheme.monoFontFamily,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  Tooltip(
                    message: isAnalyzingJob
                        ? 'Deep analysis pipeline is running — results update automatically'
                        : 'Trigger deep analysis for this area',
                    child: FilledButton.tonalIcon(
                      onPressed:
                          (_triggering || isAnalyzingJob) ? null : _analyzeNow,
                      icon: (_triggering || isAnalyzingJob)
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.auto_awesome_outlined, size: 18),
                      label: Text(analyzeLabel),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 8),
          // Row 2: Priority / Status filters + Sort selector
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: <Widget>[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  ChoiceChip(
                    label: Text('All (${widget.totalCount})'),
                    tooltip: 'Show all included papers across Tier 1 and Tier 2',
                    selected:
                        widget.priorityFilter == IncludedPriorityFilter.all,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => widget.onPriorityFilterChanged(
                      IncludedPriorityFilter.all,
                    ),
                  ),
                  ChoiceChip(
                    avatar: Icon(
                      Icons.star_rounded,
                      size: 15,
                      color: skimColors.defer,
                    ),
                    label: Text('Core Anchors · T1 (${widget.seedCount})'),
                    tooltip: CorpusTier.coreAnchor.tooltipMessage,
                    selected:
                        widget.priorityFilter == IncludedPriorityFilter.seeds,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => widget.onPriorityFilterChanged(
                      IncludedPriorityFilter.seeds,
                    ),
                  ),
                  ChoiceChip(
                    avatar: Icon(
                      Icons.alt_route_rounded,
                      size: 15,
                      color: skimColors.info,
                    ),
                    label: Text(
                      'Peripheral / Partial · T2 (${widget.priority2Count})',
                    ),
                    tooltip: CorpusTier.peripheralBridging.tooltipMessage,
                    selected: widget.priorityFilter ==
                        IncludedPriorityFilter.priority2,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => widget.onPriorityFilterChanged(
                      IncludedPriorityFilter.priority2,
                    ),
                  ),
                  Container(
                    width: 1,
                    height: 20,
                    margin: const EdgeInsets.symmetric(horizontal: 2),
                    color: skimColors.border,
                  ),
                  FilterChip(
                    avatar: Icon(
                      Icons.description_outlined,
                      size: 15,
                      color: widget.missingFulltextCount > 0
                          ? skimColors.defer
                          : skimColors.subtleText,
                    ),
                    label: Text(
                      'Missing full text (${widget.missingFulltextCount})',
                    ),
                    selected: widget.statusDepthFilter ==
                        StatusDepthFilter.missingFulltext,
                    visualDensity: VisualDensity.compact,
                    onSelected: (bool selected) =>
                        widget.onStatusDepthFilterChanged(
                      selected
                          ? StatusDepthFilter.missingFulltext
                          : StatusDepthFilter.all,
                    ),
                  ),
                  FilterChip(
                    avatar: Icon(
                      Icons.pending_actions_outlined,
                      size: 15,
                      color: widget.needsAnalysisCount > 0
                          ? skimColors.info
                          : skimColors.subtleText,
                    ),
                    label: Text('Needs analysis (${widget.needsAnalysisCount})'),
                    selected: widget.statusDepthFilter ==
                        StatusDepthFilter.needsAnalysis,
                    visualDensity: VisualDensity.compact,
                    onSelected: (bool selected) =>
                        widget.onStatusDepthFilterChanged(
                      selected
                          ? StatusDepthFilter.needsAnalysis
                          : StatusDepthFilter.all,
                    ),
                  ),
                  if (widget.fulltextReadyCount > 0 ||
                      widget.statusDepthFilter ==
                          StatusDepthFilter.fulltextReady)
                    FilterChip(
                      avatar: Icon(
                        Icons.upgrade_rounded,
                        size: 15,
                        color: skimColors.info,
                      ),
                      label:
                          Text('Full text ready (${widget.fulltextReadyCount})'),
                      selected: widget.statusDepthFilter ==
                          StatusDepthFilter.fulltextReady,
                      visualDensity: VisualDensity.compact,
                      onSelected: (bool selected) =>
                          widget.onStatusDepthFilterChanged(
                        selected
                            ? StatusDepthFilter.fulltextReady
                            : StatusDepthFilter.all,
                      ),
                    ),
                  if (widget.fulltextWarningsCount > 0 ||
                      widget.statusDepthFilter ==
                          StatusDepthFilter.fulltextWarnings)
                    FilterChip(
                      avatar: Icon(
                        Icons.warning_amber_rounded,
                        size: 15,
                        color: skimColors.defer,
                      ),
                      label: Text(
                        'Full-text warnings (${widget.fulltextWarningsCount})',
                      ),
                      selected: widget.statusDepthFilter ==
                          StatusDepthFilter.fulltextWarnings,
                      visualDensity: VisualDensity.compact,
                      onSelected: (bool selected) =>
                          widget.onStatusDepthFilterChanged(
                        selected
                            ? StatusDepthFilter.fulltextWarnings
                            : StatusDepthFilter.all,
                      ),
                    ),
                ],
              ),
              PopupMenuButton<IncludedSortMode>(
                tooltip: 'Sort papers',
                initialValue: widget.sortMode,
                onSelected: widget.onSortModeChanged,
                itemBuilder: (BuildContext context) =>
                    <PopupMenuEntry<IncludedSortMode>>[
                  for (final mode in IncludedSortMode.values)
                    PopupMenuItem<IncludedSortMode>(
                      value: mode,
                      child: Row(
                        children: <Widget>[
                          Icon(
                            mode == widget.sortMode
                                ? Icons.check_rounded
                                : Icons.sort_rounded,
                            size: 16,
                            color: mode == widget.sortMode
                                ? theme.colorScheme.primary
                                : skimColors.subtleText,
                          ),
                          const SizedBox(width: 8),
                          Text(mode.label),
                        ],
                      ),
                    ),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: skimColors.elevatedBg,
                    borderRadius: const BorderRadius.all(Radius.circular(8)),
                    border: Border.all(color: skimColors.border),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.sort_rounded,
                        size: 15,
                        color: skimColors.subtleText,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        widget.sortMode.label,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        Icons.arrow_drop_down_rounded,
                        size: 16,
                        color: skimColors.subtleText,
                      ),
                    ],
                  ),
                ),
              ),
            ],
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
    required this.institutionalSettings,
    required this.isTogglingPriority,
    required this.onTogglePriority,
    required this.onTap,
  });

  final IncludedPaperItem item;
  final bool selected;
  final InstitutionalAccessSettings institutionalSettings;
  final bool isTogglingPriority;
  final VoidCallback onTogglePriority;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final work = item.work;
    final analysis = item.analysis;
    final publishedAt = work?.publishedAt;
    final yearText = publishedAt?.year.toString();
    final venue = work?.venue?.trim();
    final summary = analysis?.mainFindingsSummary;
    final noveltyScore = analysis?.noveltyScore;
    final failedError = item.analysisStatus == AnalysisStatus.failed
        ? (analysis?.errorMessage?.trim().isNotEmpty == true
            ? analysis!.errorMessage!.trim()
            : 'Analysis failed — open paper to retry.')
        : null;
    final isSeed = item.isPriority1;
    final isUpgradeable = item.hasStoredFulltext &&
        item.analysisDepth == AnalysisDepth.abstractOnly;
    final copyInfo = _copyableIdentifier(work);
    final proxyUri = institutionalSettings.proxyUriForWork(work);

    final cardColor = selected
        ? Color.alphaBlend(
            scheme.primary.withValues(alpha: isDark ? 0.18 : 0.11),
            skimColors.cardBg,
          )
        : skimColors.cardBg;

    final accentBarColor = selected
        ? scheme.primary
        : failedError != null
            ? skimColors.exclude
            : isUpgradeable
                ? skimColors.info
                : isSeed
                    ? skimColors.defer.withValues(alpha: isDark ? 0.7 : 0.65)
                    : Colors.transparent;

    final metaParts = <String>[
      work?.formattedAuthors ?? 'Unknown authors',
      if (venue != null && venue.isNotEmpty) venue,
      if (yearText != null) yearText,
    ];

    return Card(
      color: cardColor,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(14)),
        side: BorderSide(
          color: selected ? scheme.primary : skimColors.border,
          width: selected ? 1.5 : 1.0,
        ),
      ),
      child: InkWell(
        borderRadius: const BorderRadius.all(Radius.circular(14)),
        onTap: onTap,
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Container(
                width: selected ? 4.5 : 3.0,
                color: accentBarColor,
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 13, 14, 13),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: <Widget>[
                          Expanded(
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: <Widget>[
                                CorpusTierBadge(
                                  tier: item.corpusTier,
                                  compact: true,
                                ),
                                AnalysisStatusBadge(
                                  status: item.analysisStatus,
                                ),
                                AnalysisDepthBadge(
                                  depth: item.analysisDepth,
                                  hasStoredFulltext: item.hasStoredFulltext,
                                ),
                                if (item.hasFulltextMismatch)
                                  FulltextMismatchBadge(
                                    work: work,
                                    compact: true,
                                  ),
                                if (noveltyScore != null)
                                  ScoreBadge(
                                    label: 'Novelty',
                                    score: noveltyScore,
                                  ),
                              ],
                            ),
                          ),
                          if (proxyUri != null)
                            IconButton(
                              tooltip: institutionalSettings.openButtonLabel,
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints(
                                minWidth: 30,
                                minHeight: 30,
                              ),
                              padding: EdgeInsets.zero,
                              onPressed: () =>
                                  _openExternalUri(context, proxyUri),
                              icon: Icon(
                                Icons.account_balance_outlined,
                                size: 17,
                                color: skimColors.subtleText,
                              ),
                            ),
                          if (copyInfo != null)
                            IconButton(
                              tooltip: 'Copy ${copyInfo.label}',
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints(
                                minWidth: 30,
                                minHeight: 30,
                              ),
                              padding: EdgeInsets.zero,
                              onPressed: () => _copyToClipboard(
                                context,
                                value: copyInfo.value,
                                label: copyInfo.label,
                              ),
                              icon: Icon(
                                Icons.link_rounded,
                                size: 18,
                                color: skimColors.subtleText,
                              ),
                            ),
                          IconButton(
                            tooltip: isSeed
                                ? 'Core Anchor (Tier 1 · Defining) — click to move to Peripheral / Partial (Tier 2 · Bridging)'
                                : 'Promote to Core Anchor (Tier 1 · Defining)',
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints(
                              minWidth: 30,
                              minHeight: 30,
                            ),
                            padding: EdgeInsets.zero,
                            onPressed:
                                isTogglingPriority ? null : onTogglePriority,
                            icon: isTogglingPriority
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : Icon(
                                    isSeed
                                        ? Icons.star_rounded
                                        : Icons.star_border_rounded,
                                    size: 20,
                                    color: isSeed
                                        ? skimColors.defer
                                        : skimColors.subtleText,
                                  ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        work?.title ?? 'Untitled paper',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: selected
                              ? (isDark ? scheme.onSurface : scheme.primary)
                              : theme.colorScheme.onSurface,
                        ),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        metaParts.join('  ·  '),
                        style: theme.textTheme.bodySmall,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (failedError != null) ...<Widget>[
                        const SizedBox(height: 8),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: skimColors.exclude.withValues(
                              alpha: isDark ? 0.16 : 0.09,
                            ),
                            borderRadius: const BorderRadius.all(
                              Radius.circular(8),
                            ),
                            border: Border.all(
                              color: skimColors.exclude.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Icon(
                                Icons.error_outline,
                                size: 14,
                                color: skimColors.exclude,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  failedError,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: skimColors.exclude,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ] else if (summary != null &&
                          summary.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 8),
                        Text(
                          summary,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: skimColors.subtleText,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ExtractionTableView extends ConsumerStatefulWidget {
  const _ExtractionTableView({
    required this.area,
    required this.papers,
    required this.hasActiveFilter,
    required this.onResetFilters,
    required this.togglingCandidateIds,
    required this.onTogglePriority,
    required this.onOpenPaper,
  });

  final ScientificArea area;
  final List<IncludedPaperItem> papers;
  final bool hasActiveFilter;
  final VoidCallback onResetFilters;
  final Set<String> togglingCandidateIds;
  final ValueChanged<IncludedPaperItem> onTogglePriority;
  final ValueChanged<IncludedPaperItem> onOpenPaper;

  @override
  ConsumerState<_ExtractionTableView> createState() =>
      _ExtractionTableViewState();
}

class _ExtractionTableViewState extends ConsumerState<_ExtractionTableView> {
  final ScrollController _horizontalController = ScrollController();
  final ScrollController _verticalController = ScrollController();
  bool _exporting = false;

  @override
  void dispose() {
    _horizontalController.dispose();
    _verticalController.dispose();
    super.dispose();
  }

  String _safeFileName() {
    final slug = widget.area.name
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final prefix = slug.isEmpty ? 'skim_area' : slug;
    final date = DateFormat('yyyy-MM-dd').format(DateTime.now());
    return '${prefix}_extraction_$date.csv';
  }

  Future<void> _exportCsv(
    List<AreaExtractionQuestion> questions,
    List<PaperQuestionAnswer> answers,
  ) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final csv = buildExtractionMatrixCsv(
        papers: widget.papers,
        questions: questions,
        answers: answers,
      );
      final savedPath = await exportExtractionCsv(
        fileName: _safeFileName(),
        csvContent: csv,
      );
      if (!mounted || savedPath == null) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Exported extraction table to $savedPath')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('CSV export failed: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _exporting = false);
      }
    }
  }

  Future<void> _copyCsv(
    List<AreaExtractionQuestion> questions,
    List<PaperQuestionAnswer> answers,
  ) async {
    final csv = buildExtractionMatrixCsv(
      papers: widget.papers,
      questions: questions,
      answers: answers,
    );
    await Clipboard.setData(ClipboardData(text: csv));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('CSV copied to clipboard.')),
    );
  }

  void _showAnswerDialog({
    required IncludedPaperItem paper,
    required AreaExtractionQuestion question,
    required PaperQuestionAnswer answer,
  }) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final evidenceQuote = answer.evidenceQuote;
    final confidenceColor = _confidenceColor(answer.confidence, skimColors);
    final confidenceLabel = _confidenceLabel(answer.confidence);

    showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: Text(question.label),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    paper.work?.title ?? 'Untitled paper',
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    question.questionText,
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  StatusPill(
                    label: 'Confidence: $confidenceLabel',
                    color: confidenceColor,
                    compact: true,
                  ),
                  const SizedBox(height: 12),
                  SelectableText(
                    answer.answerText,
                    style: theme.textTheme.bodyMedium,
                  ),
                  if (evidenceQuote != null &&
                      evidenceQuote.trim().isNotEmpty) ...<Widget>[
                    const SizedBox(height: 14),
                    Text(
                      'Evidence quote',
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: const BorderRadius.all(Radius.circular(8)),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: skimColors.elevatedBg,
                          border: Border(
                            left: BorderSide(
                              color: theme.colorScheme.primary,
                              width: 3,
                            ),
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          child: SizedBox(
                            width: double.infinity,
                            child: SelectableText(
                              '"$evidenceQuote"',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurface,
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                widget.onOpenPaper(paper);
              },
              child: const Text('Open paper'),
            ),
            FilledButton.tonal(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final areaId = widget.area.id;
    final questionsAsync = ref.watch(extractionQuestionsProvider(areaId));
    final answersAsync = ref.watch(paperQuestionAnswersProvider(areaId));
    final institutionalSettings = ref.watch(institutionalSettingsProvider);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final skimColors = SkimColors.of(context);

    if (questionsAsync.isLoading || answersAsync.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (questionsAsync.hasError) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'Could not load extraction questions: ${questionsAsync.error}',
          ),
        ),
      );
    }
    if (answersAsync.hasError) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'Could not load extracted answers: ${answersAsync.error}',
          ),
        ),
      );
    }

    final allQuestions =
        questionsAsync.valueOrNull ?? const <AreaExtractionQuestion>[];
    final activeQuestions = allQuestions
        .where((AreaExtractionQuestion q) => q.isActive)
        .toList()
      ..sort((AreaExtractionQuestion a, AreaExtractionQuestion b) {
        final orderCmp = a.displayOrder.compareTo(b.displayOrder);
        if (orderCmp != 0) return orderCmp;
        return a.label.compareTo(b.label);
      });
    final answers = answersAsync.valueOrNull ?? const <PaperQuestionAnswer>[];

    final answerLookup = <String, PaperQuestionAnswer>{};
    for (final answer in answers) {
      answerLookup['${answer.workId}::${answer.questionId}'] = answer;
    }

    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '${widget.papers.length} papers · '
                  '${activeQuestions.length} columns · '
                  '${answers.length} extracted cells',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              OutlinedButton.icon(
                onPressed: widget.papers.isEmpty
                    ? null
                    : () => _copyCsv(allQuestions, answers),
                icon: const Icon(Icons.copy_outlined, size: 16),
                label: const Text('Copy CSV'),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: (widget.papers.isEmpty || _exporting)
                    ? null
                    : () => _exportCsv(allQuestions, answers),
                icon: _exporting
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.download_outlined, size: 16),
                label: Text(_exporting ? 'Exporting...' : 'Export CSV'),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'Refresh extraction table',
                onPressed: () {
                  ref.invalidate(includedPapersProvider(areaId));
                  ref.invalidate(extractionQuestionsProvider(areaId));
                  ref.invalidate(paperQuestionAnswersProvider(areaId));
                },
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: widget.papers.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        'No papers match the current filter.',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: skimColors.subtleText,
                        ),
                      ),
                      if (widget.hasActiveFilter) ...<Widget>[
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: widget.onResetFilters,
                          icon: const Icon(
                            Icons.filter_alt_off_outlined,
                            size: 16,
                          ),
                          label: const Text('Clear filters'),
                        ),
                      ],
                    ],
                  ),
                )
              : activeQuestions.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'No active extraction columns yet. Open Areas → Questions to add per-paper table columns.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: skimColors.subtleText,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : Scrollbar(
                      controller: _verticalController,
                      thumbVisibility: true,
                      child: SingleChildScrollView(
                        controller: _verticalController,
                        child: Scrollbar(
                          controller: _horizontalController,
                          thumbVisibility: true,
                          child: SingleChildScrollView(
                            controller: _horizontalController,
                            scrollDirection: Axis.horizontal,
                            child: DataTable(
                              dataRowMinHeight: 58,
                              dataRowMaxHeight: 96,
                              columnSpacing: 20,
                              dividerThickness: 1,
                              border: TableBorder(
                                horizontalInside: BorderSide(
                                  color: skimColors.border,
                                ),
                                bottom: BorderSide(color: skimColors.border),
                              ),
                              headingRowColor: WidgetStatePropertyAll<Color>(
                                skimColors.elevatedBg,
                              ),
                              headingTextStyle:
                                  theme.textTheme.labelMedium?.copyWith(
                                color: theme.colorScheme.onSurface,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.3,
                              ),
                              columns: <DataColumn>[
                                DataColumn(
                                  tooltip:
                                      '${CorpusTier.coreAnchor.fullLabel} vs. ${CorpusTier.peripheralBridging.fullLabel}',
                                  label: const Text('Corpus tier'),
                                ),
                                const DataColumn(label: Text('Paper')),
                                for (final question in activeQuestions)
                                  DataColumn(
                                    tooltip: question.questionText,
                                    label: ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 220,
                                      ),
                                      child: Text(
                                        question.label,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ),
                              ],
                              rows: <DataRow>[
                                for (int i = 0; i < widget.papers.length; i++)
                                  _buildRow(
                                    theme: theme,
                                    skimColors: skimColors,
                                    isDark: isDark,
                                    rowIndex: i,
                                    paper: widget.papers[i],
                                    questions: activeQuestions,
                                    answerLookup: answerLookup,
                                    institutionalSettings:
                                        institutionalSettings,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
        ),
      ],
    );
  }

  DataRow _buildRow({
    required ThemeData theme,
    required SkimColors skimColors,
    required bool isDark,
    required int rowIndex,
    required IncludedPaperItem paper,
    required List<AreaExtractionQuestion> questions,
    required Map<String, PaperQuestionAnswer> answerLookup,
    required InstitutionalAccessSettings institutionalSettings,
  }) {
    final work = paper.work;
    final publishedAt = work?.publishedAt;
    final yearText = publishedAt?.year.toString();
    final isSeed = paper.isPriority1;
    final isToggling =
        widget.togglingCandidateIds.contains(paper.candidate.id);
    final copyInfo = _copyableIdentifier(work);
    final proxyUri = institutionalSettings.proxyUriForWork(work);

    final baseRowColor = isSeed
        ? Color.alphaBlend(
            skimColors.defer.withValues(alpha: isDark ? 0.08 : 0.06),
            skimColors.cardBg,
          )
        : rowIndex.isOdd
            ? Color.alphaBlend(
                skimColors.elevatedBg.withValues(alpha: isDark ? 0.45 : 0.55),
                skimColors.cardBg,
              )
            : skimColors.cardBg;

    final hoverRowColor = Color.alphaBlend(
      theme.colorScheme.primary.withValues(alpha: isDark ? 0.10 : 0.06),
      skimColors.cardBg,
    );

    return DataRow(
      color: WidgetStateProperty.resolveWith<Color?>(
        (Set<WidgetState> states) {
          if (states.contains(WidgetState.hovered)) {
            return hoverRowColor;
          }
          return baseRowColor;
        },
      ),
      cells: <DataCell>[
        DataCell(
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              IconButton(
                tooltip: isSeed
                    ? 'Core Anchor (Tier 1 · Defining) — click to move to Tier 2'
                    : 'Promote to Core Anchor (Tier 1 · Defining)',
                visualDensity: VisualDensity.compact,
                onPressed: isToggling
                    ? null
                    : () => widget.onTogglePriority(paper),
                icon: isToggling
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        isSeed
                            ? Icons.star_rounded
                            : Icons.star_border_rounded,
                        color:
                            isSeed ? skimColors.defer : skimColors.subtleText,
                        size: 20,
                      ),
              ),
              CorpusTierBadge(
                tier: paper.corpusTier,
                compact: true,
                useShortLabel: true,
              ),
            ],
          ),
        ),
        DataCell(
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 300),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: InkWell(
                    borderRadius: const BorderRadius.all(Radius.circular(6)),
                    onTap: () => widget.onOpenPaper(paper),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  work?.title ?? 'Untitled paper',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: theme.colorScheme.primary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (paper.hasFulltextMismatch) ...<Widget>[
                                const SizedBox(width: 4),
                                Padding(
                                  padding: const EdgeInsets.only(top: 1),
                                  child: FulltextMismatchBadge(
                                    work: work,
                                    compact: true,
                                    iconOnly: true,
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            <String>[
                              work?.formattedAuthors ?? 'Unknown authors',
                              if (yearText != null) yearText,
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (proxyUri != null)
                  IconButton(
                    tooltip: institutionalSettings.openButtonLabel,
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 28,
                      minHeight: 28,
                    ),
                    padding: EdgeInsets.zero,
                    onPressed: () => _openExternalUri(context, proxyUri),
                    icon: Icon(
                      Icons.account_balance_outlined,
                      size: 16,
                      color: skimColors.subtleText,
                    ),
                  ),
                if (copyInfo != null)
                  IconButton(
                    tooltip: 'Copy ${copyInfo.label}',
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 28,
                      minHeight: 28,
                    ),
                    padding: EdgeInsets.zero,
                    onPressed: () => _copyToClipboard(
                      context,
                      value: copyInfo.value,
                      label: copyInfo.label,
                    ),
                    icon: Icon(
                      Icons.link_rounded,
                      size: 16,
                      color: skimColors.subtleText,
                    ),
                  ),
              ],
            ),
          ),
        ),
        for (final question in questions)
          _buildAnswerCell(
            theme: theme,
            skimColors: skimColors,
            isDark: isDark,
            paper: paper,
            question: question,
            answer: answerLookup['${paper.workId}::${question.id}'],
          ),
      ],
    );
  }

  DataCell _buildAnswerCell({
    required ThemeData theme,
    required SkimColors skimColors,
    required bool isDark,
    required IncludedPaperItem paper,
    required AreaExtractionQuestion question,
    required PaperQuestionAnswer? answer,
  }) {
    if (answer == null) {
      return DataCell(
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 240),
          child: Text(
            '—',
            style: theme.textTheme.bodySmall?.copyWith(
              color: skimColors.subtleText,
            ),
          ),
        ),
      );
    }

    final confidenceColor = _confidenceColor(answer.confidence, skimColors);
    final shortConf = _confidenceShortBadge(answer.confidence);
    final isNotStated = answer.confidence.toLowerCase() == 'not_stated';

    return DataCell(
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 255),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: confidenceColor.withValues(alpha: isDark ? 0.18 : 0.12),
                  borderRadius: const BorderRadius.all(Radius.circular(4)),
                  border: Border.all(
                    color: confidenceColor.withValues(
                      alpha: isDark ? 0.38 : 0.28,
                    ),
                  ),
                ),
                child: Text(
                  shortConf,
                  style: TextStyle(
                    color: confidenceColor,
                    fontFamily: SkimTheme.monoFontFamily,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                answer.answerText,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: isNotStated
                      ? skimColors.subtleText
                      : theme.colorScheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
      onTap: () => _showAnswerDialog(
        paper: paper,
        question: question,
        answer: answer,
      ),
    );
  }

  Color _confidenceColor(String confidence, SkimColors skimColors) {
    return switch (confidence.toLowerCase()) {
      'high' => skimColors.include,
      'low' => skimColors.defer,
      'not_stated' => skimColors.neutral,
      _ => skimColors.info,
    };
  }

  String _confidenceLabel(String confidence) {
    return switch (confidence.toLowerCase()) {
      'high' => 'High',
      'low' => 'Low',
      'not_stated' => 'Not stated',
      _ => 'Medium',
    };
  }

  String _confidenceShortBadge(String confidence) {
    return switch (confidence.toLowerCase()) {
      'high' => 'HIGH',
      'low' => 'LOW',
      'not_stated' => 'NOT STATED',
      _ => 'MED',
    };
  }
}

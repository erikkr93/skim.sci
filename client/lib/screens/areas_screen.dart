import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../widgets/area_editor_dialog.dart';
import '../widgets/area_questions_dialog.dart';
import '../widgets/seed_paper_dialog.dart';
import '../widgets/status_badges.dart';

class AreasScreen extends ConsumerStatefulWidget {
  const AreasScreen({super.key});

  @override
  ConsumerState<AreasScreen> createState() => _AreasScreenState();
}

class _AreasScreenState extends ConsumerState<AreasScreen> {
  final Set<String> _scanningAreaIds = <String>{};

  Future<void> _createArea() async {
    final result = await AreaEditorDialog.show(context);
    if (result == null) return;

    try {
      final created = await ref.read(skimRepositoryProvider).createArea(
            name: result.name,
            description: result.description,
            queryConfig: result.queryConfig,
            scanEnabled: result.scanEnabled,
          );
      ref.invalidate(areasProvider);
      await ref.read(selectedAreaIdProvider.notifier).select(created.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Created area "${created.name}".')),
      );

      final runNow = await showDialog<bool>(
        context: context,
        builder: (BuildContext ctx) => AlertDialog(
          title: const Text('Run initial scan now?'),
          content: Text(
            'Trigger an immediate 14-day scan and analysis for "${created.name}" '
            'so papers start appearing in ~1–2 minutes.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Later'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.of(ctx).pop(true),
              icon: const Icon(Icons.radar_outlined, size: 18),
              label: const Text('Scan now'),
            ),
          ],
        ),
      );
      if (runNow == true && mounted) {
        await _triggerAreaScan(
          created,
          askOptions: false,
          defaultLookbackDays: 14,
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not create area: $e')),
      );
    }
  }

  Future<void> _triggerAreaScan(
    ScientificArea area, {
    bool askOptions = true,
    int defaultLookbackDays = 14,
  }) async {
    if (_scanningAreaIds.contains(area.id)) return;

    var selectedLookback = defaultLookbackDays;
    var selectedMode = 'run-daily';

    if (askOptions) {
      final options = await showDialog<(String, int)>(
        context: context,
        builder: (BuildContext ctx) => _ScanOptionsDialog(
          areaName: area.name,
          initialLookbackDays: defaultLookbackDays,
        ),
      );
      if (options == null) return;
      selectedMode = options.$1;
      selectedLookback = options.$2;
    }

    setState(() => _scanningAreaIds.add(area.id));
    try {
      await ref.read(skimRepositoryProvider).triggerPipeline(
            mode: selectedMode,
            areaId: area.id,
            lookbackDays: selectedLookback,
          );
      ref.invalidate(scanRunsProvider(area.id));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Scan triggered for "${area.name}" ($selectedLookback days) — '
            'results will appear in ~1–2 minutes.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not trigger scan: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _scanningAreaIds.remove(area.id));
      }
    }
  }

  Future<void> _editArea(ScientificArea area) async {
    final result = await AreaEditorDialog.show(context, existing: area);
    if (result == null) return;

    try {
      await ref.read(skimRepositoryProvider).updateArea(
            areaId: area.id,
            name: result.name,
            description: result.description,
            queryConfig: result.queryConfig,
            scanEnabled: result.scanEnabled,
          );
      ref.invalidate(areasProvider);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Updated "${result.name}".')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not update area: $e')),
      );
    }
  }

  Future<void> _addSeedPaper(ScientificArea area) async {
    final result = await SeedPaperDialog.show(context, areaName: area.name);
    if (result == null) return;

    try {
      await ref.read(skimRepositoryProvider).addSeedPaper(
            areaId: area.id,
            doi: result.doi,
            arxivId: result.arxivId,
            title: result.title,
          );
      ref.invalidate(seedPapersProvider(area.id));
      ref.invalidate(includedPapersProvider(area.id));
      if (!mounted) return;
      final identifier = result.doi ?? result.arxivId ?? 'seed paper';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Added seed paper ($identifier) to "${area.name}".'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not add seed paper: $e')),
      );
    }
  }

  Future<void> _toggleScanEnabled(ScientificArea area, bool enabled) async {
    try {
      await ref.read(skimRepositoryProvider).toggleAreaScanEnabled(
            areaId: area.id,
            scanEnabled: enabled,
          );
      ref.invalidate(areasProvider);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not update scan setting: $e')),
      );
    }
  }

  Future<void> _confirmDeleteArea(ScientificArea area) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('Delete scientific area?'),
        content: Text(
          'This will permanently delete "${area.name}" and its candidates, '
          'analyses, relations, and questions in this area.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: SkimTheme.excludeRed,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await ref.read(skimRepositoryProvider).deleteArea(area.id);
      if (ref.read(selectedAreaIdProvider) == area.id) {
        await ref.read(selectedAreaIdProvider.notifier).select(null);
      }
      ref.invalidate(areasProvider);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Deleted "${area.name}".')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not delete area: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final areasAsync = ref.watch(areasProvider);
    final activeArea = ref.watch(activeAreaProvider);
    final theme = Theme.of(context);

    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _createArea,
        icon: const Icon(Icons.add),
        label: const Text('New area'),
      ),
      body: areasAsync.when(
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
                Text('Could not load scientific areas: $error'),
                const SizedBox(height: 12),
                FilledButton.tonal(
                  onPressed: () => ref.invalidate(areasProvider),
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
        data: (List<ScientificArea> areas) {
          return RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(areasProvider);
              await ref.read(areasProvider.future);
            },
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 96),
              children: <Widget>[
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 860),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Scientific areas',
                          style: theme.textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Each area maintains its own discovery runs, preference vector, papers, and living questions.',
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: 18),
                        if (areas.isEmpty)
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(32),
                              child: Column(
                                children: <Widget>[
                                  Icon(
                                    Icons.track_changes_outlined,
                                    size: 48,
                                    color: theme.colorScheme.primary,
                                  ),
                                  const SizedBox(height: 14),
                                  Text(
                                    'Define your first scientific area',
                                    style: theme.textTheme.titleLarge,
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    'Describe a field or research problem in plain language to start receiving daily candidate papers.',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                  const SizedBox(height: 18),
                                  FilledButton.icon(
                                    onPressed: _createArea,
                                    icon: const Icon(Icons.add),
                                    label: const Text('Create area'),
                                  ),
                                ],
                              ),
                            ),
                          )
                        else
                          for (final area in areas) ...<Widget>[
                            _AreaCard(
                              area: area,
                              isActive: activeArea?.id == area.id,
                              isScanning: _scanningAreaIds.contains(area.id),
                              onSelect: () async {
                                await ref
                                    .read(selectedAreaIdProvider.notifier)
                                    .select(area.id);
                                ref.read(activeTabIndexProvider.notifier).state =
                                    0;
                              },
                              onEdit: () => _editArea(area),
                              onDelete: () => _confirmDeleteArea(area),
                              onAddSeed: () => _addSeedPaper(area),
                              onEditQuestions: () =>
                                  AreaQuestionsDialog.show(context, area: area),
                              onScanNow: () => _triggerAreaScan(area),
                              onToggleScan: (bool enabled) =>
                                  _toggleScanEnabled(area, enabled),
                            ),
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
      ),
    );
  }
}

class _AreaCard extends StatelessWidget {
  const _AreaCard({
    required this.area,
    required this.isActive,
    required this.isScanning,
    required this.onSelect,
    required this.onEdit,
    required this.onDelete,
    required this.onAddSeed,
    required this.onEditQuestions,
    required this.onScanNow,
    required this.onToggleScan,
  });

  final ScientificArea area;
  final bool isActive;
  final bool isScanning;
  final VoidCallback onSelect;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onAddSeed;
  final VoidCallback onEditQuestions;
  final VoidCallback onScanNow;
  final ValueChanged<bool> onToggleScan;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final lastScanned = area.lastScannedAt != null
        ? DateFormat.yMMMd().add_Hm().format(area.lastScannedAt!.toLocal())
        : 'Never scanned';
    final queryCount = area.searchQueries.length;

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: isActive ? scheme.primary : theme.dividerColor,
          width: isActive ? 1.5 : 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Flexible(
                            child: Text(
                              area.name,
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                          if (isActive) ...<Widget>[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.primaryContainer,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                'Active',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onPrimaryContainer,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        area.description,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Area actions',
                  onSelected: (String action) {
                    if (action == 'edit') onEdit();
                    if (action == 'delete') onDelete();
                  },
                  itemBuilder: (BuildContext ctx) =>
                      const <PopupMenuEntry<String>>[
                    PopupMenuItem<String>(
                      value: 'edit',
                      child: ListTile(
                        leading: Icon(Icons.edit_outlined),
                        title: Text('Edit'),
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                    PopupMenuItem<String>(
                      value: 'delete',
                      child: ListTile(
                        leading: Icon(Icons.delete_outline),
                        title: Text('Delete'),
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                if (queryCount > 0)
                  Tooltip(
                    message: area.searchQueries.join('\n'),
                    child: StatusPill(
                      label:
                          '$queryCount search ${queryCount == 1 ? 'query' : 'queries'}',
                      color: SkimTheme.infoSlate,
                      icon: Icons.search,
                      compact: true,
                    ),
                  )
                else
                  const StatusPill(
                    label: 'Auto-generated queries on next scan',
                    color: SkimTheme.seedTeal,
                    icon: Icons.auto_awesome_outlined,
                    compact: true,
                  ),
                for (final kw in area.keywords)
                  Chip(
                    label: Text(kw),
                    visualDensity: VisualDensity.compact,
                  ),
                for (final cat in area.arxivCategories)
                  Chip(
                    avatar: const Icon(Icons.tag, size: 13),
                    label: Text(cat),
                    visualDensity: VisualDensity.compact,
                  ),
                for (final cat in area.biorxivCategories)
                  Chip(
                    avatar: const Icon(Icons.biotech_outlined, size: 13),
                    label: Text(cat),
                    visualDensity: VisualDensity.compact,
                  ),
                for (final ex in area.excludeTerms)
                  Chip(
                    avatar: const Icon(Icons.block, size: 13),
                    label: Text(ex),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
            const SizedBox(height: 12),
            const Divider(),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      Icons.schedule,
                      size: 16,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'Last scan: $lastScanned',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const Text('Daily scan'),
                        const SizedBox(width: 4),
                        Switch(
                          value: area.scanEnabled,
                          onChanged: onToggleScan,
                        ),
                      ],
                    ),
                    FilledButton.tonalIcon(
                      onPressed: isScanning ? null : onScanNow,
                      icon: isScanning
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.radar_outlined, size: 18),
                      label: Text(isScanning ? 'Triggering...' : 'Scan now'),
                    ),
                    TextButton.icon(
                      onPressed: onAddSeed,
                      icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                      label: const Text('Add seed'),
                    ),
                    TextButton.icon(
                      onPressed: onEditQuestions,
                      icon: const Icon(Icons.quiz_outlined, size: 18),
                      label: const Text('Questions'),
                    ),
                    TextButton.icon(
                      onPressed: onSelect,
                      icon: const Icon(Icons.layers_outlined, size: 18),
                      label: const Text('Open triage'),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 4),
            _SeedPapersSection(areaId: area.id),
            _ScanRunsSection(areaId: area.id),
          ],
        ),
      ),
    );
  }
}

class _ScanOptionsDialog extends StatefulWidget {
  const _ScanOptionsDialog({
    required this.areaName,
    required this.initialLookbackDays,
  });

  final String areaName;
  final int initialLookbackDays;

  @override
  State<_ScanOptionsDialog> createState() => _ScanOptionsDialogState();
}

class _ScanOptionsDialogState extends State<_ScanOptionsDialog> {
  static const List<int> _lookbackOptions = <int>[7, 14, 30];

  late int _lookbackDays;
  String _mode = 'run-daily';

  @override
  void initState() {
    super.initState();
    _lookbackDays = widget.initialLookbackDays;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text('Scan "${widget.areaName}"'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('Lookback window', style: theme.textTheme.labelLarge),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final days in _lookbackOptions)
                  ChoiceChip(
                    label: Text('$days days'),
                    selected: _lookbackDays == days,
                    onSelected: (bool _) =>
                        setState(() => _lookbackDays = days),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Text('Pipeline mode', style: theme.textTheme.labelLarge),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                ChoiceChip(
                  label: const Text('Scan & analyze'),
                  selected: _mode == 'run-daily',
                  onSelected: (bool _) =>
                      setState(() => _mode = 'run-daily'),
                ),
                ChoiceChip(
                  label: const Text('Scan only'),
                  selected: _mode == 'scan',
                  onSelected: (bool _) => setState(() => _mode = 'scan'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              'Dispatches daily-scan.yml via GitHub Actions. '
              'New candidates typically appear in 1–2 minutes.',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: () =>
              Navigator.of(context).pop((_mode, _lookbackDays)),
          icon: const Icon(Icons.radar_outlined, size: 18),
          label: const Text('Run scan'),
        ),
      ],
    );
  }
}

class _SeedPapersSection extends StatefulWidget {
  const _SeedPapersSection({required this.areaId});

  final String areaId;

  @override
  State<_SeedPapersSection> createState() => _SeedPapersSectionState();
}

class _SeedPapersSectionState extends State<_SeedPapersSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 8),
        leading: const Icon(Icons.bookmark_outline, size: 20),
        title: Text('Seed papers', style: theme.textTheme.titleSmall),
        onExpansionChanged: (bool expanded) =>
            setState(() => _expanded = expanded),
        children: <Widget>[
          if (_expanded) _SeedPapersBody(areaId: widget.areaId),
        ],
      ),
    );
  }
}

class _SeedPapersBody extends ConsumerWidget {
  const _SeedPapersBody({required this.areaId});

  final String areaId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final seedsAsync = ref.watch(seedPapersProvider(areaId));
    final theme = Theme.of(context);

    return seedsAsync.when(
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      ),
      error: (Object error, StackTrace stack) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                'Could not load seed papers: $error',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: SkimTheme.excludeRed,
                ),
              ),
            ),
            TextButton(
              onPressed: () => ref.invalidate(seedPapersProvider(areaId)),
              child: const Text('Retry'),
            ),
          ],
        ),
      ),
      data: (List<AreaCandidate> seeds) {
        if (seeds.isEmpty) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              'No seed papers yet. Use "Add seed" with a DOI or arXiv ID to anchor discovery.',
              style: theme.textTheme.bodySmall,
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (final seed in seeds) _SeedPaperTile(candidate: seed),
          ],
        );
      },
    );
  }
}

class _SeedPaperTile extends StatelessWidget {
  const _SeedPaperTile({required this.candidate});

  final AreaCandidate candidate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final work = candidate.work;
    final doi = work?.doi;
    final arxivId = work?.arxivId;
    final title = work?.title;
    final displayTitle = (title != null && title.trim().isNotEmpty)
        ? title.trim()
        : (doi != null && doi.trim().isNotEmpty)
            ? doi.trim()
            : (arxivId != null && arxivId.trim().isNotEmpty)
                ? 'arXiv:${arxivId.trim()}'
                : 'Untitled seed paper';
    final identifiers = <String>[
      if (doi != null && doi.trim().isNotEmpty) 'DOI: ${doi.trim()}',
      if (arxivId != null && arxivId.trim().isNotEmpty)
        'arXiv: ${arxivId.trim()}',
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              displayTitle,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w500,
              ),
            ),
            if (identifiers.isNotEmpty) ...<Widget>[
              const SizedBox(height: 2),
              Text(
                identifiers.join('  •  '),
                style: theme.textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ScanRunsSection extends ConsumerStatefulWidget {
  const _ScanRunsSection({required this.areaId});

  final String areaId;

  @override
  ConsumerState<_ScanRunsSection> createState() => _ScanRunsSectionState();
}

class _ScanRunsSectionState extends ConsumerState<_ScanRunsSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 8),
        leading: const Icon(Icons.history, size: 20),
        title: Text('Recent scan runs', style: theme.textTheme.titleSmall),
        onExpansionChanged: (bool expanded) {
          setState(() => _expanded = expanded);
          if (expanded) {
            ref.invalidate(scanRunsProvider(widget.areaId));
          }
        },
        children: <Widget>[
          if (_expanded) _ScanRunsBody(areaId: widget.areaId),
        ],
      ),
    );
  }
}

class _ScanRunsBody extends ConsumerWidget {
  const _ScanRunsBody({required this.areaId});

  final String areaId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final runsAsync = ref.watch(scanRunsProvider(areaId));
    final theme = Theme.of(context);

    return runsAsync.when(
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      ),
      error: (Object error, StackTrace stack) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                'Could not load scan runs: $error',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: SkimTheme.excludeRed,
                ),
              ),
            ),
            TextButton(
              onPressed: () => ref.invalidate(scanRunsProvider(areaId)),
              child: const Text('Retry'),
            ),
          ],
        ),
      ),
      data: (List<AreaScanRun> runs) {
        if (runs.isEmpty) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    'No scan runs recorded yet.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                TextButton.icon(
                  onPressed: () => ref.invalidate(scanRunsProvider(areaId)),
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Refresh'),
                ),
              ],
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => ref.invalidate(scanRunsProvider(areaId)),
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('Refresh'),
              ),
            ),
            for (final run in runs) _ScanRunTile(run: run),
          ],
        );
      },
    );
  }
}

class _ScanRunTile extends StatelessWidget {
  const _ScanRunTile({required this.run});

  final AreaScanRun run;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (Color color, IconData icon) = switch (run.status) {
      ScanRunStatus.running => (const Color(0xFF0284C7), Icons.autorenew),
      ScanRunStatus.completed => (
          SkimTheme.includeGreen,
          Icons.check_circle_outline,
        ),
      ScanRunStatus.failed => (SkimTheme.excludeRed, Icons.error_outline),
    };
    final timestamp =
        DateFormat.yMMMd().add_Hm().format(run.startedAt.toLocal());
    final errorMessage = run.errorMessage;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                StatusPill(
                  label: run.status.label,
                  color: color,
                  icon: icon,
                  compact: true,
                ),
                Text(timestamp, style: theme.textTheme.bodySmall),
                Text(
                  '${run.candidatesFound} found / ${run.candidatesAdded} added',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            if (run.status == ScanRunStatus.failed &&
                errorMessage != null &&
                errorMessage.isNotEmpty) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                errorMessage,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: SkimTheme.excludeRed,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

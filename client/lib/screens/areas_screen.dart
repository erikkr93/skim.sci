import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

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

  Future<void> _setActiveArea(
    ScientificArea area, {
    required bool openTriage,
  }) async {
    await ref.read(selectedAreaIdProvider.notifier).select(area.id);
    ref.read(selectedPaperWorkIdProvider.notifier).state = null;
    if (openTriage) {
      ref.read(activeTabIndexProvider.notifier).state = 0;
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('Active area set to "${area.name}".'),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  Future<void> _createArea() async {
    final result = await AreaEditorDialog.show(context);
    if (result == null || !mounted) return;

    try {
      final created = await ref.read(skimRepositoryProvider).createArea(
            name: result.name,
            description: result.description,
            queryConfig: result.queryConfig,
            scanEnabled: result.scanEnabled,
          );
      ref.invalidate(areasProvider);
      await ref.read(selectedAreaIdProvider.notifier).select(created.id);
      ref.read(selectedPaperWorkIdProvider.notifier).state = null;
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
      if (options == null || !mounted) return;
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
    if (result == null || !mounted) return;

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
    if (result == null || !mounted) return;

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
      builder: (BuildContext ctx) {
        final errScheme = Theme.of(ctx).colorScheme;
        return AlertDialog(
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

    try {
      await ref.read(skimRepositoryProvider).deleteArea(area.id);
      if (ref.read(selectedAreaIdProvider) == area.id) {
        await ref.read(selectedAreaIdProvider.notifier).select(null);
        ref.read(selectedPaperWorkIdProvider.notifier).state = null;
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
    final skimColors = SkimColors.of(context);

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
                Icon(
                  Icons.error_outline,
                  size: 42,
                  color: skimColors.exclude,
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
                        Row(
                          children: <Widget>[
                            Expanded(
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
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: skimColors.subtleText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (areas.isNotEmpty)
                              StatusPill(
                                label:
                                    '${areas.length} ${areas.length == 1 ? 'area' : 'areas'}',
                                color: skimColors.neutral,
                                compact: true,
                              ),
                          ],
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
                                      color: skimColors.subtleText,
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
                              onSetActive: () => _setActiveArea(
                                area,
                                openTriage: false,
                              ),
                              onOpenTriage: () => _setActiveArea(
                                area,
                                openTriage: true,
                              ),
                              onEdit: () => _editArea(area),
                              onDelete: () => _confirmDeleteArea(area),
                              onAddSeed: () => _addSeedPaper(area),
                              onEditQuestions: () =>
                                  AreaQuestionsDialog.show(context, area: area),
                              onScanNow: () => _triggerAreaScan(area),
                              onToggleScan: (bool enabled) =>
                                  _toggleScanEnabled(area, enabled),
                            ),
                            const SizedBox(height: 14),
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
    required this.onSetActive,
    required this.onOpenTriage,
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
  final VoidCallback onSetActive;
  final VoidCallback onOpenTriage;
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
    final skimColors = SkimColors.of(context);
    final lastScanned = area.lastScannedAt != null
        ? DateFormat.yMMMd().add_Hm().format(area.lastScannedAt!.toLocal())
        : 'Never scanned';
    final queryCount = area.searchQueries.length;
    final shortId =
        area.id.length > 8 ? area.id.substring(0, 8) : area.id;

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        boxShadow: isActive
            ? <BoxShadow>[
                BoxShadow(
                  color: skimColors.glowBorder,
                  blurRadius: 18,
                  spreadRadius: 0,
                ),
              ]
            : const <BoxShadow>[],
      ),
      child: Card(
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: isActive
                ? scheme.primary.withValues(alpha: 0.72)
                : skimColors.border,
            width: isActive ? 1.5 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (isActive)
              Container(
                height: 2.5,
                decoration: BoxDecoration(
                  gradient: skimColors.accentGradient,
                ),
              ),
            Padding(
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
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: <Widget>[
                                Text(
                                  area.name,
                                  style: theme.textTheme.titleMedium,
                                ),
                                if (isActive)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: scheme.primary
                                          .withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: scheme.primary
                                            .withValues(alpha: 0.42),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        Container(
                                          width: 6,
                                          height: 6,
                                          decoration: BoxDecoration(
                                            color: scheme.primary,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                        const SizedBox(width: 5),
                                        Text(
                                          'ACTIVE',
                                          style: TextStyle(
                                            fontFamily:
                                                SkimTheme.monoFontFamily,
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                            letterSpacing: 0.7,
                                            color: scheme.primary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                Text(
                                  '#$shortId',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    fontFamily: SkimTheme.monoFontFamily,
                                    color: skimColors.subtleText,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              area.description,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: skimColors.subtleText,
                              ),
                            ),
                          ],
                        ),
                      ),
                      PopupMenuButton<String>(
                        tooltip: 'Area actions',
                        onSelected: (String action) {
                          if (action == 'set_active') onSetActive();
                          if (action == 'triage') onOpenTriage();
                          if (action == 'edit') onEdit();
                          if (action == 'delete') onDelete();
                        },
                        itemBuilder: (BuildContext ctx) =>
                            <PopupMenuEntry<String>>[
                          if (!isActive)
                            const PopupMenuItem<String>(
                              value: 'set_active',
                              child: ListTile(
                                leading: Icon(
                                  Icons.check_circle_outline_rounded,
                                ),
                                title: Text('Set active'),
                                contentPadding: EdgeInsets.zero,
                              ),
                            ),
                          const PopupMenuItem<String>(
                            value: 'triage',
                            child: ListTile(
                              leading: Icon(Icons.style_outlined),
                              title: Text('Open triage'),
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                          const PopupMenuItem<String>(
                            value: 'edit',
                            child: ListTile(
                              leading: Icon(Icons.edit_outlined),
                              title: Text('Edit'),
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                          const PopupMenuDivider(),
                          PopupMenuItem<String>(
                            value: 'delete',
                            child: ListTile(
                              leading: Icon(
                                Icons.delete_outline,
                                color: skimColors.exclude,
                              ),
                              title: Text(
                                'Delete',
                                style: TextStyle(color: skimColors.exclude),
                              ),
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
                            color: skimColors.info,
                            icon: Icons.search,
                            compact: true,
                          ),
                        )
                      else
                        StatusPill(
                          label: 'Auto-generated queries on next scan',
                          color: scheme.primary,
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
                          label: Text(
                            cat,
                            style: const TextStyle(
                              fontFamily: SkimTheme.monoFontFamily,
                              fontSize: 12,
                            ),
                          ),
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
                          avatar: Icon(
                            Icons.block,
                            size: 13,
                            color: skimColors.exclude,
                          ),
                          label: Text(ex),
                          visualDensity: VisualDensity.compact,
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Divider(color: skimColors.border),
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
                            size: 15,
                            color: skimColors.subtleText,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'Last scan: $lastScanned',
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontFamily: SkimTheme.monoFontFamily,
                              fontSize: 11,
                              color: skimColors.subtleText,
                              fontFeatures: const <FontFeature>[
                                FontFeature.tabularFigures(),
                              ],
                            ),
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
                              Text(
                                'Daily scan',
                                style: theme.textTheme.bodySmall,
                              ),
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
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.radar_outlined, size: 18),
                            label: Text(
                              isScanning ? 'Triggering...' : 'Scan now',
                            ),
                          ),
                          if (!isActive)
                            OutlinedButton.icon(
                              onPressed: onSetActive,
                              icon: const Icon(
                                Icons.check_circle_outline_rounded,
                                size: 17,
                              ),
                              label: const Text('Set active'),
                            ),
                          OutlinedButton.icon(
                            onPressed: onOpenTriage,
                            style: isActive
                                ? OutlinedButton.styleFrom(
                                    foregroundColor: scheme.primary,
                                    side: BorderSide(
                                      color: scheme.primary
                                          .withValues(alpha: 0.48),
                                    ),
                                  )
                                : null,
                            icon: const Icon(Icons.style_outlined, size: 17),
                            label: const Text('Open triage'),
                          ),
                          TextButton.icon(
                            onPressed: onAddSeed,
                            icon: const Icon(
                              Icons.bookmark_add_outlined,
                              size: 18,
                            ),
                            label: const Text('Add seed'),
                          ),
                          TextButton.icon(
                            onPressed: onEditQuestions,
                            icon: const Icon(Icons.quiz_outlined, size: 18),
                            label: const Text('Questions'),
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
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    return AlertDialog(
      title: Row(
        children: <Widget>[
          Icon(Icons.radar_outlined, size: 22, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Scan "${widget.areaName}"',
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SizedBox(
          width: 420,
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
                      label: Text(
                        '$days days',
                        style: const TextStyle(
                          fontFeatures: <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      ),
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
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: skimColors.elevatedBg.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: skimColors.border),
                ),
                child: Text(
                  'Dispatches daily-scan.yml via GitHub Actions. '
                  'New candidates typically appear in 1–2 minutes.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: skimColors.subtleText,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.of(context).pop((_mode, _lookbackDays)),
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
    final skimColors = SkimColors.of(context);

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
                  color: skimColors.exclude,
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
              style: theme.textTheme.bodySmall?.copyWith(
                color: skimColors.subtleText,
              ),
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

  Uri? _resolveSeedUrl(Work? work) {
    final direct = work?.primaryUrl;
    if (direct != null) return direct;
    final doi = work?.doi?.trim();
    if (doi != null && doi.isNotEmpty) {
      final clean = doi.replaceFirst(RegExp(r'^https?://doi\.org/'), '');
      return Uri.tryParse('https://doi.org/$clean');
    }
    final arxiv = work?.arxivId?.trim();
    if (arxiv != null && arxiv.isNotEmpty) {
      return Uri.tryParse('https://arxiv.org/abs/$arxiv');
    }
    return null;
  }

  Future<void> _copyIdentifier(BuildContext context, String value) async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: value));
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('Copied "$value" to clipboard.'),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  Future<void> _openUrl(BuildContext context, Uri url) async {
    final messenger = ScaffoldMessenger.of(context);
    final launched = await launchUrl(
      url,
      mode: LaunchMode.externalApplication,
    );
    if (!launched) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Could not open ${url.toString()}')),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final work = candidate.work;
    final doi = work?.doi?.trim();
    final arxivId = work?.arxivId?.trim();
    final title = work?.title;
    final displayTitle = (title != null && title.trim().isNotEmpty)
        ? title.trim()
        : (doi != null && doi.isNotEmpty)
            ? doi
            : (arxivId != null && arxivId.isNotEmpty)
                ? 'arXiv:$arxivId'
                : 'Untitled seed paper';

    final copyTarget = (doi != null && doi.isNotEmpty)
        ? doi
        : (arxivId != null && arxivId.isNotEmpty)
            ? 'arXiv:$arxivId'
            : displayTitle;
    final externalUrl = _resolveSeedUrl(work);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: skimColors.elevatedBg.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: skimColors.border),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    displayTitle,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if ((doi != null && doi.isNotEmpty) ||
                      (arxivId != null && arxivId.isNotEmpty)) ...<Widget>[
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: <Widget>[
                        if (doi != null && doi.isNotEmpty)
                          Text(
                            'DOI: $doi',
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontFamily: SkimTheme.monoFontFamily,
                              fontSize: 11,
                              color: skimColors.subtleText,
                            ),
                          ),
                        if (arxivId != null && arxivId.isNotEmpty)
                          Text(
                            'arXiv: $arxivId',
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontFamily: SkimTheme.monoFontFamily,
                              fontSize: 11,
                              color: skimColors.subtleText,
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 6),
            IconButton(
              tooltip: 'Copy identifier',
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              onPressed: () => _copyIdentifier(context, copyTarget),
              icon: Icon(
                Icons.content_copy_rounded,
                color: skimColors.subtleText,
              ),
            ),
            if (externalUrl != null)
              IconButton(
                tooltip: 'Open paper link',
                visualDensity: VisualDensity.compact,
                iconSize: 16,
                onPressed: () => _openUrl(context, externalUrl),
                icon: Icon(
                  Icons.open_in_new_rounded,
                  color: skimColors.info,
                ),
              ),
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
    final skimColors = SkimColors.of(context);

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
                  color: skimColors.exclude,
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
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: skimColors.subtleText,
                    ),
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
    final skimColors = SkimColors.of(context);
    final (Color color, IconData icon) = switch (run.status) {
      ScanRunStatus.running => (skimColors.info, Icons.autorenew),
      ScanRunStatus.completed => (
          skimColors.include,
          Icons.check_circle_outline,
        ),
      ScanRunStatus.failed => (skimColors.exclude, Icons.error_outline),
    };
    final timestamp =
        DateFormat.yMMMd().add_Hm().format(run.startedAt.toLocal());
    final shortRunId =
        run.id.length > 8 ? run.id.substring(0, 8) : run.id;
    final errorMessage = run.errorMessage;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: skimColors.elevatedBg.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: skimColors.border),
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
                Text(
                  timestamp,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontFamily: SkimTheme.monoFontFamily,
                    fontSize: 11,
                    color: skimColors.subtleText,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
                Text(
                  '#$shortRunId',
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontFamily: SkimTheme.monoFontFamily,
                    fontSize: 11,
                    color: skimColors.subtleText,
                  ),
                ),
                Text(
                  '${run.candidatesFound} found · +${run.candidatesAdded} added',
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontFamily: SkimTheme.monoFontFamily,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: theme.colorScheme.onSurface,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ],
            ),
            if (run.status == ScanRunStatus.failed &&
                errorMessage != null &&
                errorMessage.isNotEmpty) ...<Widget>[
              const SizedBox(height: 6),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                decoration: BoxDecoration(
                  color: skimColors.exclude.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: skimColors.exclude.withValues(alpha: 0.30),
                  ),
                ),
                child: Text(
                  errorMessage,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: skimColors.exclude,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

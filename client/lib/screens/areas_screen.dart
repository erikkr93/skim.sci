import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/llm_defaults.dart';
import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../widgets/area_editor_dialog.dart';
import '../widgets/area_questions_dialog.dart';
import '../widgets/area_suggestions_dialog.dart';
import '../widgets/seed_paper_dialog.dart';
import '../widgets/status_badges.dart';
import 'llm_settings_screen.dart';

class AreasScreen extends ConsumerStatefulWidget {
  const AreasScreen({super.key});

  @override
  ConsumerState<AreasScreen> createState() => _AreasScreenState();
}

class _AreasScreenState extends ConsumerState<AreasScreen> {
  final Set<String> _scanningAreaIds = <String>{};
  final Set<String> _dismissingSuggestionAreaIds = <String>{};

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

  String _formatLookback(int days) {
    if (days >= 365 && days % 365 == 0) {
      final years = days ~/ 365;
      return years == 1 ? '1 year' : '$years years';
    }
    return days == 1 ? '1 day' : '$days days';
  }

  Future<void> _triggerAreaScan(
    ScientificArea area, {
    bool askOptions = true,
    int defaultLookbackDays = 14,
    String initialMode = 'run-daily',
  }) async {
    if (_scanningAreaIds.contains(area.id)) return;

    var selectedLookback = defaultLookbackDays;
    var selectedMode = initialMode;
    int? selectedMaxCandidates;
    double? selectedAutoDeclineThreshold;
    String? selectedModelOverride;

    if (askOptions) {
      final options = await showDialog<_ScanOptionsResult>(
        context: context,
        builder: (BuildContext ctx) => _ScanOptionsDialog(
          areaName: area.name,
          initialLookbackDays: defaultLookbackDays,
          initialAutoDeclineThreshold: area.autoDeclineThreshold,
          initialMode: initialMode,
        ),
      );
      if (options == null || !mounted) return;
      selectedMode = options.mode;
      selectedLookback = options.lookbackDays;
      selectedMaxCandidates = options.maxCandidates;
      selectedAutoDeclineThreshold = options.autoDeclineThreshold;
      selectedModelOverride = options.modelOverride;
    }

    setState(() => _scanningAreaIds.add(area.id));
    try {
      final isAnalyzeOnly = selectedMode == 'analyze';
      final response = await ref.read(skimRepositoryProvider).triggerPipeline(
            mode: selectedMode,
            areaId: area.id,
            lookbackDays: isAnalyzeOnly ? null : selectedLookback,
            maxCandidates: isAnalyzeOnly ? null : selectedMaxCandidates,
            autoDeclineThreshold:
                isAnalyzeOnly ? null : selectedAutoDeclineThreshold,
            modelOverride: selectedMode == 'scan' ? null : selectedModelOverride,
          );
      final modelLabel = selectedModelOverride;
      ref.read(pipelineActivityProvider.notifier).recordLaunch(
            areaId: area.id,
            areaName: area.name,
            mode: selectedMode,
            label: isAnalyzeOnly
                ? (modelLabel != null && modelLabel.isNotEmpty
                    ? 'Analyzing ($modelLabel)'
                    : 'Analyzing queued papers')
                : 'Scanning (${_formatLookback(selectedLookback)})',
            dispatchResponse: response,
          );
      if (!isAnalyzeOnly) {
        ref.invalidate(scanRunsProvider(area.id));
      }
      if (!mounted) return;
      final String message;
      if (isAnalyzeOnly) {
        final suffix = modelLabel != null && modelLabel.isNotEmpty
            ? ' ($modelLabel)'
            : '';
        message =
            'Deep analysis triggered for "${area.name}"$suffix — '
            'results will appear in ~1–2 minutes.';
      } else {
        final effectiveThreshold =
            selectedAutoDeclineThreshold ?? area.autoDeclineThreshold;
        final details = <String>[
          _formatLookback(selectedLookback),
          if (selectedMaxCandidates != null) 'max $selectedMaxCandidates papers',
          if (effectiveThreshold != null && effectiveThreshold > 0.0)
            'auto-decline < ${(effectiveThreshold * 100).round()}%',
          if (selectedMode == 'run-daily' &&
              selectedModelOverride != null &&
              selectedModelOverride.isNotEmpty)
            'analysis: $selectedModelOverride',
        ];
        message =
            'Scan triggered for "${area.name}" (${details.join(', ')}) — '
            'results will appear in ~1–2 minutes.';
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            selectedMode == 'analyze'
                ? 'Could not trigger analysis: $e'
                : 'Could not trigger scan: $e',
          ),
        ),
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
      final mergedQueryConfig = Map<String, dynamic>.from(result.queryConfig);
      ScientificArea? latestArea;
      try {
        final latestAreas = await ref.read(areasProvider.future);
        for (final candidate in latestAreas) {
          if (candidate.id == area.id) {
            latestArea = candidate;
            break;
          }
        }
      } catch (_) {
        latestArea = null;
      }
      if (!mounted) return;
      if (latestArea != null) {
        if (latestArea.queryConfig.containsKey('pending_suggestions')) {
          mergedQueryConfig['pending_suggestions'] =
              latestArea.queryConfig['pending_suggestions'];
        } else {
          mergedQueryConfig.remove('pending_suggestions');
        }
        if (latestArea.queryConfig.containsKey('last_suggestion_fingerprint')) {
          mergedQueryConfig['last_suggestion_fingerprint'] =
              latestArea.queryConfig['last_suggestion_fingerprint'];
        } else {
          mergedQueryConfig.remove('last_suggestion_fingerprint');
        }
      }

      await ref.read(skimRepositoryProvider).updateArea(
            areaId: area.id,
            name: result.name,
            description: result.description,
            queryConfig: mergedQueryConfig,
            scanEnabled: result.scanEnabled,
          );
      if (!mounted) return;
      ref.invalidate(areasProvider);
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

  Future<void> _openSuggestions(ScientificArea area) async {
    await AreaSuggestionsDialog.show(context, area: area);
  }

  Future<void> _dismissSuggestion(ScientificArea area) async {
    if (_dismissingSuggestionAreaIds.contains(area.id)) return;
    setState(() => _dismissingSuggestionAreaIds.add(area.id));
    try {
      await ref.read(skimRepositoryProvider).dismissAreaSuggestion(area: area);
      if (!mounted) return;
      ref.invalidate(areasProvider);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Dismissed suggested updates for "${area.name}".'),
          ),
        );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not dismiss suggestions: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _dismissingSuggestionAreaIds.remove(area.id));
      }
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
      final identifier = result.doi ?? result.arxivId ?? 'Core Anchor paper';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Added Core Anchor ($identifier) to "${area.name}".'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not add Core Anchor paper: $e')),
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
                              isDismissingSuggestion:
                                  _dismissingSuggestionAreaIds.contains(
                                    area.id,
                                  ),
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
                              onOpenSuggestions: () => _openSuggestions(area),
                              onDismissSuggestion: () =>
                                  _dismissSuggestion(area),
                              onAddSeed: () => _addSeedPaper(area),
                              onEditQuestions: () =>
                                  AreaQuestionsDialog.show(context, area: area),
                              onScanNow: () => _triggerAreaScan(area),
                              onAnalyzeOnly: () => _triggerAreaScan(
                                area,
                                initialMode: 'analyze',
                              ),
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

const int _kDefaultMaxVisibleTags = 6;

class _AreaCard extends ConsumerStatefulWidget {
  const _AreaCard({
    required this.area,
    required this.isActive,
    required this.isScanning,
    required this.isDismissingSuggestion,
    required this.onSetActive,
    required this.onOpenTriage,
    required this.onEdit,
    required this.onDelete,
    required this.onOpenSuggestions,
    required this.onDismissSuggestion,
    required this.onAddSeed,
    required this.onEditQuestions,
    required this.onScanNow,
    required this.onAnalyzeOnly,
    required this.onToggleScan,
  });

  final ScientificArea area;
  final bool isActive;
  final bool isScanning;
  final bool isDismissingSuggestion;
  final VoidCallback onSetActive;
  final VoidCallback onOpenTriage;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onOpenSuggestions;
  final VoidCallback onDismissSuggestion;
  final VoidCallback onAddSeed;
  final VoidCallback onEditQuestions;
  final VoidCallback onScanNow;
  final VoidCallback onAnalyzeOnly;
  final ValueChanged<bool> onToggleScan;

  @override
  ConsumerState<_AreaCard> createState() => _AreaCardState();
}

class _AreaCardState extends ConsumerState<_AreaCard> {
  bool _tagsExpanded = false;

  @override
  Widget build(BuildContext context) {
    final area = widget.area;
    final isActive = widget.isActive;
    final isScanning = widget.isScanning;
    final isDismissingSuggestion = widget.isDismissingSuggestion;
    final activeJob = ref.watch(areaPipelineJobProvider(area.id));
    final isJobRunning = activeJob != null && activeJob.isRunning;
    final isScanRunning = activeJob != null && activeJob.isRunning && activeJob.isScanLike;
    final isAnalyzeRunning = activeJob != null &&
        activeJob.isRunning &&
        activeJob.isAnalyzeLike &&
        !activeJob.isScanLike;
    final isBusy = isScanning || isJobRunning;

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final lastScanned = area.lastScannedAt != null
        ? DateFormat.yMMMd().add_Hm().format(area.lastScannedAt!.toLocal())
        : 'Never scanned';
    final queryCount = area.searchQueries.length;
    final autoDeclineThreshold = area.autoDeclineThreshold;
    final shortId =
        area.id.length > 8 ? area.id.substring(0, 8) : area.id;
    final pendingSuggestion = area.pendingSuggestions;

    final tagChips = <Widget>[
      for (final kw in area.keywords)
        Tooltip(
          message: 'Discovery keyword: "$kw"',
          child: Chip(
            label: Text(kw),
            visualDensity: VisualDensity.compact,
            backgroundColor: skimColors.elevatedBg,
            side: BorderSide(color: skimColors.border),
          ),
        ),
      for (final cat in area.arxivCategories)
        Tooltip(
          message: 'arXiv subject category: $cat',
          child: Chip(
            avatar: Icon(Icons.tag, size: 13, color: skimColors.info),
            label: Text(
              cat,
              style: const TextStyle(
                fontFamily: SkimTheme.monoFontFamily,
                fontSize: 12,
              ),
            ),
            visualDensity: VisualDensity.compact,
            backgroundColor: skimColors.info.withValues(alpha: 0.06),
            side: BorderSide(color: skimColors.info.withValues(alpha: 0.28)),
          ),
        ),
      for (final cat in area.biorxivCategories)
        Tooltip(
          message: 'bioRxiv subject category: $cat',
          child: Chip(
            avatar: Icon(
              Icons.biotech_outlined,
              size: 13,
              color: skimColors.info,
            ),
            label: Text(cat),
            visualDensity: VisualDensity.compact,
            backgroundColor: skimColors.info.withValues(alpha: 0.06),
            side: BorderSide(color: skimColors.info.withValues(alpha: 0.28)),
          ),
        ),
      for (final ex in area.excludeTerms)
        Tooltip(
          message:
              'Negative Boundary filter term: "$ex"\nFilters out matching papers during discovery to prevent scope drift.',
          child: Chip(
            avatar: Icon(
              Icons.block,
              size: 13,
              color: skimColors.exclude,
            ),
            label: Text(
              ex,
              style: TextStyle(color: skimColors.exclude),
            ),
            visualDensity: VisualDensity.compact,
            backgroundColor: skimColors.exclude.withValues(alpha: 0.08),
            side: BorderSide(color: skimColors.exclude.withValues(alpha: 0.42)),
          ),
        ),
    ];
    final hasOverflowTags = tagChips.length > _kDefaultMaxVisibleTags;
    final visibleTagChips = hasOverflowTags && !_tagsExpanded
        ? tagChips.take(_kDefaultMaxVisibleTags).toList()
        : tagChips;
    final hiddenTagCount = tagChips.length - _kDefaultMaxVisibleTags;

    final scanButtonLabel = isScanning
        ? 'Triggering...'
        : isScanRunning
            ? 'Scanning...'
            : isAnalyzeRunning
                ? 'Analyzing...'
                : 'Scan now';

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
                          if (action == 'set_active') widget.onSetActive();
                          if (action == 'triage') widget.onOpenTriage();
                          if (action == 'analyze_queued') {
                            widget.onAnalyzeOnly();
                          }
                          if (action == 'suggest_refinements') {
                            widget.onOpenSuggestions();
                          }
                          if (action == 'edit') widget.onEdit();
                          if (action == 'delete') widget.onDelete();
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
                          PopupMenuItem<String>(
                            value: 'analyze_queued',
                            enabled: !isBusy,
                            child: const ListTile(
                              leading: Icon(Icons.auto_awesome_outlined),
                              title: Text('Analyze queued'),
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                          const PopupMenuItem<String>(
                            value: 'suggest_refinements',
                            child: ListTile(
                              leading: Icon(Icons.auto_fix_high_outlined),
                              title: Text('Suggest refinements'),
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
                      if (autoDeclineThreshold != null)
                        StatusPill(
                          label:
                              'Auto-decline < ${(autoDeclineThreshold * 100).round()}%',
                          color: skimColors.defer,
                          icon: Icons.filter_alt_outlined,
                          compact: true,
                          tabularFigures: true,
                        ),
                      ...visibleTagChips,
                      if (hasOverflowTags)
                        ActionChip(
                          label: Text(
                            _tagsExpanded
                                ? 'Show less'
                                : '+$hiddenTagCount more',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          visualDensity: VisualDensity.compact,
                          side: BorderSide(
                            color: scheme.primary.withValues(alpha: 0.35),
                          ),
                          backgroundColor:
                              scheme.primary.withValues(alpha: 0.06),
                          onPressed: () {
                            setState(() => _tagsExpanded = !_tagsExpanded);
                          },
                        ),
                    ],
                  ),
                  if (activeJob != null) ...<Widget>[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: (activeJob.isCompleted
                                ? skimColors.include
                                : skimColors.info)
                            .withValues(alpha: 0.09),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: (activeJob.isCompleted
                                  ? skimColors.include
                                  : skimColors.info)
                              .withValues(alpha: 0.32),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (activeJob.isRunning)
                            SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: skimColors.info,
                              ),
                            )
                          else
                            Icon(
                              Icons.check_circle_outline_rounded,
                              size: 15,
                              color: skimColors.include,
                            ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              activeJob.isCompleted
                                  ? (activeJob.completionSummary ??
                                      '${activeJob.label} complete')
                                  : activeJob.label,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: activeJob.isCompleted
                                    ? skimColors.include
                                    : skimColors.info,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (pendingSuggestion != null) ...<Widget>[
                    const SizedBox(height: 12),
                    _PendingSuggestionBanner(
                      suggestion: pendingSuggestion,
                      isDismissing: isDismissingSuggestion,
                      onReview: widget.onOpenSuggestions,
                      onReject: widget.onDismissSuggestion,
                    ),
                  ],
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
                              const SizedBox(width: 2),
                              Transform.scale(
                                scale: 0.85,
                                child: Switch(
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  value: area.scanEnabled,
                                  onChanged: widget.onToggleScan,
                                ),
                              ),
                            ],
                          ),
                          FilledButton.tonalIcon(
                            onPressed: isBusy ? null : widget.onScanNow,
                            icon: isBusy
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.radar_outlined, size: 18),
                            label: Text(scanButtonLabel),
                          ),
                          if (isActive)
                            OutlinedButton.icon(
                              onPressed: widget.onOpenTriage,
                              style: OutlinedButton.styleFrom(
                                foregroundColor: scheme.primary,
                                side: BorderSide(
                                  color:
                                      scheme.primary.withValues(alpha: 0.48),
                                ),
                              ),
                              icon: const Icon(Icons.style_outlined, size: 17),
                              label: const Text('Open triage'),
                            )
                          else
                            OutlinedButton.icon(
                              onPressed: widget.onSetActive,
                              icon: const Icon(
                                Icons.check_circle_outline_rounded,
                                size: 17,
                              ),
                              label: const Text('Set active'),
                            ),
                          Tooltip(
                            message: CorpusTier.coreAnchor.tooltipMessage,
                            child: TextButton.icon(
                              onPressed: widget.onAddSeed,
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                              ),
                              icon: const Icon(
                                Icons.bookmark_add_outlined,
                                size: 17,
                              ),
                              label: const Text('Add core anchor'),
                            ),
                          ),
                          TextButton.icon(
                            onPressed: widget.onEditQuestions,
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            icon: const Icon(Icons.quiz_outlined, size: 17),
                            label: const Text('Questions'),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  _SeedPapersSection(areaId: area.id),
                  _NegativeBoundaryPapersSection(areaId: area.id),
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

class _PendingSuggestionBanner extends StatelessWidget {
  const _PendingSuggestionBanner({
    required this.suggestion,
    required this.isDismissing,
    required this.onReview,
    required this.onReject,
  });

  final AreaRefinementSuggestion suggestion;
  final bool isDismissing;
  final VoidCallback onReview;
  final VoidCallback onReject;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final accentColor = switch (suggestion.source) {
      'initial_scan' => skimColors.info,
      'feedback_loop' => skimColors.defer,
      _ => scheme.primary,
    };
    final rationaleText = suggestion.rationale.trim().isNotEmpty
        ? suggestion.rationale.trim()
        : 'Review proposed updates to scope description, keywords, and search queries.';

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: accentColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accentColor.withValues(alpha: 0.34)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Icon(
                Icons.auto_fix_high_outlined,
                size: 17,
                color: accentColor,
              ),
              Text(
                'Suggested updates ready',
                style: theme.textTheme.titleSmall?.copyWith(
                  color: theme.colorScheme.onSurface,
                ),
              ),
              StatusPill(
                label: suggestion.sourceLabel,
                color: accentColor,
                compact: true,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            rationaleText,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: skimColors.subtleText,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              FilledButton.tonalIcon(
                onPressed: isDismissing ? null : onReview,
                icon: const Icon(Icons.rate_review_outlined, size: 17),
                label: const Text('Review & edit'),
              ),
              TextButton(
                onPressed: isDismissing ? null : onReject,
                style: TextButton.styleFrom(
                  foregroundColor: skimColors.exclude,
                ),
                child: isDismissing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Reject'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

const String _kCustomModelSentinel = '__custom__';

bool _isPresetModelId(String id) {
  for (final option in kPresetGeminiModels) {
    if (option.id == id) return true;
  }
  return false;
}

class _ScanOptionsResult {
  const _ScanOptionsResult({
    required this.mode,
    required this.lookbackDays,
    required this.maxCandidates,
    this.autoDeclineThreshold,
    this.modelOverride,
  });

  final String mode;
  final int lookbackDays;
  final int maxCandidates;
  final double? autoDeclineThreshold;
  final String? modelOverride;
}

class _ScanOptionsDialog extends ConsumerStatefulWidget {
  const _ScanOptionsDialog({
    required this.areaName,
    required this.initialLookbackDays,
    this.initialAutoDeclineThreshold,
    this.initialMode = 'run-daily',
  });

  final String areaName;
  final int initialLookbackDays;
  final double? initialAutoDeclineThreshold;
  final String initialMode;

  @override
  ConsumerState<_ScanOptionsDialog> createState() => _ScanOptionsDialogState();
}

class _ScanOptionsDialogState extends ConsumerState<_ScanOptionsDialog> {
  static const List<(String, int)> _lookbackPresets = <(String, int)>[
    ('7d', 7),
    ('14d', 14),
    ('30d', 30),
    ('1 yr', 365),
    ('3 yrs', 1095),
    ('5 yrs', 1825),
    ('10 yrs', 3650),
  ];
  static const List<int> _maxCandidateOptions = <int>[25, 50, 100];

  late int _lookbackDays;
  late bool _useCustomYears;
  late final TextEditingController _customYearsController;
  final TextEditingController _customModelController = TextEditingController();
  int _maxCandidates = 25;
  late String _mode;
  late bool _autoDeclineEnabled;
  late double _autoDeclineThreshold;
  String? _selectedModel;
  bool _modelTouched = false;
  String _syncedCustomDefault = '';

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    _lookbackDays = widget.initialLookbackDays;
    final matchesPreset = _lookbackPresets.any(
      ((String, int) preset) => preset.$2 == widget.initialLookbackDays,
    );
    _useCustomYears = !matchesPreset &&
        widget.initialLookbackDays >= 365 &&
        widget.initialLookbackDays % 365 == 0;
    _customYearsController = TextEditingController(
      text: _useCustomYears ? '${widget.initialLookbackDays ~/ 365}' : '',
    );
    _maxCandidates = _lookbackDays >= 365 ? 100 : 25;
    final savedThreshold = widget.initialAutoDeclineThreshold;
    _autoDeclineEnabled = savedThreshold != null;
    _autoDeclineThreshold = (savedThreshold ?? 0.55).clamp(0.20, 0.90);
  }

  @override
  void dispose() {
    _customYearsController.dispose();
    _customModelController.dispose();
    super.dispose();
  }

  String? _customModelValidationError(String activeSelection) {
    if (_mode == 'scan' || activeSelection != _kCustomModelSentinel) {
      return null;
    }
    final trimmed = _customModelController.text.trim();
    if (trimmed.isEmpty) {
      return 'Enter a Gemini model ID (e.g. gemini-4-carbon or gemini-4-neon).';
    }
    if (!kGeminiModelIdRegex.hasMatch(trimmed)) {
      return 'Use 3-80 chars: letters, digits, ".", "_", or "-".';
    }
    return null;
  }

  int? get _parsedCustomYears {
    final raw = _customYearsController.text.trim();
    if (raw.isEmpty) return null;
    final years = int.tryParse(raw);
    if (years == null || years < 1 || years > 100) return null;
    return years;
  }

  int? get _effectiveLookbackDays {
    if (_useCustomYears) {
      final years = _parsedCustomYears;
      return years != null ? years * 365 : null;
    }
    return _lookbackDays;
  }

  void _selectPresetLookback(int days) {
    final previousDays = _effectiveLookbackDays ?? _lookbackDays;
    setState(() {
      _useCustomYears = false;
      _lookbackDays = days;
      if (previousDays < 365 && days >= 365) {
        _maxCandidates = 100;
      } else if (previousDays > 30 && days <= 30) {
        _maxCandidates = 25;
      }
    });
  }

  void _selectCustomYears() {
    final previousDays = _effectiveLookbackDays ?? _lookbackDays;
    setState(() {
      _useCustomYears = true;
      final years = _parsedCustomYears;
      if (years != null) {
        final nextDays = years * 365;
        if (previousDays < 365 && nextDays >= 365) {
          _maxCandidates = 100;
        }
        _lookbackDays = nextDays;
      }
    });
  }

  void _submit(String activeModelSelection) {
    final isAnalyzeOnly = _mode == 'analyze';
    final effectiveDays =
        isAnalyzeOnly ? widget.initialLookbackDays : _effectiveLookbackDays;
    if (effectiveDays == null) return;
    if (_customModelValidationError(activeModelSelection) != null) return;
    final double? thresholdParam;
    if (_autoDeclineEnabled) {
      thresholdParam = double.parse(_autoDeclineThreshold.toStringAsFixed(2));
    } else if (widget.initialAutoDeclineThreshold != null) {
      thresholdParam = 0.0;
    } else {
      thresholdParam = null;
    }
    String? modelOverride;
    if (_mode != 'scan') {
      final rawModel = activeModelSelection == _kCustomModelSentinel
          ? _customModelController.text.trim()
          : activeModelSelection.trim();
      modelOverride = rawModel.isEmpty ? null : rawModel;
    }
    Navigator.of(context).pop(
      _ScanOptionsResult(
        mode: _mode,
        lookbackDays: effectiveDays,
        maxCandidates: _maxCandidates,
        autoDeclineThreshold: thresholdParam,
        modelOverride: modelOverride,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final settingsAsync = ref.watch(userLlmSettingsProvider);
    final settings = settingsAsync.valueOrNull ?? UserLlmSettings.empty();
    final defaultAnalysisModel =
        settings.modelForSlot('analysis', fallback: kDefaultFastModel);
    final defaultModelSelection = _isPresetModelId(defaultAnalysisModel)
        ? defaultAnalysisModel
        : _kCustomModelSentinel;
    if (!_modelTouched && _syncedCustomDefault != defaultAnalysisModel) {
      _syncedCustomDefault = defaultAnalysisModel;
      _customModelController.text =
          _isPresetModelId(defaultAnalysisModel) ? '' : defaultAnalysisModel;
    }
    final activeModelSelection = _modelTouched
        ? (_selectedModel ?? defaultModelSelection)
        : defaultModelSelection;
    final isCustomModel = activeModelSelection == _kCustomModelSentinel;
    final customModelError = _customModelValidationError(activeModelSelection);
    final effectiveModelId = isCustomModel
        ? _customModelController.text.trim()
        : activeModelSelection;

    final isAnalyzeOnly = _mode == 'analyze';
    final includesAnalysis = _mode == 'analyze' || _mode == 'run-daily';
    final customYears = _parsedCustomYears;
    final effectiveLookbackDays = _effectiveLookbackDays;
    final hasCustomError = !isAnalyzeOnly &&
        _useCustomYears &&
        _customYearsController.text.trim().isNotEmpty &&
        customYears == null;
    final canSubmit =
        (isAnalyzeOnly || effectiveLookbackDays != null) &&
        customModelError == null;

    return AlertDialog(
      title: Row(
        children: <Widget>[
          Icon(
            isAnalyzeOnly
                ? Icons.auto_awesome_outlined
                : Icons.radar_outlined,
            size: 22,
            color: scheme.primary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              isAnalyzeOnly
                  ? 'Analyze "${widget.areaName}"'
                  : 'Scan "${widget.areaName}"',
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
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
                    ChoiceChip(
                      label: const Text('Analyze only'),
                      selected: _mode == 'analyze',
                      onSelected: (bool _) => setState(() => _mode = 'analyze'),
                    ),
                  ],
                ),
                if (!isAnalyzeOnly) ...<Widget>[
                  const SizedBox(height: 16),
                  Text('Lookback window', style: theme.textTheme.labelLarge),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      for (final preset in _lookbackPresets)
                        ChoiceChip(
                          label: Text(
                            preset.$1,
                            style: const TextStyle(
                              fontFeatures: <FontFeature>[
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          selected:
                              !_useCustomYears && _lookbackDays == preset.$2,
                          onSelected: (bool _) =>
                              _selectPresetLookback(preset.$2),
                        ),
                      ChoiceChip(
                        label: const Text('Custom yrs'),
                        selected: _useCustomYears,
                        onSelected: (bool _) => _selectCustomYears(),
                      ),
                    ],
                  ),
                  if (_useCustomYears) ...<Widget>[
                    const SizedBox(height: 10),
                    TextField(
                      controller: _customYearsController,
                      keyboardType: TextInputType.number,
                      inputFormatters: <TextInputFormatter>[
                        FilteringTextInputFormatter.digitsOnly,
                      ],
                      decoration: InputDecoration(
                        labelText: 'Years (1–100)',
                        hintText: 'e.g. 2',
                        isDense: true,
                        helperText: customYears != null
                            ? '${customYears * 365} days'
                            : 'Enter a whole number of years (1–100).',
                        errorText: hasCustomError
                            ? 'Enter a whole number between 1 and 100.'
                            : null,
                      ),
                      onChanged: (String _) {
                        final previousDays = _lookbackDays;
                        final years = _parsedCustomYears;
                        setState(() {
                          if (years != null) {
                            final nextDays = years * 365;
                            if (previousDays < 365 && nextDays >= 365) {
                              _maxCandidates = 100;
                            }
                            _lookbackDays = nextDays;
                          }
                        });
                      },
                    ),
                  ],
                  const SizedBox(height: 16),
                  Text('Max new papers', style: theme.textTheme.labelLarge),
                  const SizedBox(height: 2),
                  Text(
                    'New unseen papers evaluated per scan (after dedup)',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: skimColors.subtleText,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      for (final count in _maxCandidateOptions)
                        ChoiceChip(
                          label: Text(
                            '$count',
                            style: const TextStyle(
                              fontFeatures: <FontFeature>[
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          selected: _maxCandidates == count,
                          onSelected: (bool _) =>
                              setState(() => _maxCandidates = count),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              'Auto-decline low-match papers',
                              style: theme.textTheme.labelLarge,
                            ),
                            if (!_autoDeclineEnabled &&
                                widget.initialAutoDeclineThreshold != null)
                              Text(
                                'Area default disabled for this run.',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: skimColors.subtleText,
                                ),
                              ),
                          ],
                        ),
                      ),
                      Switch(
                        value: _autoDeclineEnabled,
                        onChanged: (bool value) =>
                            setState(() => _autoDeclineEnabled = value),
                      ),
                    ],
                  ),
                  if (_autoDeclineEnabled)
                    Row(
                      children: <Widget>[
                        Text(
                          'Below ${(_autoDeclineThreshold * 100).round()}%',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            fontFeatures: const <FontFeature>[
                              FontFeature.tabularFigures(),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Slider(
                            value: _autoDeclineThreshold,
                            min: 0.20,
                            max: 0.90,
                            divisions: 14,
                            label: '${(_autoDeclineThreshold * 100).round()}%',
                            onChanged: (double value) =>
                                setState(() => _autoDeclineThreshold = value),
                          ),
                        ),
                      ],
                    ),
                ],
                if (includesAnalysis) ...<Widget>[
                  const SizedBox(height: 16),
                  Text('Analysis model', style: theme.textTheme.labelLarge),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    value: activeModelSelection,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Gemini model',
                    ),
                    items: <DropdownMenuItem<String>>[
                      for (final option in kPresetGeminiModels)
                        DropdownMenuItem<String>(
                          value: option.id,
                          child: Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  option.label,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                option.tier,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: skimColors.subtleText,
                                ),
                              ),
                            ],
                          ),
                        ),
                      const DropdownMenuItem<String>(
                        value: _kCustomModelSentinel,
                        child: Text('Custom model ID...'),
                      ),
                    ],
                    onChanged: (String? value) {
                      if (value == null) return;
                      setState(() {
                        _modelTouched = true;
                        _selectedModel = value;
                        if (value == _kCustomModelSentinel &&
                            _customModelController.text.trim().isEmpty) {
                          _customModelController.text =
                              _isPresetModelId(defaultAnalysisModel)
                                  ? kRecommendedAdvancedModel
                                  : defaultAnalysisModel;
                        }
                      });
                    },
                  ),
                  if (isCustomModel) ...<Widget>[
                    const SizedBox(height: 10),
                    TextField(
                      controller: _customModelController,
                      style: const TextStyle(
                        fontFamily: SkimTheme.monoFontFamily,
                      ),
                      decoration: InputDecoration(
                        labelText: 'Custom Gemini model ID',
                        hintText: 'e.g. gemini-4-carbon or gemini-4-neon',
                        errorText: customModelError,
                      ),
                      onChanged: (String _) {
                        setState(() {
                          if (!_modelTouched) {
                            _modelTouched = true;
                            _selectedModel = _kCustomModelSentinel;
                          }
                        });
                      },
                    ),
                  ],
                  if (effectiveModelId != kRecommendedAdvancedModel ||
                      effectiveModelId != kRecommendedNeonModel) ...<Widget>[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: <Widget>[
                        if (effectiveModelId != kRecommendedAdvancedModel)
                          TextButton.icon(
                            onPressed: () {
                              setState(() {
                                _modelTouched = true;
                                _selectedModel = kRecommendedAdvancedModel;
                              });
                            },
                            icon: const Icon(Icons.bolt_outlined, size: 16),
                            label: const Text('Use Gemini 4 Carbon'),
                          ),
                        if (effectiveModelId != kRecommendedNeonModel)
                          TextButton.icon(
                            onPressed: () {
                              setState(() {
                                _modelTouched = true;
                                _selectedModel = kRecommendedNeonModel;
                              });
                            },
                            icon: const Icon(
                              Icons.auto_awesome_outlined,
                              size: 16,
                            ),
                            label: const Text('Use Gemini 4 Neon'),
                          ),
                      ],
                    ),
                  ],
                  TextButton.icon(
                    onPressed: () => LlmSettingsScreen.open(context),
                    icon: const Icon(Icons.tune_outlined, size: 17),
                    label: const Text('Edit prompts & default models'),
                  ),
                ],
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: skimColors.elevatedBg.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: skimColors.border),
                  ),
                  child: Text(
                    isAnalyzeOnly
                        ? 'Runs deep analysis and extraction Q&A backfill only '
                            '(skips discovery scanning and synthesis).'
                        : 'Dispatches daily-scan.yml via GitHub Actions. '
                            'Historical scans (30+ days) rank most-relevant papers first '
                            'and skip papers already seen.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: skimColors.subtleText,
                    ),
                  ),
                ),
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
          onPressed: canSubmit ? () => _submit(activeModelSelection) : null,
          icon: Icon(
            isAnalyzeOnly
                ? Icons.auto_awesome_outlined
                : Icons.radar_outlined,
            size: 18,
          ),
          label: Text(isAnalyzeOnly ? 'Run analysis' : 'Run scan'),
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
        title: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            Text('Core anchor papers', style: theme.textTheme.titleSmall),
            const CorpusTierBadge(
              tier: CorpusTier.coreAnchor,
              compact: true,
              labelOverride: 'Tier 1 · Defining',
            ),
          ],
        ),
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
                'Could not load Core Anchor papers: $error',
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
              'No Core Anchor papers yet. Use "Add core anchor" with a DOI or arXiv ID to define the Tier 1 intellectual base.',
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
                : 'Untitled Core Anchor paper';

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

class _NegativeBoundaryPapersSection extends StatefulWidget {
  const _NegativeBoundaryPapersSection({required this.areaId});

  final String areaId;

  @override
  State<_NegativeBoundaryPapersSection> createState() =>
      _NegativeBoundaryPapersSectionState();
}

class _NegativeBoundaryPapersSectionState
    extends State<_NegativeBoundaryPapersSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    return Theme(
      data: theme.copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 8),
        leading: Icon(
          Icons.block_rounded,
          size: 20,
          color: skimColors.exclude,
        ),
        title: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            Text('Excluded works', style: theme.textTheme.titleSmall),
            const CorpusTierBadge(
              tier: CorpusTier.negativeBoundary,
              compact: true,
            ),
          ],
        ),
        onExpansionChanged: (bool expanded) =>
            setState(() => _expanded = expanded),
        children: <Widget>[
          if (_expanded) _NegativeBoundaryPapersBody(areaId: widget.areaId),
        ],
      ),
    );
  }
}

class _NegativeBoundaryPapersBody extends ConsumerWidget {
  const _NegativeBoundaryPapersBody({required this.areaId});

  final String areaId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final excludedAsync = ref.watch(excludedPapersProvider(areaId));
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);

    return excludedAsync.when(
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
                'Could not load excluded works: $error',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: skimColors.exclude,
                ),
              ),
            ),
            TextButton(
              onPressed: () => ref.invalidate(excludedPapersProvider(areaId)),
              child: const Text('Retry'),
            ),
          ],
        ),
      ),
      data: (List<AreaCandidate> excluded) {
        if (excluded.isEmpty) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              'No manually excluded works yet. Rejected triage candidates act as Negative Boundaries to prevent scope drift.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: skimColors.subtleText,
              ),
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (final candidate in excluded)
              _NegativeBoundaryPaperTile(
                areaId: areaId,
                candidate: candidate,
              ),
          ],
        );
      },
    );
  }
}

class _NegativeBoundaryPaperTile extends ConsumerStatefulWidget {
  const _NegativeBoundaryPaperTile({
    required this.areaId,
    required this.candidate,
  });

  final String areaId;
  final AreaCandidate candidate;

  @override
  ConsumerState<_NegativeBoundaryPaperTile> createState() =>
      _NegativeBoundaryPaperTileState();
}

class _NegativeBoundaryPaperTileState
    extends ConsumerState<_NegativeBoundaryPaperTile> {
  bool _restoring = false;

  Uri? _resolveUrl(Work? work) {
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

  Future<void> _restoreToTriage() async {
    if (_restoring) return;
    setState(() => _restoring = true);
    try {
      await ref.read(skimRepositoryProvider).updateCandidateDecision(
            candidateId: widget.candidate.id,
            decision: CandidateDecision.pending,
          );
      ref.invalidate(excludedPapersProvider(widget.areaId));
      ref.invalidate(triageCandidatesProvider(widget.areaId));
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('Returned work to triage queue.'),
            duration: Duration(seconds: 2),
          ),
        );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not return work to triage: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _restoring = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final work = widget.candidate.work;
    final doi = work?.doi?.trim();
    final arxivId = work?.arxivId?.trim();
    final title = work?.title;
    final displayTitle = (title != null && title.trim().isNotEmpty)
        ? title.trim()
        : (doi != null && doi.isNotEmpty)
            ? doi
            : (arxivId != null && arxivId.isNotEmpty)
                ? 'arXiv:$arxivId'
                : 'Untitled excluded work';
    final reason = widget.candidate.excludeReason?.trim();
    final externalUrl = _resolveUrl(work);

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
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      const CorpusTierBadge(
                        tier: CorpusTier.negativeBoundary,
                        compact: true,
                      ),
                      if (reason != null && reason.isNotEmpty)
                        StatusPill(
                          label: reason,
                          color: skimColors.exclude,
                          compact: true,
                          tooltip:
                              'Rejection rationale recorded during manual curation',
                        ),
                    ],
                  ),
                  const SizedBox(height: 5),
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
            IconButton(
              tooltip: 'Return to triage queue',
              visualDensity: VisualDensity.compact,
              iconSize: 18,
              onPressed: _restoring ? null : _restoreToTriage,
              icon: _restoring
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      Icons.restore_rounded,
                      color: skimColors.subtleText,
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
    final lookbackDays = run.lookbackDays;
    final lookbackLabel = lookbackDays != null
        ? (lookbackDays >= 365 && lookbackDays % 365 == 0
            ? '${lookbackDays ~/ 365}y'
            : '${lookbackDays}d')
        : null;
    final autoDeclined = run.autoDeclinedCount;
    final countsText =
        '${run.candidatesFound} new · +${run.candidatesAdded} triage'
        '${autoDeclined > 0 ? ' · $autoDeclined auto-declined' : ''}';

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
                if (lookbackLabel != null)
                  StatusPill(
                    label: lookbackLabel,
                    color: skimColors.neutral,
                    compact: true,
                    tabularFigures: true,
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
                  countsText,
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

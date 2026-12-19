import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../widgets/area_editor_dialog.dart';

class AreasScreen extends ConsumerStatefulWidget {
  const AreasScreen({super.key});

  @override
  ConsumerState<AreasScreen> createState() => _AreasScreenState();
}

class _AreasScreenState extends ConsumerState<AreasScreen> {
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
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not create area: $e')),
      );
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
                              onSelect: () async {
                                await ref
                                    .read(selectedAreaIdProvider.notifier)
                                    .select(area.id);
                                ref.read(activeTabIndexProvider.notifier).state =
                                    0;
                              },
                              onEdit: () => _editArea(area),
                              onDelete: () => _confirmDeleteArea(area),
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
    required this.onSelect,
    required this.onEdit,
    required this.onDelete,
    required this.onToggleScan,
  });

  final ScientificArea area;
  final bool isActive;
  final VoidCallback onSelect;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final ValueChanged<bool> onToggleScan;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final lastScanned = area.lastScannedAt != null
        ? DateFormat.yMMMd().add_Hm().format(area.lastScannedAt!.toLocal())
        : 'Never scanned';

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
            if (area.keywords.isNotEmpty ||
                area.excludeTerms.isNotEmpty ||
                area.arxivCategories.isNotEmpty) ...<Widget>[
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: <Widget>[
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
                  for (final ex in area.excludeTerms)
                    Chip(
                      avatar: const Icon(Icons.block, size: 13),
                      label: Text(ex),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
            ],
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
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const Text('Daily scan'),
                    const SizedBox(width: 4),
                    Switch(
                      value: area.scanEnabled,
                      onChanged: onToggleScan,
                    ),
                    const SizedBox(width: 8),
                    TextButton.icon(
                      onPressed: onSelect,
                      icon: const Icon(Icons.layers_outlined, size: 18),
                      label: const Text('Open triage'),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

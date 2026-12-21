import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/llm_defaults.dart';
import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';

const String _kCustomModelSentinel = '__custom__';
const List<String> _kPromptGroups = <String>[
  'All',
  'Discovery',
  'Paper Analysis',
  'Synthesis & Frontier',
  'Chat',
];

bool _isPresetModelId(String id) {
  for (final option in kPresetGeminiModels) {
    if (option.id == id) return true;
  }
  return false;
}

class LlmSettingsScreen extends ConsumerStatefulWidget {
  const LlmSettingsScreen({
    super.key,
    this.initialTabIndex = 0,
  });

  final int initialTabIndex;

  static Future<void> open(BuildContext context, {String? initialSection}) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext ctx) => LlmSettingsScreen(
          initialTabIndex: initialSection == 'prompts' ? 1 : 0,
        ),
      ),
    );
  }

  @override
  ConsumerState<LlmSettingsScreen> createState() => _LlmSettingsScreenState();
}

class _LlmSettingsScreenState extends ConsumerState<LlmSettingsScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final Map<String, TextEditingController> _customModelControllers =
      <String, TextEditingController>{};
  final Map<String, TextEditingController> _promptControllers =
      <String, TextEditingController>{};
  final Map<String, String> _slotSelection = <String, String>{};
  final Set<String> _expandedPromptKeys = <String>{};

  Map<String, String> _baselineModels = const <String, String>{};
  Map<String, String> _baselinePrompts = const <String, String>{};

  String _selectedGroup = 'All';
  bool _hydrated = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, 1),
    );
    for (final slot in kLlmModelSlots) {
      _slotSelection[slot.key] = slot.defaultModel;
      _customModelControllers[slot.key] = TextEditingController();
    }
    for (final template in kLlmPromptTemplates) {
      _promptControllers[template.key] =
          TextEditingController(text: template.defaultText);
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    for (final controller in _customModelControllers.values) {
      controller.dispose();
    }
    for (final controller in _promptControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _hydrateFromSettings(UserLlmSettings settings) {
    final nextBaselineModels = <String, String>{};
    for (final slot in kLlmModelSlots) {
      final raw = settings.models[slot.key]?.trim() ?? '';
      if (raw.isNotEmpty) {
        nextBaselineModels[slot.key] = raw;
      }
      final effective = raw.isNotEmpty ? raw : slot.defaultModel;
      if (_isPresetModelId(effective)) {
        _slotSelection[slot.key] = effective;
        _customModelControllers[slot.key]?.text = '';
      } else {
        _slotSelection[slot.key] = _kCustomModelSentinel;
        _customModelControllers[slot.key]?.text = effective;
      }
    }

    final nextBaselinePrompts = <String, String>{};
    _expandedPromptKeys.clear();
    for (final template in kLlmPromptTemplates) {
      final override = settings.customPromptFor(template.key);
      if (override != null && override != template.defaultText.trim()) {
        nextBaselinePrompts[template.key] = override;
        _promptControllers[template.key]?.text = override;
        _expandedPromptKeys.add(template.key);
      } else {
        _promptControllers[template.key]?.text = template.defaultText;
      }
    }
    if (_expandedPromptKeys.isEmpty && kLlmPromptTemplates.isNotEmpty) {
      _expandedPromptKeys.add(kLlmPromptTemplates.first.key);
    }

    _baselineModels = nextBaselineModels;
    _baselinePrompts = nextBaselinePrompts;
    _hydrated = true;
  }

  String _resolvedModelForSlot(LlmModelSlotMeta slot) {
    final selected = _slotSelection[slot.key] ?? slot.defaultModel;
    if (selected == _kCustomModelSentinel) {
      return _customModelControllers[slot.key]?.text.trim() ?? '';
    }
    return selected.trim();
  }

  String? _modelErrorForSlot(LlmModelSlotMeta slot) {
    final selected = _slotSelection[slot.key] ?? slot.defaultModel;
    if (selected != _kCustomModelSentinel) return null;
    final custom = _customModelControllers[slot.key]?.text.trim() ?? '';
    if (custom.isEmpty) {
      return 'Enter a Gemini model ID (e.g. gemini-3.1-pro-preview).';
    }
    if (!kGeminiModelIdRegex.hasMatch(custom)) {
      return 'Use 3-80 chars: letters, digits, ".", "_", or "-".';
    }
    return null;
  }

  bool _hasValidationErrors() {
    for (final slot in kLlmModelSlots) {
      if (_modelErrorForSlot(slot) != null) return true;
    }
    return false;
  }

  Map<String, String> _buildModelsPayload() {
    final out = <String, String>{};
    for (final slot in kLlmModelSlots) {
      final model = _resolvedModelForSlot(slot);
      if (model.isNotEmpty && model != slot.defaultModel) {
        out[slot.key] = model;
      }
    }
    return out;
  }

  Map<String, String> _buildPromptsPayload() {
    final out = <String, String>{};
    for (final template in kLlmPromptTemplates) {
      final current = _promptControllers[template.key]?.text.trim() ?? '';
      if (current.isNotEmpty && current != template.defaultText.trim()) {
        out[template.key] = current;
      }
    }
    return out;
  }

  bool _isPromptCustomized(LlmPromptTemplateMeta template) {
    final current = _promptControllers[template.key]?.text.trim() ?? '';
    return current.isNotEmpty && current != template.defaultText.trim();
  }

  int _countUnsavedChanges() {
    var count = 0;
    final draftModels = _buildModelsPayload();
    for (final slot in kLlmModelSlots) {
      final before = _baselineModels[slot.key] ?? '';
      final normalizedBefore = before == slot.defaultModel ? '' : before;
      final after = draftModels[slot.key] ?? '';
      if (normalizedBefore != after) count++;
    }

    final draftPrompts = _buildPromptsPayload();
    for (final template in kLlmPromptTemplates) {
      final before = _baselinePrompts[template.key] ?? '';
      final normalizedBefore =
          before == template.defaultText.trim() ? '' : before;
      final after = draftPrompts[template.key] ?? '';
      if (normalizedBefore != after) count++;
    }
    return count;
  }

  void _resetPrompt(LlmPromptTemplateMeta template) {
    setState(() {
      _promptControllers[template.key]?.text = template.defaultText;
    });
  }

  void _resetAllPrompts() {
    setState(() {
      for (final template in kLlmPromptTemplates) {
        _promptControllers[template.key]?.text = template.defaultText;
      }
    });
  }

  void _resetSlotToDefault(LlmModelSlotMeta slot) {
    setState(() {
      _slotSelection[slot.key] = slot.defaultModel;
      _customModelControllers[slot.key]?.text = '';
    });
  }

  Future<void> _saveSettings() async {
    if (_saving || _hasValidationErrors()) return;
    final modelsPayload = _buildModelsPayload();
    final promptsPayload = _buildPromptsPayload();

    setState(() => _saving = true);
    try {
      final saved =
          await ref.read(skimRepositoryProvider).saveUserLlmSettings(
                models: modelsPayload,
                prompts: promptsPayload,
              );
      if (!mounted) return;
      ref.invalidate(userLlmSettingsProvider);
      setState(() {
        _saving = false;
        _hydrateFromSettings(saved);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('LLM settings saved.')),
      );
    } catch (err) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to save settings: $err')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final settingsAsync = ref.watch(userLlmSettingsProvider);

    if (!_hydrated && settingsAsync.hasValue) {
      final loaded = settingsAsync.value;
      if (loaded != null) {
        _hydrateFromSettings(loaded);
      }
    }

    final unsavedCount = _hydrated ? _countUnsavedChanges() : 0;
    final hasErrors = _hydrated && _hasValidationErrors();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Models & prompts'),
        bottom: TabBar(
          controller: _tabController,
          tabs: const <Tab>[
            Tab(
              icon: Icon(Icons.tune_outlined, size: 18),
              text: 'Models',
            ),
            Tab(
              icon: Icon(Icons.article_outlined, size: 18),
              text: 'Prompts',
            ),
          ],
          labelColor: scheme.primary,
          unselectedLabelColor: skimColors.subtleText,
          indicatorColor: scheme.primary,
        ),
      ),
      body: settingsAsync.when(
        skipLoadingOnReload: _hydrated,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (Object err, StackTrace _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(Icons.error_outline, size: 36, color: scheme.error),
                const SizedBox(height: 12),
                Text(
                  'Could not load LLM settings.',
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 6),
                Text(
                  err.toString(),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: skimColors.subtleText,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: () {
                    setState(() => _hydrated = false);
                    ref.invalidate(userLlmSettingsProvider);
                  },
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
        data: (UserLlmSettings _) => TabBarView(
          controller: _tabController,
          children: <Widget>[
            _buildModelsTab(context),
            _buildPromptsTab(context),
          ],
        ),
      ),
      bottomNavigationBar: _hydrated
          ? _buildStickySaveBar(
              context,
              unsavedCount: unsavedCount,
              hasErrors: hasErrors,
            )
          : null,
    );
  }

  Widget _buildStickySaveBar(
    BuildContext context, {
    required int unsavedCount,
    required bool hasErrors,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    final String statusText;
    final Color statusColor;
    if (hasErrors) {
      statusText = 'Fix invalid custom model ID before saving.';
      statusColor = scheme.error;
    } else if (unsavedCount == 0) {
      statusText = 'All changes saved.';
      statusColor = skimColors.subtleText;
    } else if (unsavedCount == 1) {
      statusText = '1 unsaved change';
      statusColor = scheme.primary;
    } else {
      statusText = '$unsavedCount unsaved changes';
      statusColor = scheme.primary;
    }

    return Container(
      decoration: BoxDecoration(
        color: skimColors.cardBg,
        border: Border(top: BorderSide(color: skimColors.border)),
      ),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: SafeArea(
        top: false,
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 880),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    statusText,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: statusColor,
                      fontWeight: unsavedCount > 0 || hasErrors
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                FilledButton.icon(
                  onPressed: (_saving || hasErrors || unsavedCount == 0)
                      ? null
                      : _saveSettings,
                  icon: _saving
                      ? SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: scheme.onPrimary,
                          ),
                        )
                      : const Icon(Icons.save_outlined, size: 18),
                  label: Text(_saving ? 'Saving...' : 'Save settings'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildModelsTab(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
      children: <Widget>[
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 880),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: scheme.primary.withValues(alpha: 0.24),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(
                        Icons.auto_awesome_outlined,
                        size: 18,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'All stages default to $kDefaultFastModel for low cost and speed. '
                          'For deeper cross-paper synthesis and Frontier questions, '
                          '$kRecommendedAdvancedModel is recommended.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                for (final slot in kLlmModelSlots) ...<Widget>[
                  _buildModelSlotCard(context, slot),
                  const SizedBox(height: 12),
                ],
                Text(
                  'Tip: Choose "Custom model ID..." to target any newly released Gemini model ID.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: skimColors.subtleText,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildModelSlotCard(BuildContext context, LlmModelSlotMeta slot) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    final selected = _slotSelection[slot.key] ?? slot.defaultModel;
    final isCustom = selected == _kCustomModelSentinel;
    final resolvedModel = _resolvedModelForSlot(slot);
    final isNonDefault =
        resolvedModel.isNotEmpty && resolvedModel != slot.defaultModel;
    final customError = _modelErrorForSlot(slot);
    final customController = _customModelControllers[slot.key]!;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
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
                          Text(slot.title, style: theme.textTheme.titleMedium),
                          if (slot.recommendsAdvanced)
                            _StatusPill(
                              label: 'Advanced recommended',
                              color: skimColors.frontier,
                            ),
                          if (isNonDefault)
                            _StatusPill(
                              label: 'Override',
                              color: scheme.primary,
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        slot.subtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: skimColors.subtleText,
                        ),
                      ),
                    ],
                  ),
                ),
                if (isNonDefault)
                  TextButton(
                    onPressed: () => _resetSlotToDefault(slot),
                    child: const Text('Reset'),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              value: _isPresetModelId(selected) || isCustom
                  ? selected
                  : slot.defaultModel,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Model',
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
                  _slotSelection[slot.key] = value;
                  if (value == _kCustomModelSentinel &&
                      customController.text.trim().isEmpty) {
                    customController.text =
                        slot.recommendsAdvanced ? kRecommendedAdvancedModel : '';
                  }
                });
              },
            ),
            if (!isCustom) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                _descriptionForPreset(selected),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: skimColors.subtleText,
                ),
              ),
            ],
            if (isCustom) ...<Widget>[
              const SizedBox(height: 12),
              TextField(
                controller: customController,
                style: const TextStyle(fontFamily: SkimTheme.monoFontFamily),
                decoration: InputDecoration(
                  labelText: 'Custom Gemini model ID',
                  hintText: 'e.g. gemini-4-carbon or gemini-4-neon',
                  errorText: customError,
                ),
                onChanged: (String _) => setState(() {}),
              ),
            ],
            if (slot.recommendsAdvanced &&
                (resolvedModel != kRecommendedAdvancedModel ||
                    resolvedModel != kRecommendedNeonModel)) ...<Widget>[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: <Widget>[
                  if (resolvedModel != kRecommendedAdvancedModel)
                    TextButton.icon(
                      onPressed: () {
                        setState(() {
                          _slotSelection[slot.key] = kRecommendedAdvancedModel;
                          customController.text = '';
                        });
                      },
                      icon: const Icon(Icons.bolt_outlined, size: 16),
                      label: const Text('Use Gemini 4 Carbon'),
                    ),
                  if (resolvedModel != kRecommendedNeonModel)
                    TextButton.icon(
                      onPressed: () {
                        setState(() {
                          _slotSelection[slot.key] = kRecommendedNeonModel;
                          customController.text = '';
                        });
                      },
                      icon: const Icon(Icons.auto_awesome_outlined, size: 16),
                      label: const Text('Use Gemini 4 Neon'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _descriptionForPreset(String modelId) {
    for (final option in kPresetGeminiModels) {
      if (option.id == modelId) return option.description;
    }
    return '';
  }

  Widget _buildPromptsTab(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    final customizedCount = kLlmPromptTemplates
        .where((LlmPromptTemplateMeta t) => _isPromptCustomized(t))
        .length;

    final visibleTemplates = _selectedGroup == 'All'
        ? kLlmPromptTemplates
        : kLlmPromptTemplates
            .where((LlmPromptTemplateMeta t) => t.group == _selectedGroup)
            .toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
      children: <Widget>[
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 880),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: skimColors.elevatedBg,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: skimColors.border),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(
                        Icons.verified_user_outlined,
                        size: 18,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'JSON output schemas and exact work_id grounding guardrails are always appended automatically.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        for (final group in _kPromptGroups)
                          ChoiceChip(
                            label: Text(group),
                            selected: _selectedGroup == group,
                            onSelected: (bool selected) {
                              if (!selected) return;
                              setState(() => _selectedGroup = group);
                            },
                          ),
                      ],
                    ),
                    TextButton.icon(
                      onPressed: customizedCount > 0 ? _resetAllPrompts : null,
                      icon: const Icon(Icons.restart_alt, size: 18),
                      label: Text(
                        customizedCount > 0
                            ? 'Reset all prompts ($customizedCount)'
                            : 'Reset all prompts',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                for (final template in visibleTemplates) ...<Widget>[
                  _buildPromptCard(context, template),
                  const SizedBox(height: 12),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPromptCard(
    BuildContext context,
    LlmPromptTemplateMeta template,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    final isCustomized = _isPromptCustomized(template);
    final isExpanded = _expandedPromptKeys.contains(template.key);
    final controller = _promptControllers[template.key]!;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          InkWell(
            onTap: () {
              setState(() {
                if (isExpanded) {
                  _expandedPromptKeys.remove(template.key);
                } else {
                  _expandedPromptKeys.add(template.key);
                }
              });
            },
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
              child: Row(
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
                              template.title,
                              style: theme.textTheme.titleSmall,
                            ),
                            _StatusPill(
                              label: isCustomized ? 'Customized' : 'Default',
                              color: isCustomized
                                  ? scheme.primary
                                  : skimColors.neutral,
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          template.description,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: skimColors.subtleText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    isExpanded ? Icons.expand_less : Icons.expand_more,
                    color: skimColors.subtleText,
                  ),
                ],
              ),
            ),
          ),
          if (isExpanded) ...<Widget>[
            Divider(height: 1, color: skimColors.border),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          'Key: ${template.key}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontFamily: SkimTheme.monoFontFamily,
                            color: skimColors.subtleText,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      TextButton.icon(
                        onPressed:
                            isCustomized ? () => _resetPrompt(template) : null,
                        icon: const Icon(Icons.undo, size: 16),
                        label: const Text('Reset to default'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: controller,
                    minLines: 4,
                    maxLines: 12,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: SkimTheme.monoFontFamily,
                      color: scheme.onSurface,
                      height: 1.45,
                    ),
                    decoration: const InputDecoration(
                      alignLabelWithHint: true,
                      hintText: 'Enter custom prompt instructions...',
                    ),
                    onChanged: (String _) => setState(() {}),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({
    required this.label,
    required this.color,
  });

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.32)),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
            ),
      ),
    );
  }
}

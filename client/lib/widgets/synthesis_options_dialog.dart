import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/llm_defaults.dart';
import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../screens/llm_settings_screen.dart';
import '../theme/skim_theme.dart';

const String _kCustomModelSentinel = '__custom__';

const List<({String value, String label})> _kSynthesisTargets =
    <({String value, String label})>[
  (value: 'all', label: 'Insights & Frontier'),
  (value: 'insights', label: 'Insights only'),
  (value: 'frontier', label: 'Frontier questions only'),
];

bool _isPresetModelId(String id) {
  for (final option in kPresetGeminiModels) {
    if (option.id == id) return true;
  }
  return false;
}

class SynthesisRunOptions {
  const SynthesisRunOptions({
    required this.target,
    this.modelOverride,
    this.thinkingLevel,
  });

  final String target;
  final String? modelOverride;
  final String? thinkingLevel;
}

class SynthesisOptionsDialog extends ConsumerStatefulWidget {
  const SynthesisOptionsDialog({
    super.key,
    required this.areaName,
    this.initialTarget = 'all',
  });

  final String areaName;
  final String initialTarget;

  static Future<SynthesisRunOptions?> show(
    BuildContext context, {
    required String areaName,
    String initialTarget = 'all',
  }) {
    return showDialog<SynthesisRunOptions>(
      context: context,
      builder: (BuildContext ctx) => SynthesisOptionsDialog(
        areaName: areaName,
        initialTarget: initialTarget,
      ),
    );
  }

  @override
  ConsumerState<SynthesisOptionsDialog> createState() =>
      _SynthesisOptionsDialogState();
}

class _SynthesisOptionsDialogState
    extends ConsumerState<SynthesisOptionsDialog> {
  final TextEditingController _customModelController = TextEditingController();
  late String _target;
  String? _selectedModel;
  bool _modelTouched = false;
  String _syncedCustomDefault = '';
  String? _selectedThinkingLevel;
  bool _thinkingLevelTouched = false;

  @override
  void initState() {
    super.initState();
    final candidate = widget.initialTarget.trim().toLowerCase();
    if (candidate == 'insights' || candidate == 'frontier' || candidate == 'all') {
      _target = candidate;
    } else {
      _target = 'all';
    }
  }

  @override
  void dispose() {
    _customModelController.dispose();
    super.dispose();
  }

  String _slotKeyForTarget() => _target == 'frontier' ? 'frontier' : 'synthesis';

  String _defaultModelForTarget(UserLlmSettings settings) {
    return settings.modelForSlot(
      _slotKeyForTarget(),
      fallback: kDefaultSynthesisModel,
    );
  }

  String _defaultThinkingLevelForTarget(UserLlmSettings settings) {
    return settings.thinkingLevelForSlot(
      _slotKeyForTarget(),
      fallback: kDefaultSynthesisThinkingLevel,
    );
  }

  String _descriptionForThinkingLevel(String id) {
    for (final option in kThinkingLevelOptions) {
      if (option.id == id) return option.description;
    }
    return '';
  }

  String? _customValidationError(String activeSelection) {
    if (activeSelection != _kCustomModelSentinel) return null;
    final trimmed = _customModelController.text.trim();
    if (trimmed.isEmpty) {
      return 'Enter a Gemini model ID (e.g. gemini-4-carbon or gemini-4-neon).';
    }
    if (!kGeminiModelIdRegex.hasMatch(trimmed)) {
      return 'Use 3-80 chars: letters, digits, ".", "_", or "-".';
    }
    return null;
  }

  void _submit(String activeSelection, String activeThinkingLevel) {
    final validationError = _customValidationError(activeSelection);
    if (validationError != null) return;

    final rawModel = activeSelection == _kCustomModelSentinel
        ? _customModelController.text.trim()
        : activeSelection.trim();

    Navigator.of(context).pop(
      SynthesisRunOptions(
        target: _target,
        modelOverride: rawModel.isEmpty ? null : rawModel,
        thinkingLevel:
            activeThinkingLevel.isEmpty ? null : activeThinkingLevel,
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

    final defaultModel = _defaultModelForTarget(settings);
    final defaultSelection =
        _isPresetModelId(defaultModel) ? defaultModel : _kCustomModelSentinel;
    if (!_modelTouched && _syncedCustomDefault != defaultModel) {
      _syncedCustomDefault = defaultModel;
      _customModelController.text =
          _isPresetModelId(defaultModel) ? '' : defaultModel;
    }
    final activeSelection =
        _modelTouched ? (_selectedModel ?? defaultSelection) : defaultSelection;
    final isCustom = activeSelection == _kCustomModelSentinel;
    final customError = _customValidationError(activeSelection);

    final defaultThinkingLevel = _defaultThinkingLevelForTarget(settings);
    final activeThinkingLevel = _thinkingLevelTouched
        ? (_selectedThinkingLevel ?? defaultThinkingLevel)
        : defaultThinkingLevel;

    final effectiveModelId =
        isCustom ? _customModelController.text.trim() : activeSelection;

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(22, 20, 14, 6),
      contentPadding: const EdgeInsets.fromLTRB(22, 10, 22, 8),
      actionsPadding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
      title: Row(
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
              Icons.auto_awesome_outlined,
              size: 18,
              color: scheme.primary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('Run synthesis', style: theme.textTheme.titleLarge),
                Text(
                  widget.areaName,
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
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('What to regenerate', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final entry in _kSynthesisTargets)
                    ChoiceChip(
                      label: Text(entry.label),
                      selected: _target == entry.value,
                      onSelected: (bool selected) {
                        if (!selected) return;
                        setState(() {
                          _target = entry.value;
                          if (!_modelTouched) {
                            final nextDefault = _defaultModelForTarget(settings);
                            _syncedCustomDefault = nextDefault;
                            _customModelController.text =
                                _isPresetModelId(nextDefault) ? '' : nextDefault;
                          }
                        });
                      },
                    ),
                ],
              ),
              const SizedBox(height: 18),
              Text('Model for this run', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                value: activeSelection,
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
                      _customModelController.text = _isPresetModelId(defaultModel)
                          ? kRecommendedAdvancedModel
                          : defaultModel;
                    }
                  });
                },
              ),
              if (isCustom) ...<Widget>[
                const SizedBox(height: 12),
                TextField(
                  controller: _customModelController,
                  style: const TextStyle(fontFamily: SkimTheme.monoFontFamily),
                  decoration: InputDecoration(
                    labelText: 'Custom Gemini model ID',
                    hintText: 'e.g. gemini-4-carbon or gemini-4-neon',
                    errorText: customError,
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
                        icon: const Icon(Icons.auto_awesome_outlined, size: 16),
                        label: const Text('Use Gemini 4 Neon'),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 18),
              Text('Reasoning effort', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: <Widget>[
                  for (final level in kThinkingLevelOptions)
                    ChoiceChip(
                      label: Text(level.label),
                      selected: activeThinkingLevel == level.id,
                      onSelected: (bool selected) {
                        if (!selected) return;
                        setState(() {
                          _thinkingLevelTouched = true;
                          _selectedThinkingLevel = level.id;
                        });
                      },
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                _descriptionForThinkingLevel(activeThinkingLevel),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: skimColors.subtleText,
                ),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: skimColors.elevatedBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: skimColors.border),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      Icons.info_outline,
                      size: 16,
                      color: skimColors.subtleText,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'On-demand synthesis runs via GitHub Actions and does not run daily.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: skimColors.subtleText,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: () => LlmSettingsScreen.open(context),
                icon: const Icon(Icons.tune_outlined, size: 18),
                label: const Text('Edit prompts & default models'),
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
          onPressed: customError != null
              ? null
              : () => _submit(activeSelection, activeThinkingLevel),
          icon: const Icon(Icons.play_arrow_rounded, size: 18),
          label: const Text('Run synthesis'),
        ),
      ],
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/llm_defaults.dart';
import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../screens/llm_settings_screen.dart';
import '../theme/skim_theme.dart';

const String _kCustomModelSentinel = '__custom__';

enum AnalysisScopeOption {
  pendingOnly,
  seedsOnly,
  allIncluded,
  singlePaper,
}

class AnalysisRunOptions {
  const AnalysisRunOptions({
    required this.scope,
    this.modelOverride,
  });

  final AnalysisScopeOption scope;
  final String? modelOverride;
}

bool _isPresetModelId(String id) {
  for (final option in kPresetGeminiModels) {
    if (option.id == id) return true;
  }
  return false;
}

class AnalysisOptionsDialog extends ConsumerStatefulWidget {
  const AnalysisOptionsDialog({
    super.key,
    required this.areaName,
    this.queuedCount = 0,
    this.seedCount = 0,
    this.totalCount = 0,
    this.singlePaperTitle,
  });

  final String areaName;
  final int queuedCount;
  final int seedCount;
  final int totalCount;
  final String? singlePaperTitle;

  static Future<AnalysisRunOptions?> show(
    BuildContext context, {
    required String areaName,
    int queuedCount = 0,
    int seedCount = 0,
    int totalCount = 0,
    String? singlePaperTitle,
  }) {
    return showDialog<AnalysisRunOptions>(
      context: context,
      builder: (BuildContext ctx) => AnalysisOptionsDialog(
        areaName: areaName,
        queuedCount: queuedCount,
        seedCount: seedCount,
        totalCount: totalCount,
        singlePaperTitle: singlePaperTitle,
      ),
    );
  }

  @override
  ConsumerState<AnalysisOptionsDialog> createState() =>
      _AnalysisOptionsDialogState();
}

class _AnalysisOptionsDialogState extends ConsumerState<AnalysisOptionsDialog> {
  final TextEditingController _customModelController = TextEditingController();
  late AnalysisScopeOption _scope;
  String? _selectedModel;
  bool _modelTouched = false;
  String _syncedCustomDefault = '';

  bool get _isSinglePaper => widget.singlePaperTitle != null;

  @override
  void initState() {
    super.initState();
    _scope = _isSinglePaper
        ? AnalysisScopeOption.singlePaper
        : AnalysisScopeOption.pendingOnly;
  }

  @override
  void dispose() {
    _customModelController.dispose();
    super.dispose();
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

  void _submit(String activeSelection) {
    final validationError = _customValidationError(activeSelection);
    if (validationError != null) return;

    final rawModel = activeSelection == _kCustomModelSentinel
        ? _customModelController.text.trim()
        : activeSelection.trim();

    Navigator.of(context).pop(
      AnalysisRunOptions(
        scope: _scope,
        modelOverride: rawModel.isEmpty ? null : rawModel,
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

    final defaultModel =
        settings.modelForSlot('analysis', fallback: kDefaultFastModel);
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
    final effectiveModelId =
        isCustom ? _customModelController.text.trim() : activeSelection;

    final singleTitle = widget.singlePaperTitle;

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
                Text(
                  _isSinglePaper ? 'Analyze paper' : 'Run analysis only',
                  style: theme.textTheme.titleLarge,
                ),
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
        child: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (singleTitle != null) ...<Widget>[
                  Text('Target paper', style: theme.textTheme.titleSmall),
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: skimColors.elevatedBg,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: skimColors.border),
                    ),
                    child: Text(
                      singleTitle,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ] else ...<Widget>[
                  Text('Papers to analyze', style: theme.textTheme.titleSmall),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      ChoiceChip(
                        label: Text(
                          widget.queuedCount > 0
                              ? 'Queued & missing Q&A (${widget.queuedCount})'
                              : 'Queued & missing Q&A',
                        ),
                        selected: _scope == AnalysisScopeOption.pendingOnly,
                        onSelected: (bool selected) {
                          if (!selected) return;
                          setState(
                            () => _scope = AnalysisScopeOption.pendingOnly,
                          );
                        },
                      ),
                      ChoiceChip(
                        label: Text(
                          'Re-analyze Core Anchors · T1 (${widget.seedCount})',
                        ),
                        tooltip: CorpusTier.coreAnchor.tooltipMessage,
                        selected: _scope == AnalysisScopeOption.seedsOnly,
                        onSelected: widget.seedCount > 0
                            ? (bool selected) {
                                if (!selected) return;
                                setState(
                                  () => _scope = AnalysisScopeOption.seedsOnly,
                                );
                              }
                            : null,
                      ),
                      ChoiceChip(
                        label: Text('Re-analyze all (${widget.totalCount})'),
                        selected: _scope == AnalysisScopeOption.allIncluded,
                        onSelected: widget.totalCount > 0
                            ? (bool selected) {
                                if (!selected) return;
                                setState(
                                  () =>
                                      _scope = AnalysisScopeOption.allIncluded,
                                );
                              }
                            : null,
                      ),
                    ],
                  ),
                ],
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
                        _customModelController.text =
                            _isPresetModelId(defaultModel)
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
                    style: const TextStyle(
                      fontFamily: SkimTheme.monoFontFamily,
                    ),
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
                          icon: const Icon(
                            Icons.auto_awesome_outlined,
                            size: 16,
                          ),
                          label: const Text('Use Gemini 4 Neon'),
                        ),
                    ],
                  ),
                ],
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
                          'Runs deep analysis and extraction Q&A backfill only '
                          '(skips discovery scanning and synthesis).',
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
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed:
              customError != null ? null : () => _submit(activeSelection),
          icon: const Icon(Icons.play_arrow_rounded, size: 18),
          label: Text(_isSinglePaper ? 'Run analysis' : 'Analyze papers'),
        ),
      ],
    );
  }
}

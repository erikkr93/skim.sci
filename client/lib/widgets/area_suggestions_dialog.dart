import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/llm_defaults.dart';
import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import 'status_badges.dart';

const String _kCustomModelSentinel = '__custom__';

bool _isPresetModelId(String id) {
  for (final option in kPresetGeminiModels) {
    if (option.id == id) return true;
  }
  return false;
}

List<String> _parseCsvUnique(String raw) {
  final out = <String>[];
  final seen = <String>{};
  for (final part in raw.split(',')) {
    final trimmed = part.trim();
    if (trimmed.isEmpty) continue;
    final key = trimmed.toLowerCase();
    if (seen.add(key)) {
      out.add(trimmed);
    }
  }
  return out;
}

List<String> _parseLinesUnique(String raw) {
  final out = <String>[];
  final seen = <String>{};
  for (final part in raw.split('\n')) {
    final trimmed = part.trim();
    if (trimmed.isEmpty) continue;
    final key = trimmed.toLowerCase();
    if (seen.add(key)) {
      out.add(trimmed);
    }
  }
  return out;
}

List<String> _mergeUnique(List<String> current, List<String> suggested) {
  final out = <String>[];
  final seen = <String>{};
  for (final item in <String>[...current, ...suggested]) {
    final trimmed = item.trim();
    if (trimmed.isEmpty) continue;
    final key = trimmed.toLowerCase();
    if (seen.add(key)) {
      out.add(trimmed);
    }
  }
  return out;
}

bool _stringSetsDiffer(List<String> current, List<String> suggested) {
  final currentSet = current
      .map((String s) => s.trim().toLowerCase())
      .where((String s) => s.isNotEmpty)
      .toSet();
  final suggestedSet = suggested
      .map((String s) => s.trim().toLowerCase())
      .where((String s) => s.isNotEmpty)
      .toSet();
  if (currentSet.length != suggestedSet.length) return true;
  return !currentSet.containsAll(suggestedSet);
}

bool _textDiffers(String current, String suggested) {
  return current.trim() != suggested.trim();
}

/// Modal dialog for generating, reviewing, editing, accepting, and rejecting
/// non-destructive [AreaRefinementSuggestion] updates for a [ScientificArea].
class AreaSuggestionsDialog extends ConsumerStatefulWidget {
  const AreaSuggestionsDialog({
    super.key,
    required this.area,
    this.autoGenerateIfMissing = false,
  });

  final ScientificArea area;
  final bool autoGenerateIfMissing;

  /// Returns `true` if accepted, `false` if rejected, or `null` if closed.
  static Future<bool?> show(
    BuildContext context, {
    required ScientificArea area,
    bool autoGenerateIfMissing = false,
  }) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext ctx) => AreaSuggestionsDialog(
        area: area,
        autoGenerateIfMissing: autoGenerateIfMissing,
      ),
    );
  }

  @override
  ConsumerState<AreaSuggestionsDialog> createState() =>
      _AreaSuggestionsDialogState();
}

class _AreaSuggestionsDialogState extends ConsumerState<AreaSuggestionsDialog> {
  late ScientificArea _workingArea;

  final TextEditingController _guidanceController = TextEditingController();
  final TextEditingController _customModelController = TextEditingController();
  final TextEditingController _descriptionController = TextEditingController();
  final TextEditingController _keywordsController = TextEditingController();
  final TextEditingController _searchQueriesController =
      TextEditingController();
  final TextEditingController _excludeTermsController = TextEditingController();
  final TextEditingController _arxivCategoriesController =
      TextEditingController();
  final TextEditingController _biorxivCategoriesController =
      TextEditingController();

  bool _acceptDescription = false;
  bool _acceptKeywords = false;
  bool _acceptSearchQueries = false;
  bool _acceptExcludeTerms = false;
  bool _acceptArxivCategories = false;
  bool _acceptBiorxivCategories = false;

  String? _selectedModel;
  bool _modelTouched = false;
  String _syncedDefaultModel = '';

  bool _isGenerating = false;
  bool _isApplying = false;
  bool _isDismissing = false;
  String? _errorMessage;

  bool get _isBusy => _isGenerating || _isApplying || _isDismissing;

  int get _selectedSectionCount {
    var count = 0;
    if (_acceptDescription) count++;
    if (_acceptKeywords) count++;
    if (_acceptSearchQueries) count++;
    if (_acceptExcludeTerms) count++;
    if (_acceptArxivCategories) count++;
    if (_acceptBiorxivCategories) count++;
    return count;
  }

  @override
  void initState() {
    super.initState();
    _workingArea = widget.area;
    final initialSuggestion = _workingArea.pendingSuggestions;
    if (initialSuggestion != null) {
      _loadSuggestionIntoEditors(initialSuggestion);
    } else if (widget.autoGenerateIfMissing) {
      WidgetsBinding.instance.addPostFrameCallback((Duration _) {
        if (!mounted || _isGenerating) return;
        final resolved = _resolveDefaultModel(
          ref.read(userLlmSettingsProvider).valueOrNull ??
              UserLlmSettings.empty(),
        );
        _generateSuggestion(_activeModelSelection(resolved));
      });
    }
  }

  @override
  void dispose() {
    _guidanceController.dispose();
    _customModelController.dispose();
    _descriptionController.dispose();
    _keywordsController.dispose();
    _searchQueriesController.dispose();
    _excludeTermsController.dispose();
    _arxivCategoriesController.dispose();
    _biorxivCategoriesController.dispose();
    super.dispose();
  }

  String _resolveDefaultModel(UserLlmSettings settings) {
    final synthesis = settings.models['synthesis']?.trim();
    if (synthesis != null && synthesis.isNotEmpty) return synthesis;
    final triage = settings.models['triage']?.trim();
    if (triage != null && triage.isNotEmpty) return triage;
    return kDefaultFastModel;
  }

  String _activeModelSelection(String defaultModel) {
    final defaultSelection =
        _isPresetModelId(defaultModel) ? defaultModel : _kCustomModelSentinel;
    return _modelTouched
        ? (_selectedModel ?? defaultSelection)
        : defaultSelection;
  }

  String? _customModelValidationError(String activeSelection) {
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

  void _loadSuggestionIntoEditors(AreaRefinementSuggestion suggestion) {
    _descriptionController.text = suggestion.description;
    _keywordsController.text = suggestion.keywords.join(', ');
    _searchQueriesController.text = suggestion.searchQueries.join('\n');
    _excludeTermsController.text = suggestion.excludeTerms.join(', ');
    _arxivCategoriesController.text = suggestion.arxivCategories.join(', ');
    _biorxivCategoriesController.text = suggestion.biorxivCategories.join(', ');

    _acceptDescription =
        suggestion.description.trim().isNotEmpty &&
        _textDiffers(_workingArea.description, suggestion.description);
    _acceptKeywords = _stringSetsDiffer(
      _workingArea.keywords,
      suggestion.keywords,
    );
    _acceptSearchQueries = _stringSetsDiffer(
      _workingArea.searchQueries,
      suggestion.searchQueries,
    );
    _acceptExcludeTerms = _stringSetsDiffer(
      _workingArea.excludeTerms,
      suggestion.excludeTerms,
    );
    _acceptArxivCategories = _stringSetsDiffer(
      _workingArea.arxivCategories,
      suggestion.arxivCategories,
    );
    _acceptBiorxivCategories = _stringSetsDiffer(
      _workingArea.biorxivCategories,
      suggestion.biorxivCategories,
    );
  }

  Future<void> _generateSuggestion(String activeModelSelection) async {
    if (_isBusy) return;
    final customError = _customModelValidationError(activeModelSelection);
    if (customError != null) {
      setState(() => _errorMessage = customError);
      return;
    }
    final modelToUse = activeModelSelection == _kCustomModelSentinel
        ? _customModelController.text.trim()
        : activeModelSelection.trim();
    final guidance = _guidanceController.text.trim();

    setState(() {
      _isGenerating = true;
      _errorMessage = null;
    });

    try {
      final suggestion =
          await ref.read(skimRepositoryProvider).requestAreaRefinement(
                areaId: _workingArea.id,
                model: modelToUse.isEmpty ? null : modelToUse,
                userGuidance: guidance.isEmpty ? null : guidance,
              );
      if (!mounted) return;
      final updatedConfig = Map<String, dynamic>.from(_workingArea.queryConfig);
      updatedConfig['pending_suggestions'] = suggestion.toJson();
      setState(() {
        _workingArea = _workingArea.copyWith(queryConfig: updatedConfig);
        _loadSuggestionIntoEditors(suggestion);
      });
      ref.invalidate(areasProvider);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Could not generate suggestions: $e';
      });
    } finally {
      if (mounted) {
        setState(() => _isGenerating = false);
      }
    }
  }

  Future<void> _acceptSelected() async {
    final suggestion = _workingArea.pendingSuggestions;
    if (_isBusy || suggestion == null || _selectedSectionCount == 0) return;

    final descriptionText = _descriptionController.text.trim();
    if (_acceptDescription && descriptionText.isEmpty) {
      setState(() {
        _errorMessage =
            'Scope description cannot be empty when selected. Edit it or uncheck the section.';
      });
      return;
    }

    final appliedCount = _selectedSectionCount;
    setState(() {
      _isApplying = true;
      _errorMessage = null;
    });

    try {
      await ref.read(skimRepositoryProvider).applyAreaSuggestion(
            area: _workingArea,
            acceptedDescription: _acceptDescription ? descriptionText : null,
            acceptedKeywords:
                _acceptKeywords ? _parseCsvUnique(_keywordsController.text) : null,
            acceptedSearchQueries: _acceptSearchQueries
                ? _parseLinesUnique(_searchQueriesController.text)
                : null,
            acceptedExcludeTerms: _acceptExcludeTerms
                ? _parseCsvUnique(_excludeTermsController.text)
                : null,
            acceptedArxivCategories: _acceptArxivCategories
                ? _parseCsvUnique(_arxivCategoriesController.text)
                : null,
            acceptedBiorxivCategories: _acceptBiorxivCategories
                ? _parseCsvUnique(_biorxivCategoriesController.text)
                : null,
          );
      if (!mounted) return;
      ref.invalidate(areasProvider);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Applied $appliedCount selected '
              '${appliedCount == 1 ? 'update' : 'updates'} to '
              '"${_workingArea.name}".',
            ),
          ),
        );
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Could not apply suggestions: $e';
      });
    } finally {
      if (mounted) {
        setState(() => _isApplying = false);
      }
    }
  }

  Future<void> _rejectSuggestions() async {
    if (_isBusy || !_workingArea.hasPendingSuggestions) return;
    setState(() {
      _isDismissing = true;
      _errorMessage = null;
    });

    try {
      await ref
          .read(skimRepositoryProvider)
          .dismissAreaSuggestion(area: _workingArea);
      if (!mounted) return;
      ref.invalidate(areasProvider);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Dismissed suggested updates for "${_workingArea.name}".',
            ),
          ),
        );
      Navigator.of(context).pop(false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Could not reject suggestions: $e';
      });
    } finally {
      if (mounted) {
        setState(() => _isDismissing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    final settingsAsync = ref.watch(userLlmSettingsProvider);
    final settings = settingsAsync.valueOrNull ?? UserLlmSettings.empty();
    final defaultModel = _resolveDefaultModel(settings);
    if (!_modelTouched && _syncedDefaultModel != defaultModel) {
      _syncedDefaultModel = defaultModel;
      _customModelController.text =
          _isPresetModelId(defaultModel) ? '' : defaultModel;
    }
    final activeModelSelection = _activeModelSelection(defaultModel);
    final isCustomModel = activeModelSelection == _kCustomModelSentinel;
    final customModelError = _customModelValidationError(activeModelSelection);
    final suggestion = _workingArea.pendingSuggestions;
    final selectedCount = _selectedSectionCount;
    final canAccept =
        suggestion != null && selectedCount > 0 && !_isBusy;
    final canGenerate = !_isBusy && customModelError == null;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
      backgroundColor: skimColors.cardBg,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: skimColors.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 740, maxHeight: 760),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
              child: Row(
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
                      Icons.auto_fix_high_outlined,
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
                          'Area refinement suggestions',
                          style: theme.textTheme.titleLarge,
                        ),
                        Text(
                          _workingArea.name,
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
                    onPressed:
                        _isBusy ? null : () => Navigator.of(context).pop(null),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: skimColors.border),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _buildGenerationBar(
                      theme: theme,
                      scheme: scheme,
                      skimColors: skimColors,
                      defaultModel: defaultModel,
                      activeModelSelection: activeModelSelection,
                      isCustomModel: isCustomModel,
                      customModelError: customModelError,
                      hasSuggestion: suggestion != null,
                      canGenerate: canGenerate,
                    ),
                    if (_errorMessage != null) ...<Widget>[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: skimColors.exclude.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: skimColors.exclude.withValues(alpha: 0.32),
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Icon(
                              Icons.error_outline,
                              size: 18,
                              color: skimColors.exclude,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _errorMessage!,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: skimColors.exclude,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    if (_isGenerating && suggestion == null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 42),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            const CircularProgressIndicator(),
                            const SizedBox(height: 14),
                            Text(
                              'Analyzing Core Anchors, Peripheral / Partial works, and Negative Boundaries...',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: skimColors.subtleText,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      )
                    else if (suggestion == null)
                      _buildEmptySuggestionCard(
                        theme: theme,
                        scheme: scheme,
                        skimColors: skimColors,
                      )
                    else ...<Widget>[
                      _buildRationaleBanner(
                        theme: theme,
                        scheme: scheme,
                        skimColors: skimColors,
                        suggestion: suggestion,
                      ),
                      const SizedBox(height: 14),
                      _SuggestionSectionCard(
                        title: 'Scope description',
                        checked: _acceptDescription,
                        enabled: !_isBusy,
                        onToggle: (bool value) =>
                            setState(() => _acceptDescription = value),
                        hasDiff: _textDiffers(
                          _workingArea.description,
                          suggestion.description,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            _CurrentValuePreview(
                              label: 'Current description',
                              text: _workingArea.description.trim().isEmpty
                                  ? 'None set'
                                  : _workingArea.description.trim(),
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: _descriptionController,
                              minLines: 3,
                              maxLines: 6,
                              enabled: !_isBusy,
                              decoration: const InputDecoration(
                                labelText: 'Suggested description (editable)',
                                alignLabelWithHint: true,
                              ),
                              onChanged: (String _) => setState(() {}),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      _buildTagListSection(
                        title: 'Keywords',
                        checked: _acceptKeywords,
                        onToggle: (bool value) =>
                            setState(() => _acceptKeywords = value),
                        currentItems: _workingArea.keywords,
                        suggestedItems: suggestion.keywords,
                        controller: _keywordsController,
                        labelText: 'Keywords (comma-separated, editable)',
                        hintText: 'e.g. metagenomic Hi-C, phage-host',
                        useMonospace: false,
                        showUseSuggestedButton: true,
                      ),
                      const SizedBox(height: 12),
                      _SuggestionSectionCard(
                        title: 'Search queries',
                        checked: _acceptSearchQueries,
                        enabled: !_isBusy,
                        onToggle: (bool value) =>
                            setState(() => _acceptSearchQueries = value),
                        hasDiff: _stringSetsDiffer(
                          _workingArea.searchQueries,
                          suggestion.searchQueries,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            _CurrentValuePreview(
                              label: 'Current search queries',
                              text: _workingArea.searchQueries.isEmpty
                                  ? 'None set (auto-generated on scan)'
                                  : _workingArea.searchQueries.join('\n'),
                              useMonospace: true,
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: _searchQueriesController,
                              minLines: 3,
                              maxLines: 6,
                              enabled: !_isBusy,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontFamily: SkimTheme.monoFontFamily,
                              ),
                              decoration: const InputDecoration(
                                labelText:
                                    'Suggested queries (one per line, editable)',
                                alignLabelWithHint: true,
                              ),
                              onChanged: (String _) => setState(() {}),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      _buildTagListSection(
                        title: 'Exclude terms',
                        checked: _acceptExcludeTerms,
                        onToggle: (bool value) =>
                            setState(() => _acceptExcludeTerms = value),
                        currentItems: _workingArea.excludeTerms,
                        suggestedItems: suggestion.excludeTerms,
                        controller: _excludeTermsController,
                        labelText: 'Exclude terms (comma-separated, editable)',
                        hintText: 'e.g. survey, benchmark only',
                        useMonospace: false,
                        showUseSuggestedButton: false,
                      ),
                      const SizedBox(height: 12),
                      _SuggestionSectionCard(
                        title: 'arXiv categories',
                        checked: _acceptArxivCategories,
                        enabled: !_isBusy,
                        onToggle: (bool value) =>
                            setState(() => _acceptArxivCategories = value),
                        hasDiff: _stringSetsDiffer(
                          _workingArea.arxivCategories,
                          suggestion.arxivCategories,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            _CurrentValuePreview(
                              label: 'Current arXiv categories',
                              text: _workingArea.arxivCategories.isEmpty
                                  ? 'None set'
                                  : _workingArea.arxivCategories.join(', '),
                              useMonospace: true,
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: _arxivCategoriesController,
                              enabled: !_isBusy,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontFamily: SkimTheme.monoFontFamily,
                              ),
                              decoration: const InputDecoration(
                                labelText:
                                    'arXiv categories (comma-separated, editable)',
                                hintText: 'e.g. q-bio.GN, cs.LG',
                              ),
                              onChanged: (String _) => setState(() {}),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      _SuggestionSectionCard(
                        title: 'bioRxiv categories',
                        checked: _acceptBiorxivCategories,
                        enabled: !_isBusy,
                        onToggle: (bool value) =>
                            setState(() => _acceptBiorxivCategories = value),
                        hasDiff: _stringSetsDiffer(
                          _workingArea.biorxivCategories,
                          suggestion.biorxivCategories,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            _CurrentValuePreview(
                              label: 'Current bioRxiv categories',
                              text: _workingArea.biorxivCategories.isEmpty
                                  ? 'None set'
                                  : _workingArea.biorxivCategories.join(', '),
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: _biorxivCategoriesController,
                              enabled: !_isBusy,
                              decoration: const InputDecoration(
                                labelText:
                                    'bioRxiv categories (comma-separated, editable)',
                                hintText: 'e.g. bioinformatics, genomics',
                              ),
                              onChanged: (String _) => setState(() {}),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            Divider(height: 1, color: skimColors.border),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  if (suggestion != null)
                    TextButton.icon(
                      onPressed: _isBusy ? null : _rejectSuggestions,
                      style: TextButton.styleFrom(
                        foregroundColor: skimColors.exclude,
                      ),
                      icon: _isDismissing
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.close_rounded, size: 17),
                      label: const Text('Reject suggestions'),
                    )
                  else
                    const SizedBox.shrink(),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      TextButton(
                        onPressed: _isBusy
                            ? null
                            : () => Navigator.of(context).pop(null),
                        child: Text(suggestion != null ? 'Later' : 'Close'),
                      ),
                      if (suggestion != null)
                        FilledButton.icon(
                          onPressed: canAccept ? _acceptSelected : null,
                          icon: _isApplying
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.check_rounded, size: 18),
                          label: Text('Accept selected ($selectedCount)'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGenerationBar({
    required ThemeData theme,
    required ColorScheme scheme,
    required SkimColors skimColors,
    required String defaultModel,
    required String activeModelSelection,
    required bool isCustomModel,
    required String? customModelError,
    required bool hasSuggestion,
    required bool canGenerate,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: skimColors.elevatedBg.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: skimColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.tune_rounded, size: 16, color: scheme.primary),
              const SizedBox(width: 6),
              Text(
                'Generate non-destructive refinement',
                style: theme.textTheme.labelLarge,
              ),
            ],
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            key: ValueKey<String>(activeModelSelection),
            initialValue: activeModelSelection,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Gemini model',
              isDense: true,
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
            onChanged: _isBusy
                ? null
                : (String? value) {
                    if (value == null) return;
                    setState(() {
                      _modelTouched = true;
                      _selectedModel = value;
                      _errorMessage = null;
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
          if (isCustomModel) ...<Widget>[
            const SizedBox(height: 10),
            TextField(
              controller: _customModelController,
              enabled: !_isBusy,
              style: const TextStyle(fontFamily: SkimTheme.monoFontFamily),
              decoration: InputDecoration(
                labelText: 'Custom Gemini model ID',
                hintText: 'e.g. gemini-4-carbon or gemini-4-neon',
                isDense: true,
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
          const SizedBox(height: 10),
          TextField(
            controller: _guidanceController,
            enabled: !_isBusy,
            maxLines: 1,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(
              labelText: 'Optional guidance',
              hintText:
                  'Optional guidance, e.g. focus more on metagenomic Hi-C...',
              isDense: true,
            ),
            onSubmitted: (String _) {
              if (canGenerate) {
                _generateSuggestion(activeModelSelection);
              }
            },
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                'Never overwrites active settings until you accept.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: skimColors.subtleText,
                ),
              ),
              FilledButton.tonalIcon(
                onPressed: canGenerate
                    ? () => _generateSuggestion(activeModelSelection)
                    : null,
                icon: _isGenerating
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        hasSuggestion
                            ? Icons.refresh_rounded
                            : Icons.auto_fix_high_outlined,
                        size: 17,
                      ),
                label: Text(
                  _isGenerating
                      ? 'Generating...'
                      : (hasSuggestion ? 'Regenerate' : 'Generate suggestions'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildEmptySuggestionCard({
    required ThemeData theme,
    required ColorScheme scheme,
    required SkimColors skimColors,
  }) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: skimColors.elevatedBg.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: skimColors.border),
      ),
      child: Column(
        children: <Widget>[
          Icon(
            Icons.auto_awesome_outlined,
            size: 36,
            color: scheme.primary,
          ),
          const SizedBox(height: 10),
          Text(
            'No pending refinement suggestions',
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 6),
          Text(
            'Generate suggestions from your Core Anchors (Tier 1 · Defining), '
            'Peripheral / Partial works (Tier 2 · Bridging), and Excluded Works '
            '(Negative Boundary). Hover over any tier tag below to see how it '
            'shapes scope refinement.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: skimColors.subtleText,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          const Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.center,
            children: <Widget>[
              CorpusTierBadge(tier: CorpusTier.coreAnchor),
              CorpusTierBadge(tier: CorpusTier.peripheralBridging),
              CorpusTierBadge(tier: CorpusTier.negativeBoundary),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRationaleBanner({
    required ThemeData theme,
    required ColorScheme scheme,
    required SkimColors skimColors,
    required AreaRefinementSuggestion suggestion,
  }) {
    final sourceColor = switch (suggestion.source) {
      'initial_scan' => skimColors.info,
      'feedback_loop' => skimColors.defer,
      _ => scheme.primary,
    };
    final generatedLabel =
        DateFormat.yMMMd().add_Hm().format(suggestion.generatedAt.toLocal());
    final modelUsed = suggestion.modelUsed?.trim();

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: sourceColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: sourceColor.withValues(alpha: 0.30)),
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
                label: suggestion.sourceLabel,
                color: sourceColor,
                icon: Icons.auto_fix_high_outlined,
                compact: true,
              ),
              if (modelUsed != null && modelUsed.isNotEmpty)
                StatusPill(
                  label: modelUsed,
                  color: skimColors.neutral,
                  compact: true,
                ),
              Text(
                generatedLabel,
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
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: <Widget>[
              CorpusTierBadge(
                tier: CorpusTier.coreAnchor,
                compact: true,
                labelOverride: 'Core Anchors (T1): ${suggestion.seedCount}',
              ),
              CorpusTierBadge(
                tier: CorpusTier.peripheralBridging,
                compact: true,
                labelOverride:
                    'Peripheral / Partial (T2): ${suggestion.includedCount}',
              ),
              CorpusTierBadge(
                tier: CorpusTier.negativeBoundary,
                compact: true,
                labelOverride: 'Negative Boundary: ${suggestion.excludedCount}',
              ),
            ],
          ),
          if (suggestion.rationale.trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              suggestion.rationale.trim(),
              style: theme.textTheme.bodyMedium,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTagListSection({
    required String title,
    required bool checked,
    required ValueChanged<bool> onToggle,
    required List<String> currentItems,
    required List<String> suggestedItems,
    required TextEditingController controller,
    required String labelText,
    required String hintText,
    required bool useMonospace,
    required bool showUseSuggestedButton,
  }) {
    final skimColors = SkimColors.of(context);
    final editedItems = _parseCsvUnique(controller.text);
    final currentByKey = <String, String>{};
    for (final item in currentItems) {
      final trimmed = item.trim();
      if (trimmed.isNotEmpty) {
        currentByKey.putIfAbsent(trimmed.toLowerCase(), () => trimmed);
      }
    }
    final editedByKey = <String, String>{};
    for (final item in editedItems) {
      final trimmed = item.trim();
      if (trimmed.isNotEmpty) {
        editedByKey.putIfAbsent(trimmed.toLowerCase(), () => trimmed);
      }
    }
    final addedItems = <String>[
      for (final entry in editedByKey.entries)
        if (!currentByKey.containsKey(entry.key)) entry.value,
    ];
    final unchangedItems = <String>[
      for (final entry in editedByKey.entries)
        if (currentByKey.containsKey(entry.key)) entry.value,
    ];
    final removedItems = <String>[
      for (final entry in currentByKey.entries)
        if (!editedByKey.containsKey(entry.key)) entry.value,
    ];

    return _SuggestionSectionCard(
      title: title,
      checked: checked,
      enabled: !_isBusy,
      onToggle: onToggle,
      hasDiff: _stringSetsDiffer(currentItems, suggestedItems),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (addedItems.isNotEmpty ||
              removedItems.isNotEmpty ||
              unchangedItems.isNotEmpty)
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: <Widget>[
                for (final item in addedItems)
                  _DiffChip(
                    label: '+ $item',
                    color: skimColors.include,
                  ),
                for (final item in removedItems)
                  _DiffChip(
                    label: '- $item',
                    color: skimColors.exclude,
                    strikethrough: true,
                  ),
                for (final item in unchangedItems)
                  _DiffChip(
                    label: item,
                    color: skimColors.neutral,
                  ),
              ],
            )
          else
            Text(
              'No items selected.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: skimColors.subtleText,
                  ),
            ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: <Widget>[
              TextButton.icon(
                onPressed: _isBusy
                    ? null
                    : () {
                        final merged =
                            _mergeUnique(currentItems, suggestedItems);
                        controller.text = merged.join(', ');
                        onToggle(true);
                      },
                icon: const Icon(Icons.merge_type_rounded, size: 16),
                label: const Text('Merge with current'),
              ),
              if (showUseSuggestedButton)
                TextButton.icon(
                  onPressed: _isBusy
                      ? null
                      : () {
                          controller.text = suggestedItems.join(', ');
                          onToggle(true);
                        },
                  icon: const Icon(Icons.auto_awesome_outlined, size: 16),
                  label: const Text('Use suggested'),
                ),
            ],
          ),
          const SizedBox(height: 6),
          TextField(
            controller: controller,
            enabled: !_isBusy,
            minLines: 1,
            maxLines: 3,
            style: useMonospace
                ? Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontFamily: SkimTheme.monoFontFamily,
                    )
                : null,
            decoration: InputDecoration(
              labelText: labelText,
              hintText: hintText,
            ),
            onChanged: (String _) => setState(() {}),
          ),
        ],
      ),
    );
  }
}

class _SuggestionSectionCard extends StatelessWidget {
  const _SuggestionSectionCard({
    required this.title,
    required this.checked,
    required this.enabled,
    required this.onToggle,
    required this.hasDiff,
    required this.child,
  });

  final String title;
  final bool checked;
  final bool enabled;
  final ValueChanged<bool> onToggle;
  final bool hasDiff;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      decoration: BoxDecoration(
        color: checked
            ? scheme.primary.withValues(alpha: 0.04)
            : skimColors.elevatedBg.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: checked
              ? scheme.primary.withValues(alpha: 0.45)
              : skimColors.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Checkbox(
                value: checked,
                onChanged: enabled
                    ? (bool? value) => onToggle(value ?? false)
                    : null,
                visualDensity: VisualDensity.compact,
              ),
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: enabled ? () => onToggle(!checked) : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 6,
                    ),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        Text(title, style: theme.textTheme.titleSmall),
                        StatusPill(
                          label: hasDiff ? 'Changed' : 'Unchanged',
                          color: hasDiff ? scheme.primary : skimColors.neutral,
                          compact: true,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          child,
        ],
      ),
    );
  }
}

class _CurrentValuePreview extends StatelessWidget {
  const _CurrentValuePreview({
    required this.label,
    required this.text,
    this.useMonospace = false,
  });

  final String label;
  final String text;
  final bool useMonospace;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: skimColors.elevatedBg.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: skimColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: skimColors.subtleText,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            text,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface,
              fontFamily: useMonospace ? SkimTheme.monoFontFamily : null,
            ),
          ),
        ],
      ),
    );
  }
}

class _DiffChip extends StatelessWidget {
  const _DiffChip({
    required this.label,
    required this.color,
    this.strikethrough = false,
  });

  final String label;
  final Color color;
  final bool strikethrough;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.16 : 0.10),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: color.withValues(alpha: isDark ? 0.36 : 0.28),
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          decoration: strikethrough ? TextDecoration.lineThrough : null,
          decorationColor: color,
        ),
      ),
    );
  }
}

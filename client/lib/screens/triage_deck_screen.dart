import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../widgets/scan_notifications_sheet.dart';
import '../widgets/status_badges.dart';
import '../widgets/swipe_card_deck.dart';

const List<String> _excludeReasons = <String>[
  'off-topic',
  'low novelty',
  'methods mismatch',
  'already read',
];

class _UndoEntry {
  const _UndoEntry({
    required this.candidate,
    required this.previousIndex,
    required this.decision,
    required this.assignedPriority,
  });

  final AreaCandidate candidate;
  final int previousIndex;
  final CandidateDecision decision;
  final int? assignedPriority;
}

({String value, String shortLabel})? _copyableWorkIdentifier(Work? work) {
  if (work == null) return null;
  final rawDoi = work.doi?.trim();
  if (rawDoi != null && rawDoi.isNotEmpty) {
    final clean = rawDoi.replaceFirst(RegExp(r'^https?://doi\.org/'), '');
    return (value: 'https://doi.org/$clean', shortLabel: 'DOI');
  }
  final rawArxiv = work.arxivId?.trim();
  if (rawArxiv != null && rawArxiv.isNotEmpty) {
    return (value: 'https://arxiv.org/abs/$rawArxiv', shortLabel: 'arXiv');
  }
  final primary = work.primaryUrl;
  if (primary != null) {
    return (value: primary.toString(), shortLabel: 'URL');
  }
  return null;
}

class TriageDeckScreen extends ConsumerStatefulWidget {
  const TriageDeckScreen({super.key, required this.area});

  final ScientificArea area;

  @override
  ConsumerState<TriageDeckScreen> createState() => _TriageDeckScreenState();
}

class _TriageDeckScreenState extends ConsumerState<TriageDeckScreen> {
  final SwipeCardController _deckController = SwipeCardController();
  final FocusNode _focusNode = FocusNode(debugLabel: 'TriageDeckKeyboardFocus');

  List<AreaCandidate> _localDeck = <AreaCandidate>[];
  String? _loadedAreaId;
  Object? _lastSnapshotIdentity;
  final List<_UndoEntry> _undoStack = <_UndoEntry>[];
  final Set<String> _expandedCardIds = <String>{};
  String? _selectedExcludeReason;
  int? _pendingPriorityOverride;
  bool _isMutating = false;
  bool _isTriggeringScan = false;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  void _syncDeck(List<AreaCandidate> fresh) {
    final areaChanged = _loadedAreaId != widget.area.id;
    if (!areaChanged && _isMutating) {
      return;
    }
    if (areaChanged || !identical(_lastSnapshotIdentity, fresh)) {
      final hadPreviousSnapshot =
          !areaChanged && _lastSnapshotIdentity != null && _localDeck.isNotEmpty;
      _loadedAreaId = widget.area.id;
      _lastSnapshotIdentity = fresh;
      if (areaChanged) {
        _localDeck = List<AreaCandidate>.from(fresh);
        _undoStack.clear();
        _expandedCardIds.clear();
        _selectedExcludeReason = null;
        _pendingPriorityOverride = null;
      } else if (hadPreviousSnapshot) {
        final topId = _localDeck.first.id;
        final freshById = <String, AreaCandidate>{
          for (final candidate in fresh) candidate.id: candidate,
        };
        final updatedTop = freshById[topId];
        if (updatedTop != null) {
          _localDeck = <AreaCandidate>[
            updatedTop,
            for (final candidate in fresh)
              if (candidate.id != topId) candidate,
          ];
        } else {
          _localDeck = List<AreaCandidate>.from(fresh);
        }
        _expandedCardIds.removeWhere((String id) => !freshById.containsKey(id));
      } else {
        _localDeck = List<AreaCandidate>.from(fresh);
      }
    }
  }

  bool _isEditableTextFocused() {
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    return focusContext.widget is EditableText ||
        focusContext.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  void _restoreKeyboardFocusIfSafe() {
    if (!mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    if (_isEditableTextFocused()) return;
    if (!_focusNode.hasFocus) {
      _focusNode.requestFocus();
    }
  }

  void _includeAsSeedTopCard() {
    if (_localDeck.isEmpty || _isMutating) return;
    HapticFeedback.selectionClick();
    _pendingPriorityOverride = 1;
    _deckController.swipe(SwipeDirection.include);
  }

  String _truncateTitle(String raw, [int maxChars = 46]) {
    final trimmed = raw.trim();
    if (trimmed.length <= maxChars) return trimmed;
    return '${trimmed.substring(0, maxChars - 1).trimRight()}…';
  }

  Future<void> _handleDecision(
    AreaCandidate candidate,
    SwipeDirection direction,
  ) async {
    final decision = switch (direction) {
      SwipeDirection.include => CandidateDecision.included,
      SwipeDirection.exclude => CandidateDecision.excluded,
      SwipeDirection.defer => CandidateDecision.deferred,
    };
    final excludeReason = decision == CandidateDecision.excluded
        ? _selectedExcludeReason
        : null;
    final priorityOverride = _pendingPriorityOverride;
    _pendingPriorityOverride = null;
    final assignedPriority = decision == CandidateDecision.included
        ? (priorityOverride ?? (candidate.isPriority1 ? 1 : 2))
        : null;

    final idx =
        _localDeck.indexWhere((AreaCandidate c) => c.id == candidate.id);
    if (idx < 0) return;

    setState(() {
      _localDeck.removeAt(idx);
      _undoStack.add(
        _UndoEntry(
          candidate: candidate,
          previousIndex: idx,
          decision: decision,
          assignedPriority: assignedPriority,
        ),
      );
      _expandedCardIds.remove(candidate.id);
      if (decision == CandidateDecision.excluded) {
        _selectedExcludeReason = null;
      }
      _isMutating = true;
    });

    final repo = ref.read(skimRepositoryProvider);
    try {
      await repo.updateCandidateDecision(
        candidateId: candidate.id,
        decision: decision,
        excludeReason: excludeReason,
        priority: assignedPriority,
      );
      if (decision == CandidateDecision.included) {
        await repo.ensureQueuedAnalysis(
          areaId: candidate.areaId,
          workId: candidate.workId,
        );
        ref.invalidate(includedPapersProvider(candidate.areaId));
        if (assignedPriority == 1) {
          ref.invalidate(seedPapersProvider(candidate.areaId));
        }
      } else if (decision == CandidateDecision.excluded) {
        ref.invalidate(excludedPapersProvider(candidate.areaId));
      }
      ref.invalidate(triageCandidatesProvider(candidate.areaId));
      ref.invalidate(pendingCountsByAreaProvider);
      if (!mounted) return;
      setState(() => _isMutating = false);

      final actionLabel = switch (decision) {
        CandidateDecision.included => assignedPriority == 1
            ? 'Included as Core Anchor (Tier 1 · Defining)'
            : 'Included as Peripheral / Partial (Tier 2 · Bridging)',
        CandidateDecision.excluded => excludeReason != null
            ? 'Excluded as Negative Boundary ($excludeReason)'
            : 'Excluded as Negative Boundary',
        CandidateDecision.deferred => 'Deferred',
        CandidateDecision.pending => 'Updated',
      };
      final paperTitle =
          _truncateTitle(candidate.work?.title ?? 'Untitled paper');

      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 4),
            content: Text('$actionLabel · "$paperTitle"'),
            action: SnackBarAction(
              label: 'Undo',
              onPressed: _undoLast,
            ),
          ),
        );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        final restoreAt = idx.clamp(0, _localDeck.length);
        _localDeck.insert(restoreAt, candidate);
        _undoStack.removeWhere(
          (_UndoEntry u) => u.candidate.id == candidate.id,
        );
        _isMutating = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to save triage decision: $e')),
      );
    } finally {
      if (mounted && _isMutating) {
        setState(() => _isMutating = false);
      }
    }
  }

  Future<void> _undoLast() async {
    if (_undoStack.isEmpty || _isMutating) return;
    HapticFeedback.lightImpact();
    ScaffoldMessenger.of(context).clearSnackBars();
    final last = _undoStack.removeLast();

    setState(() {
      final insertAt = last.previousIndex.clamp(0, _localDeck.length);
      _localDeck.insert(insertAt, last.candidate);
      _isMutating = true;
    });

    try {
      await ref.read(skimRepositoryProvider).updateCandidateDecision(
            candidateId: last.candidate.id,
            decision: CandidateDecision.pending,
            priority: last.candidate.priority,
          );
      if (last.decision == CandidateDecision.included) {
        ref.invalidate(includedPapersProvider(last.candidate.areaId));
      } else if (last.decision == CandidateDecision.excluded) {
        ref.invalidate(excludedPapersProvider(last.candidate.areaId));
      }
      if (last.assignedPriority == 1 || last.candidate.isPriority1) {
        ref.invalidate(seedPapersProvider(last.candidate.areaId));
      }
      ref.invalidate(triageCandidatesProvider(last.candidate.areaId));
      ref.invalidate(pendingCountsByAreaProvider);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(
            'Restored "${_truncateTitle(last.candidate.work?.title ?? 'paper', 38)}" to queue.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _localDeck.removeWhere(
          (AreaCandidate c) => c.id == last.candidate.id,
        );
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Undo failed: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _isMutating = false);
      }
    }
  }

  void _toggleExpandTopCard() {
    if (_localDeck.isEmpty) return;
    final id = _localDeck.first.id;
    setState(() {
      if (_expandedCardIds.contains(id)) {
        _expandedCardIds.remove(id);
      } else {
        _expandedCardIds.add(id);
      }
    });
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }
    if (_isEditableTextFocused()) {
      return KeyEventResult.ignored;
    }

    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.keyI) {
      if (!_isMutating && _localDeck.isNotEmpty) {
        _deckController.swipe(SwipeDirection.include);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.keyE) {
      if (!_isMutating && _localDeck.isNotEmpty) {
        _deckController.swipe(SwipeDirection.exclude);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.keyS) {
      if (!_isMutating && _localDeck.isNotEmpty) {
        _deckController.swipe(SwipeDirection.defer);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyP || key == LogicalKeyboardKey.digit1) {
      _includeAsSeedTopCard();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyZ) {
      _undoLast();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.space) {
      _toggleExpandTopCard();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _openUrl(Uri uri) async {
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open $uri')),
      );
    }
  }

  Future<void> _copyIdentifier(String value, String shortLabel) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text('Copied $shortLabel: $value'),
        ),
      );
  }

  Future<void> _triggerScanNow() async {
    if (_isTriggeringScan) return;
    setState(() => _isTriggeringScan = true);
    try {
      final response = await ref.read(skimRepositoryProvider).triggerPipeline(
            mode: 'run-daily',
            areaId: widget.area.id,
            lookbackDays: 14,
          );
      ref.read(pipelineActivityProvider.notifier).recordLaunch(
            areaId: widget.area.id,
            areaName: widget.area.name,
            mode: 'run-daily',
            label: 'Scanning (14 days)',
            dispatchResponse: response,
          );
      ref.invalidate(scanRunsProvider(widget.area.id));
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Scan triggered for "${widget.area.name}" (14 days) — '
              'new candidates will appear automatically.',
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
        setState(() => _isTriggeringScan = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final candidatesAsync = ref.watch(triageCandidatesProvider(widget.area.id));
    final institutionalSettings = ref.watch(institutionalSettingsProvider);
    final activeJob = ref.watch(areaPipelineJobProvider(widget.area.id));
    final showAndroidBell =
        ref.read(scanNotificationServiceProvider).isSupported;
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isWide = screenWidth >= 840;
    final isCompact = screenWidth < 600;

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerUp: (_) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _restoreKeyboardFocusIfSafe(),
        );
      },
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: _handleKeyEvent,
        child: candidatesAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (Object error, StackTrace stack) => _ErrorView(
            message: 'Could not load triage queue: $error',
            onRetry: () =>
                ref.invalidate(triageCandidatesProvider(widget.area.id)),
          ),
          data: (List<AreaCandidate> fresh) {
            _syncDeck(fresh);

            return RefreshIndicator(
              onRefresh: () async {
                _lastSnapshotIdentity = null;
                ref.invalidate(triageCandidatesProvider(widget.area.id));
                ref.invalidate(pendingCountsByAreaProvider);
                await ref.read(triageCandidatesProvider(widget.area.id).future);
              },
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) {
                  return Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: isCompact ? 12 : (isWide ? 32 : 16),
                      vertical: isCompact ? 8 : 16,
                    ),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 680),
                        child: Column(
                          children: <Widget>[
                            _buildHeaderBar(
                              theme,
                              skimColors,
                              isWide,
                              showNotificationBell: showAndroidBell,
                            ),
                            SizedBox(height: isCompact ? 8 : 12),
                            Expanded(
                              child: _localDeck.isEmpty
                                  ? _buildEmptyState(
                                      theme,
                                      skimColors,
                                      activeJob,
                                    )
                                  : SwipeCardDeck<AreaCandidate>(
                                      items: _localDeck,
                                      itemId: (AreaCandidate c) => c.id,
                                      onSwiped: _handleDecision,
                                      controller: _deckController,
                                      enableUpSwipe: !isCompact,
                                      cardBuilder: (
                                        BuildContext ctx,
                                        AreaCandidate candidate,
                                        bool isTopCard,
                                      ) {
                                        final proxyUri = institutionalSettings
                                            .proxyUriForWork(candidate.work);
                                        return _TriageCard(
                                          candidate: candidate,
                                          isTopCard: isTopCard,
                                          isCompact: isCompact,
                                          isExpanded: _expandedCardIds
                                              .contains(candidate.id),
                                          onToggleExpand: isTopCard
                                              ? _toggleExpandTopCard
                                              : null,
                                          onOpenUrl: _openUrl,
                                          onCopyIdentifier: _copyIdentifier,
                                          proxyUri: proxyUri,
                                          proxyButtonLabel:
                                              institutionalSettings
                                                  .openButtonLabel,
                                        );
                                      },
                                    ),
                            ),
                            SizedBox(height: isCompact ? 8 : 12),
                            if (_localDeck.isNotEmpty) ...<Widget>[
                              _buildExcludeReasonChips(
                                theme,
                                skimColors,
                                isCompact: isCompact,
                              ),
                              SizedBox(height: isCompact ? 8 : 12),
                            ],
                            _buildActionBar(
                              theme,
                              skimColors,
                              isWide,
                              isCompact: isCompact,
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildHeaderBar(
    ThemeData theme,
    SkimColors skimColors,
    bool isWide, {
    bool showNotificationBell = false,
  }) {
    final count = _localDeck.length;
    final reviewedCount = _undoStack.length;
    final canUndo = reviewedCount > 0 && !_isMutating;
    final dotColor =
        count > 0 ? theme.colorScheme.primary : skimColors.include;

    return Row(
      children: <Widget>[
        Flexible(
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: skimColors.elevatedBg,
                  borderRadius: const BorderRadius.all(Radius.circular(999)),
                  border: Border.all(color: skimColors.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: dotColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '$count',
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontFamily: SkimTheme.monoFontFamily,
                        fontFeatures: const <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'to review',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: skimColors.subtleText,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              if (reviewedCount > 0)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: skimColors.include.withValues(alpha: 0.08),
                    borderRadius: const BorderRadius.all(Radius.circular(999)),
                    border: Border.all(
                      color: skimColors.include.withValues(alpha: 0.28),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.check_rounded,
                        size: 13,
                        color: skimColors.include,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '$reviewedCount',
                        style: theme.textTheme.labelMedium?.copyWith(
                          fontFamily: SkimTheme.monoFontFamily,
                          fontFeatures: const <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                          fontWeight: FontWeight.w700,
                          color: skimColors.include,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'reviewed',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: skimColors.subtleText,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          onPressed: canUndo ? _undoLast : null,
          style: OutlinedButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            side: BorderSide(
              color: canUndo
                  ? theme.colorScheme.primary.withValues(alpha: 0.45)
                  : skimColors.border,
            ),
          ),
          icon: const Icon(Icons.undo_rounded, size: 17),
          label: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Text('Undo'),
              if (isWide) ...<Widget>[
                const SizedBox(width: 6),
                _KbdBadge(
                  keyLabel: 'Z',
                  skimColors: skimColors,
                  enabled: canUndo,
                ),
              ],
            ],
          ),
        ),
        if (showNotificationBell) ...<Widget>[
          const SizedBox(width: 2),
          IconButton(
            tooltip: 'Scan notifications',
            onPressed: () => ScanNotificationsSheet.show(context),
            icon: const Icon(Icons.notifications_outlined),
          ),
        ],
        const SizedBox(width: 2),
        IconButton(
          tooltip: 'Refresh queue',
          onPressed: () {
            _lastSnapshotIdentity = null;
            ref.invalidate(triageCandidatesProvider(widget.area.id));
            ref.invalidate(pendingCountsByAreaProvider);
          },
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    );
  }

  Widget _buildExcludeReasonChips(
    ThemeData theme,
    SkimColors skimColors, {
    bool isCompact = false,
  }) {
    final isArmed = _selectedExcludeReason != null;
    final chipWidgets = <Widget>[
      CorpusTierBadge(
        tier: CorpusTier.negativeBoundary,
        compact: true,
        labelOverride: isCompact
            ? (isArmed ? 'NB armed:' : 'NB:')
            : (isArmed ? 'Negative Boundary armed:' : 'Negative Boundary:'),
      ),
      for (final reason in _excludeReasons)
        if (_selectedExcludeReason == reason)
          InputChip(
            label: Text(reason),
            tooltip:
                'Tag as "$reason" (${CorpusTier.negativeBoundary.fullLabel})',
            selected: true,
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
            selectedColor: skimColors.exclude.withValues(alpha: 0.14),
            side: BorderSide(
              color: skimColors.exclude.withValues(alpha: 0.65),
              width: 1.2,
            ),
            labelStyle: theme.textTheme.labelMedium?.copyWith(
              color: skimColors.exclude,
              fontWeight: FontWeight.w700,
            ),
            deleteIcon: Icon(
              Icons.close_rounded,
              size: 15,
              color: skimColors.exclude,
            ),
            deleteButtonTooltipMessage: 'Clear exclude tag',
            onDeleted: () {
              HapticFeedback.selectionClick();
              setState(() => _selectedExcludeReason = null);
            },
            onPressed: () {
              HapticFeedback.selectionClick();
              setState(() => _selectedExcludeReason = null);
            },
          )
        else
          ChoiceChip(
            label: Text(reason),
            tooltip:
                'Tag as "$reason" (${CorpusTier.negativeBoundary.fullLabel})',
            selected: false,
            visualDensity: VisualDensity.compact,
            onSelected: (bool selected) {
              HapticFeedback.selectionClick();
              setState(() {
                _selectedExcludeReason = selected ? reason : null;
              });
            },
          ),
    ];

    if (isCompact) {
      return SizedBox(
        height: 36,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: <Widget>[
              for (int i = 0; i < chipWidgets.length; i++) ...<Widget>[
                if (i > 0) const SizedBox(width: 6),
                chipWidgets[i],
              ],
            ],
          ),
        ),
      );
    }

    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 6,
      children: chipWidgets,
    );
  }

  Widget _buildActionBar(
    ThemeData theme,
    SkimColors skimColors,
    bool isWide, {
    bool isCompact = false,
  }) {
    final disabled = _localDeck.isEmpty || _isMutating;
    final armedReason = _selectedExcludeReason;
    final hasArmedExclude = armedReason != null && !disabled;

    if (isCompact) {
      return Row(
        children: <Widget>[
          Expanded(
            child: _MobileDockButton(
              icon: Icons.close_rounded,
              label: 'Exclude',
              color: skimColors.exclude,
              isHighlighted: hasArmedExclude,
              tooltip: hasArmedExclude
                  ? 'Exclude as "$armedReason"'
                  : CorpusTier.negativeBoundary.tooltipMessage,
              onPressed: disabled
                  ? null
                  : () => _deckController.swipe(SwipeDirection.exclude),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _MobileDockButton(
              icon: Icons.schedule_rounded,
              label: 'Defer',
              color: skimColors.defer,
              tooltip: 'Defer decision for later review',
              onPressed: disabled
                  ? null
                  : () => _deckController.swipe(SwipeDirection.defer),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _MobileDockButton(
              icon: Icons.check_rounded,
              label: 'T2',
              color: skimColors.include,
              tooltip: CorpusTier.peripheralBridging.tooltipMessage,
              onPressed: disabled
                  ? null
                  : () => _deckController.swipe(SwipeDirection.include),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _MobileDockButton(
              icon: Icons.star_rounded,
              label: 'T1 Core',
              color: skimColors.defer,
              tooltip: CorpusTier.coreAnchor.tooltipMessage,
              onPressed: disabled ? null : _includeAsSeedTopCard,
            ),
          ),
        ],
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 10,
          runSpacing: 8,
          children: <Widget>[
            _DeckActionButton(
              icon: Icons.close_rounded,
              label: 'Exclude',
              shortcutKey: isWide ? '←' : null,
              color: skimColors.exclude,
              skimColors: skimColors,
              tooltip: hasArmedExclude
                  ? 'Exclude as "$armedReason"\n${CorpusTier.negativeBoundary.tooltipMessage}'
                  : CorpusTier.negativeBoundary.tooltipMessage,
              isHighlighted: hasArmedExclude,
              onPressed: disabled
                  ? null
                  : () => _deckController.swipe(SwipeDirection.exclude),
            ),
            _DeckActionButton(
              icon: Icons.schedule_rounded,
              label: 'Defer',
              shortcutKey: isWide ? '↑' : null,
              color: skimColors.defer,
              skimColors: skimColors,
              tooltip: 'Defer decision and keep in queue for later review',
              onPressed: disabled
                  ? null
                  : () => _deckController.swipe(SwipeDirection.defer),
            ),
            _DeckActionButton(
              icon: Icons.check_rounded,
              label: 'Peripheral (T2)',
              shortcutKey: isWide ? '→' : null,
              color: skimColors.include,
              skimColors: skimColors,
              tooltip: CorpusTier.peripheralBridging.tooltipMessage,
              onPressed: disabled
                  ? null
                  : () => _deckController.swipe(SwipeDirection.include),
            ),
            _DeckActionButton(
              icon: Icons.star_rounded,
              label: 'Core Anchor (T1)',
              shortcutKey: isWide ? 'P' : null,
              color: skimColors.defer,
              skimColors: skimColors,
              tooltip: CorpusTier.coreAnchor.tooltipMessage,
              onPressed: disabled ? null : _includeAsSeedTopCard,
            ),
          ],
        ),
        if (isWide) ...<Widget>[
          const SizedBox(height: 10),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 12,
            runSpacing: 6,
            children: <Widget>[
              _ShortcutHint(
                keyLabel: '←',
                actionLabel: 'Negative Boundary',
                tooltip: CorpusTier.negativeBoundary.tooltipMessage,
                skimColors: skimColors,
              ),
              _ShortcutHint(
                keyLabel: '↑',
                actionLabel: 'Defer',
                skimColors: skimColors,
              ),
              _ShortcutHint(
                keyLabel: '→',
                actionLabel: 'Peripheral (T2)',
                tooltip: CorpusTier.peripheralBridging.tooltipMessage,
                skimColors: skimColors,
              ),
              _ShortcutHint(
                keyLabel: 'P',
                actionLabel: 'Core Anchor (T1)',
                tooltip: CorpusTier.coreAnchor.tooltipMessage,
                skimColors: skimColors,
              ),
              _ShortcutHint(
                keyLabel: 'Space',
                actionLabel: 'Abstract',
                skimColors: skimColors,
              ),
              _ShortcutHint(
                keyLabel: 'Z',
                actionLabel: 'Undo',
                skimColors: skimColors,
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildEmptyState(
    ThemeData theme,
    SkimColors skimColors,
    ActivePipelineJob? activeJob,
  ) {
    final isScanRunning =
        activeJob != null && activeJob.isRunning && activeJob.isScanLike;
    final isScanCompleted =
        activeJob != null && activeJob.isCompleted && activeJob.isScanLike;
    final runningJobLabel = isScanRunning ? activeJob.label : '';
    final completedSummary = isScanCompleted ? activeJob.completionSummary : null;
    final workflowUri = activeJob?.workflowUrl != null
        ? Uri.tryParse(activeJob!.workflowUrl!)
        : null;
    final scanBusy = _isTriggeringScan || isScanRunning;

    final areas =
        ref.watch(areasProvider).valueOrNull ?? const <ScientificArea>[];
    final pendingByArea = ref.watch(pendingCountsByAreaProvider).valueOrNull ??
        const <String, int>{};
    ScientificArea? nextAreaWithPending;
    var nextAreaPendingCount = 0;
    for (final candidateArea in areas) {
      if (candidateArea.id == widget.area.id) continue;
      final count = pendingByArea[candidateArea.id] ?? 0;
      if (count > nextAreaPendingCount) {
        nextAreaPendingCount = count;
        nextAreaWithPending = candidateArea;
      }
    }

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: <Widget>[
        const SizedBox(height: 48),
        Center(
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    isScanRunning
                        ? Icons.radar_rounded
                        : Icons.task_alt_rounded,
                    size: 52,
                    color: isScanRunning ? skimColors.info : skimColors.include,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    isScanRunning ? 'Scanning for new papers' : 'All caught up',
                    style: theme.textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    isScanRunning
                        ? 'A discovery scan is running for "${widget.area.name}". '
                            'New candidates will appear here automatically once finished.'
                        : 'No pending papers remain in "${widget.area.name}". '
                            'Run a quick 14-day scan now or check back after the next daily scan.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: skimColors.subtleText,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  if (isScanRunning) ...<Widget>[
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: skimColors.info.withValues(alpha: 0.09),
                        borderRadius: const BorderRadius.all(
                          Radius.circular(12),
                        ),
                        border: Border.all(
                          color: skimColors.info.withValues(alpha: 0.34),
                        ),
                      ),
                      child: Wrap(
                        spacing: 10,
                        runSpacing: 6,
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: skimColors.info,
                            ),
                          ),
                          Text(
                            runningJobLabel,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: skimColors.info,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (workflowUri != null)
                            InkWell(
                              onTap: () => _openUrl(workflowUri),
                              borderRadius: const BorderRadius.all(
                                Radius.circular(6),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 2,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Text(
                                      'Actions',
                                      style:
                                          theme.textTheme.labelSmall?.copyWith(
                                        color: skimColors.info,
                                        decoration: TextDecoration.underline,
                                      ),
                                    ),
                                    const SizedBox(width: 2),
                                    Icon(
                                      Icons.open_in_new_rounded,
                                      size: 12,
                                      color: skimColors.info,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ] else if (completedSummary != null) ...<Widget>[
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: skimColors.include.withValues(alpha: 0.09),
                        borderRadius: const BorderRadius.all(
                          Radius.circular(12),
                        ),
                        border: Border.all(
                          color: skimColors.include.withValues(alpha: 0.32),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            Icons.check_circle_outline_rounded,
                            size: 16,
                            color: skimColors.include,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              completedSummary,
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: skimColors.include,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: <Widget>[
                      if (nextAreaWithPending != null)
                        FilledButton.icon(
                          onPressed: () {
                            ref
                                .read(selectedAreaIdProvider.notifier)
                                .select(nextAreaWithPending!.id);
                            ref.read(selectedPaperWorkIdProvider.notifier).state =
                                null;
                          },
                          icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                          label: Text(
                            'Review $nextAreaPendingCount pending in "${_truncateTitle(nextAreaWithPending.name, 26)}"',
                          ),
                        ),
                      FilledButton.icon(
                        onPressed: scanBusy ? null : _triggerScanNow,
                        icon: scanBusy
                            ? const SizedBox(
                                width: 15,
                                height: 15,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.radar_outlined, size: 18),
                        label: Text(
                          isScanRunning
                              ? 'Scanning...'
                              : _isTriggeringScan
                                  ? 'Triggering...'
                                  : 'Scan now',
                        ),
                      ),
                      if (_undoStack.isNotEmpty)
                        OutlinedButton.icon(
                          onPressed: _isMutating ? null : _undoLast,
                          icon: const Icon(Icons.undo_rounded),
                          label: const Text('Undo last'),
                        ),
                      FilledButton.tonalIcon(
                        onPressed: () {
                          ref.read(activeTabIndexProvider.notifier).state = 1;
                        },
                        icon: const Icon(Icons.library_books_outlined),
                        label: const Text('View included papers'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _TriageCard extends StatelessWidget {
  const _TriageCard({
    required this.candidate,
    required this.isTopCard,
    required this.isExpanded,
    this.isCompact = false,
    this.onToggleExpand,
    required this.onOpenUrl,
    required this.onCopyIdentifier,
    this.proxyUri,
    this.proxyButtonLabel,
  });

  final AreaCandidate candidate;
  final bool isTopCard;
  final bool isExpanded;
  final bool isCompact;
  final VoidCallback? onToggleExpand;
  final void Function(Uri uri) onOpenUrl;
  final void Function(String value, String shortLabel) onCopyIdentifier;
  final Uri? proxyUri;
  final String? proxyButtonLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final skimColors = SkimColors.of(context);
    final work = candidate.work;
    final publishedAt = work?.publishedAt;
    final published =
        publishedAt != null ? DateFormat.yMMMd().format(publishedAt) : null;
    final venue = work?.venue;
    final abstractText = work?.abstractText;
    final tldr = candidate.tldr;
    final matchRationale = candidate.matchRationale;
    final primaryUrl = work?.primaryUrl;
    final copyableId = _copyableWorkIdentifier(work);

    final tldrSurface = Color.alphaBlend(
      theme.colorScheme.primary.withValues(alpha: isDark ? 0.13 : 0.07),
      skimColors.elevatedBg,
    );

    return Card(
      color: skimColors.cardBg,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(14)),
        side: BorderSide(
          color: isTopCard ? skimColors.glowBorder : skimColors.border,
          width: isTopCard ? 1.4 : 1.0,
        ),
      ),
      child: Padding(
        padding: EdgeInsets.all(isCompact ? 16 : 22),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  if (candidate.relevanceScore != null)
                    ScoreBadge(
                      label: 'Match',
                      score: candidate.relevanceScore!,
                    ),
                  if (candidate.isPriority1)
                    const CorpusTierBadge(
                      tier: CorpusTier.coreAnchor,
                      compact: true,
                    ),
                  for (final channel in candidate.discoveryChannels)
                    ChannelBadge(channel: channel),
                ],
              ),
              SizedBox(height: isCompact ? 10 : 14),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: SelectableText(
                      work?.title ?? 'Untitled paper',
                      style: isCompact
                          ? theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                              height: 1.25,
                            )
                          : theme.textTheme.headlineSmall,
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: 'Copy title',
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    onPressed: () => onCopyIdentifier(
                      work?.title ?? 'Untitled paper',
                      'title',
                    ),
                    icon: Icon(
                      Icons.content_copy_rounded,
                      color: skimColors.subtleText,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                work?.formattedAuthors ?? 'Unknown authors',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: skimColors.subtleText,
                ),
              ),
              if ((venue != null && venue.isNotEmpty) ||
                  published != null) ...<Widget>[
                const SizedBox(height: 4),
                Text(
                  <String>[
                    if (venue != null && venue.isNotEmpty) venue,
                    if (published != null) published,
                  ].join('  ·  '),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: skimColors.subtleText,
                  ),
                ),
              ],
              if (tldr != null && tldr.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 16),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: tldrSurface,
                    borderRadius: const BorderRadius.all(Radius.circular(12)),
                    border: Border.all(
                      color: theme.colorScheme.primary.withValues(
                        alpha: isDark ? 0.32 : 0.20,
                      ),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Icon(
                            Icons.bolt_rounded,
                            size: 14,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'TL;DR',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.primary,
                              fontFamily: SkimTheme.monoFontFamily,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.0,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        tldr,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: theme.colorScheme.onSurface,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (matchRationale != null &&
                  matchRationale.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: skimColors.elevatedBg,
                    borderRadius: const BorderRadius.all(Radius.circular(12)),
                    border: Border.all(color: skimColors.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Icon(
                            Icons.auto_awesome_outlined,
                            size: 14,
                            color: skimColors.frontier,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'WHY IT MATCHES',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: skimColors.frontier,
                              fontFamily: SkimTheme.monoFontFamily,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.9,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        matchRationale,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurface,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 14),
              const Divider(),
              const SizedBox(height: 10),
              if (abstractText != null &&
                  abstractText.trim().isNotEmpty) ...<Widget>[
                Row(
                  children: <Widget>[
                    Text(
                      'Abstract',
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    if (onToggleExpand != null)
                      TextButton.icon(
                        onPressed: onToggleExpand,
                        icon: Icon(
                          isExpanded ? Icons.expand_less : Icons.expand_more,
                          size: 18,
                        ),
                        label: Text(isExpanded ? 'Collapse' : 'Expand'),
                      ),
                  ],
                ),
                Text(
                  abstractText,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: skimColors.subtleText,
                  ),
                  maxLines: isExpanded ? null : 5,
                  overflow:
                      isExpanded ? TextOverflow.visible : TextOverflow.ellipsis,
                ),
              ] else
                Text(
                  'No abstract available.',
                  style: theme.textTheme.bodySmall,
                ),
              if (primaryUrl != null ||
                  proxyUri != null ||
                  copyableId != null) ...<Widget>[
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    if (primaryUrl != null)
                      OutlinedButton.icon(
                        onPressed: () => onOpenUrl(primaryUrl),
                        icon: const Icon(Icons.open_in_new_rounded, size: 16),
                        label: Text(
                          work?.doi != null
                              ? 'Open DOI'
                              : work?.arxivId != null
                                  ? 'Open arXiv'
                                  : 'Open paper',
                        ),
                      ),
                    if (proxyUri != null)
                      OutlinedButton.icon(
                        onPressed: () => onOpenUrl(proxyUri!),
                        icon: const Icon(
                          Icons.account_balance_outlined,
                          size: 16,
                        ),
                        label: Text(proxyButtonLabel ?? 'Open via Library'),
                      ),
                    if (copyableId != null)
                      OutlinedButton.icon(
                        onPressed: () => onCopyIdentifier(
                          copyableId.value,
                          copyableId.shortLabel,
                        ),
                        icon: const Icon(Icons.content_copy_rounded, size: 15),
                        label: Text('Copy ${copyableId.shortLabel}'),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _MobileDockButton extends StatelessWidget {
  const _MobileDockButton({
    required this.icon,
    required this.label,
    required this.color,
    required this.onPressed,
    this.tooltip,
    this.isHighlighted = false,
  });

  final IconData icon;
  final String label;
  final Color color;
  final String? tooltip;
  final bool isHighlighted;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final effectiveColor = enabled ? color : color.withValues(alpha: 0.35);

    final button = SizedBox(
      height: 52,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          foregroundColor: effectiveColor,
          backgroundColor: isHighlighted && enabled
              ? color.withValues(alpha: 0.14)
              : color.withValues(alpha: enabled ? 0.05 : 0.0),
          side: BorderSide(
            color: isHighlighted && enabled
                ? color.withValues(alpha: 0.85)
                : effectiveColor.withValues(alpha: 0.50),
            width: isHighlighted && enabled ? 1.5 : 1.0,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(14)),
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Icon(icon, size: 19),
            const SizedBox(height: 2),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
    if (tooltip != null && tooltip!.isNotEmpty) {
      return Tooltip(message: tooltip!, child: button);
    }
    return button;
  }
}

class _DeckActionButton extends StatelessWidget {
  const _DeckActionButton({
    required this.icon,
    required this.label,
    required this.color,
    required this.skimColors,
    required this.onPressed,
    this.shortcutKey,
    this.tooltip,
    this.isHighlighted = false,
  });

  final IconData icon;
  final String label;
  final String? shortcutKey;
  final String? tooltip;
  final bool isHighlighted;
  final Color color;
  final SkimColors skimColors;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final effectiveColor = enabled ? color : color.withValues(alpha: 0.35);

    final button = OutlinedButton.icon(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: effectiveColor,
        backgroundColor:
            isHighlighted && enabled ? color.withValues(alpha: 0.13) : null,
        side: BorderSide(
          color: isHighlighted && enabled
              ? color.withValues(alpha: 0.85)
              : effectiveColor.withValues(alpha: 0.55),
          width: isHighlighted && enabled ? 1.5 : 1.0,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(14)),
        ),
      ),
      icon: Icon(icon, size: 19),
      label: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(label),
          if (shortcutKey != null) ...<Widget>[
            const SizedBox(width: 7),
            _KbdBadge(
              keyLabel: shortcutKey!,
              skimColors: skimColors,
              accentColor: effectiveColor,
              enabled: enabled,
            ),
          ],
        ],
      ),
    );
    if (tooltip != null && tooltip!.isNotEmpty) {
      return Tooltip(message: tooltip!, child: button);
    }
    return button;
  }
}

class _KbdBadge extends StatelessWidget {
  const _KbdBadge({
    required this.keyLabel,
    required this.skimColors,
    this.accentColor,
    this.enabled = true,
  });

  final String keyLabel;
  final SkimColors skimColors;
  final Color? accentColor;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final textColor = accentColor ??
        (enabled
            ? skimColors.subtleText
            : skimColors.subtleText.withValues(alpha: 0.45));

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: skimColors.elevatedBg.withValues(alpha: enabled ? 0.9 : 0.45),
        borderRadius: const BorderRadius.all(Radius.circular(5)),
        border: Border.all(
          color: accentColor != null
              ? accentColor!.withValues(alpha: 0.35)
              : skimColors.border,
        ),
      ),
      child: Text(
        keyLabel,
        style: TextStyle(
          fontFamily: SkimTheme.monoFontFamily,
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          height: 1.1,
          color: textColor,
        ),
      ),
    );
  }
}

class _ShortcutHint extends StatelessWidget {
  const _ShortcutHint({
    required this.keyLabel,
    required this.actionLabel,
    required this.skimColors,
    this.tooltip,
  });

  final String keyLabel;
  final String actionLabel;
  final SkimColors skimColors;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _KbdBadge(keyLabel: keyLabel, skimColors: skimColors),
        const SizedBox(width: 4),
        Text(
          actionLabel,
          style: TextStyle(
            fontSize: 11.5,
            color: skimColors.subtleText,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
    final trimmedTooltip = tooltip?.trim();
    if (trimmedTooltip != null && trimmedTooltip.isNotEmpty) {
      return Tooltip(
        message: trimmedTooltip,
        child: row,
      );
    }
    return row;
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final skimColors = SkimColors.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.error_outline, size: 42, color: skimColors.exclude),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 14),
            FilledButton.tonal(
              onPressed: onRetry,
              child: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }
}

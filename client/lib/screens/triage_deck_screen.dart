import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../widgets/status_badges.dart';
import '../widgets/swipe_card_deck.dart';

const List<String> _excludeReasons = <String>[
  'off-topic',
  'low novelty',
  'methods mismatch',
  'already read',
];

const Color _seedGold = Color(0xFFD97706);

class _UndoEntry {
  const _UndoEntry({
    required this.candidate,
    required this.previousIndex,
    required this.assignedPriority,
  });

  final AreaCandidate candidate;
  final int previousIndex;
  final int? assignedPriority;
}

class TriageDeckScreen extends ConsumerStatefulWidget {
  const TriageDeckScreen({super.key, required this.area});

  final ScientificArea area;

  @override
  ConsumerState<TriageDeckScreen> createState() => _TriageDeckScreenState();
}

class _TriageDeckScreenState extends ConsumerState<TriageDeckScreen> {
  final SwipeCardController _deckController = SwipeCardController();
  final FocusNode _focusNode = FocusNode();

  List<AreaCandidate> _localDeck = <AreaCandidate>[];
  String? _loadedAreaId;
  Object? _lastSnapshotIdentity;
  final List<_UndoEntry> _undoStack = <_UndoEntry>[];
  final Set<String> _expandedCardIds = <String>{};
  String? _selectedExcludeReason;
  int? _pendingPriorityOverride;
  bool _isMutating = false;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  void _syncDeck(List<AreaCandidate> fresh) {
    final areaChanged = _loadedAreaId != widget.area.id;
    if (areaChanged || !identical(_lastSnapshotIdentity, fresh)) {
      _loadedAreaId = widget.area.id;
      _lastSnapshotIdentity = fresh;
      _localDeck = List<AreaCandidate>.from(fresh);
      if (areaChanged) {
        _undoStack.clear();
        _expandedCardIds.clear();
        _selectedExcludeReason = null;
        _pendingPriorityOverride = null;
      }
    }
  }

  void _includeAsSeedTopCard() {
    if (_localDeck.isEmpty || _isMutating) return;
    _pendingPriorityOverride = 1;
    _deckController.swipe(SwipeDirection.include);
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

    final idx = _localDeck.indexWhere((AreaCandidate c) => c.id == candidate.id);
    if (idx < 0) return;

    setState(() {
      _localDeck.removeAt(idx);
      _undoStack.add(
        _UndoEntry(
          candidate: candidate,
          previousIndex: idx,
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
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        final restoreAt = idx.clamp(0, _localDeck.length);
        _localDeck.insert(restoreAt, candidate);
        _undoStack.removeWhere((_UndoEntry u) => u.candidate.id == candidate.id);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to save triage decision: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _isMutating = false);
      }
    }
  }

  Future<void> _undoLast() async {
    if (_undoStack.isEmpty || _isMutating) return;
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
      ref.invalidate(includedPapersProvider(last.candidate.areaId));
      if (last.assignedPriority == 1 || last.candidate.isPriority1) {
        ref.invalidate(seedPapersProvider(last.candidate.areaId));
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _localDeck.removeWhere((AreaCandidate c) => c.id == last.candidate.id);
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

    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.keyI) {
      _deckController.swipe(SwipeDirection.include);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.keyE) {
      _deckController.swipe(SwipeDirection.exclude);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.keyS) {
      _deckController.swipe(SwipeDirection.defer);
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

  @override
  Widget build(BuildContext context) {
    final candidatesAsync = ref.watch(triageCandidatesProvider(widget.area.id));
    final theme = Theme.of(context);
    final isWide = MediaQuery.sizeOf(context).width >= 840;

    return Focus(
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
              await ref.read(triageCandidatesProvider(widget.area.id).future);
            },
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                return Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: isWide ? 32 : 16,
                    vertical: 16,
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 680),
                      child: Column(
                        children: <Widget>[
                          _buildHeaderBar(theme),
                          const SizedBox(height: 12),
                          Expanded(
                            child: _localDeck.isEmpty
                                ? _buildEmptyState(theme)
                                : SwipeCardDeck<AreaCandidate>(
                                    items: _localDeck,
                                    itemId: (AreaCandidate c) => c.id,
                                    onSwiped: _handleDecision,
                                    controller: _deckController,
                                    cardBuilder: (
                                      BuildContext ctx,
                                      AreaCandidate candidate,
                                      bool isTopCard,
                                    ) {
                                      return _TriageCard(
                                        candidate: candidate,
                                        isExpanded: _expandedCardIds
                                            .contains(candidate.id),
                                        onToggleExpand: isTopCard
                                            ? _toggleExpandTopCard
                                            : null,
                                        onOpenUrl: _openUrl,
                                      );
                                    },
                                  ),
                          ),
                          const SizedBox(height: 12),
                          if (_localDeck.isNotEmpty) ...<Widget>[
                            _buildExcludeReasonChips(theme),
                            const SizedBox(height: 12),
                          ],
                          _buildActionBar(theme, isWide),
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
    );
  }

  Widget _buildHeaderBar(ThemeData theme) {
    return Row(
      children: <Widget>[
        Text(
          '${_localDeck.length} to review',
          style: theme.textTheme.titleMedium,
        ),
        const Spacer(),
        if (_undoStack.isNotEmpty)
          TextButton.icon(
            onPressed: _isMutating ? null : _undoLast,
            icon: const Icon(Icons.undo, size: 18),
            label: const Text('Undo (Z)'),
          ),
        IconButton(
          tooltip: 'Refresh queue',
          onPressed: () {
            _lastSnapshotIdentity = null;
            ref.invalidate(triageCandidatesProvider(widget.area.id));
          },
          icon: const Icon(Icons.refresh),
        ),
      ],
    );
  }

  Widget _buildExcludeReasonChips(ThemeData theme) {
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 8,
      runSpacing: 6,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            'Exclude tag:',
            style: theme.textTheme.bodySmall,
          ),
        ),
        for (final reason in _excludeReasons)
          ChoiceChip(
            label: Text(reason),
            selected: _selectedExcludeReason == reason,
            visualDensity: VisualDensity.compact,
            onSelected: (bool selected) {
              setState(() {
                _selectedExcludeReason = selected ? reason : null;
              });
            },
          ),
      ],
    );
  }

  Widget _buildActionBar(ThemeData theme, bool isWide) {
    final disabled = _localDeck.isEmpty;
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
              label: isWide ? 'Exclude (E)' : 'Exclude',
              color: SkimTheme.excludeRed,
              onPressed: disabled
                  ? null
                  : () => _deckController.swipe(SwipeDirection.exclude),
            ),
            _DeckActionButton(
              icon: Icons.watch_later_outlined,
              label: isWide ? 'Defer (S)' : 'Defer',
              color: SkimTheme.deferAmber,
              onPressed: disabled
                  ? null
                  : () => _deckController.swipe(SwipeDirection.defer),
            ),
            _DeckActionButton(
              icon: Icons.check_rounded,
              label: isWide ? 'Include (I)' : 'Include',
              color: SkimTheme.includeGreen,
              onPressed: disabled
                  ? null
                  : () => _deckController.swipe(SwipeDirection.include),
            ),
            _DeckActionButton(
              icon: Icons.star_rounded,
              label: 'Seed (P1)',
              color: _seedGold,
              onPressed: disabled ? null : _includeAsSeedTopCard,
            ),
          ],
        ),
        if (isWide) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            'Shortcuts: ←/E Exclude  ·  ↑/S Defer  ·  →/I Include  ·  Space Abstract  ·  Z Undo',
            style: theme.textTheme.bodySmall,
            textAlign: TextAlign.center,
          ),
        ],
      ],
    );
  }

  Widget _buildEmptyState(ThemeData theme) {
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
                    Icons.task_alt_rounded,
                    size: 52,
                    color: SkimTheme.includeGreen.withValues(alpha: 0.9),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'All caught up',
                    style: theme.textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'No pending papers remain in "${widget.area.name}". '
                    'Check back after the next daily scan or pull to refresh.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 18),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: <Widget>[
                      if (_undoStack.isNotEmpty)
                        OutlinedButton.icon(
                          onPressed: _undoLast,
                          icon: const Icon(Icons.undo),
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
    required this.isExpanded,
    this.onToggleExpand,
    required this.onOpenUrl,
  });

  final AreaCandidate candidate;
  final bool isExpanded;
  final VoidCallback? onToggleExpand;
  final void Function(Uri uri) onOpenUrl;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final work = candidate.work;
    final publishedAt = work?.publishedAt;
    final published =
        publishedAt != null ? DateFormat.yMMMd().format(publishedAt) : null;
    final venue = work?.venue;
    final abstractText = work?.abstractText;
    final tldr = candidate.tldr;
    final matchRationale = candidate.matchRationale;
    final primaryUrl = work?.primaryUrl;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(22),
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
                    const StatusPill(
                      label: 'P1 Seed',
                      color: _seedGold,
                      icon: Icons.star_rounded,
                      compact: true,
                    ),
                  for (final channel in candidate.discoveryChannels)
                    ChannelBadge(channel: channel),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                work?.title ?? 'Untitled paper',
                style: theme.textTheme.headlineSmall,
              ),
              const SizedBox(height: 8),
              Text(
                work?.formattedAuthors ?? 'Unknown authors',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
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
                  style: theme.textTheme.bodySmall,
                ),
              ],
              if (tldr != null && tldr.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 16),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer
                        .withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'TL;DR',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.8,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        tldr,
                        style: theme.textTheme.bodyLarge,
                      ),
                    ],
                  ),
                ),
              ],
              if (matchRationale != null &&
                  matchRationale.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 12),
                Text(
                  'Why it matches',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  matchRationale,
                  style: theme.textTheme.bodyMedium,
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
                    color: theme.colorScheme.onSurfaceVariant,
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
              if (primaryUrl != null) ...<Widget>[
                const SizedBox(height: 14),
                OutlinedButton.icon(
                  onPressed: () => onOpenUrl(primaryUrl),
                  icon: const Icon(Icons.open_in_new, size: 16),
                  label: Text(
                    work?.doi != null
                        ? 'Open DOI'
                        : work?.arxivId != null
                            ? 'Open arXiv'
                            : 'Open paper',
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _DeckActionButton extends StatelessWidget {
  const _DeckActionButton({
    required this.icon,
    required this.label,
    required this.color,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final effectiveColor = enabled ? color : color.withValues(alpha: 0.35);

    return OutlinedButton.icon(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: effectiveColor,
        side: BorderSide(color: effectiveColor.withValues(alpha: 0.55)),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      icon: Icon(icon, size: 20),
      label: Text(label),
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(Icons.error_outline, size: 42, color: SkimTheme.excludeRed),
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

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../widgets/area_questions_dialog.dart';

const List<String> _kStarterPrompts = <String>[
  'What are the biggest breakthroughs in our seed papers?',
  'Where do our papers agree or contradict each other?',
  'What high-impact experiment or question should we explore next?',
];

Future<void> _copyMarkdownToClipboard(
  BuildContext context, {
  required String text,
  required String confirmationMessage,
}) async {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return;
  final messenger = ScaffoldMessenger.of(context);
  await Clipboard.setData(ClipboardData(text: trimmed));
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(confirmationMessage),
        duration: const Duration(seconds: 2),
      ),
    );
}

/// Combined Area-Wide Synthesis overview and interactive grounded Area Chat.
class AreaSynthesisScreen extends StatelessWidget {
  const AreaSynthesisScreen({super.key, required this.area});

  final ScientificArea area;

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 960;
    final skimColors = SkimColors.of(context);
    final synthesisPane = _SynthesisOverviewPane(
      key: ValueKey<String>('synthesis_${area.id}'),
      area: area,
    );
    final chatPane = _AreaChatPane(
      key: ValueKey<String>('chat_${area.id}'),
      area: area,
    );

    if (isWide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(flex: 5, child: synthesisPane),
          VerticalDivider(width: 1, color: skimColors.border),
          Expanded(flex: 5, child: chatPane),
        ],
      );
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return DefaultTabController(
      length: 2,
      child: Column(
        children: <Widget>[
          Material(
            color: skimColors.cardBg,
            child: TabBar(
              labelColor: scheme.primary,
              unselectedLabelColor: skimColors.subtleText,
              indicatorColor: scheme.primary,
              tabs: const <Tab>[
                Tab(
                  icon: Icon(Icons.auto_awesome_outlined, size: 18),
                  text: 'Synthesis',
                ),
                Tab(
                  icon: Icon(Icons.forum_outlined, size: 18),
                  text: 'Chat',
                ),
              ],
            ),
          ),
          Divider(height: 1, color: skimColors.border),
          Expanded(
            child: TabBarView(
              children: <Widget>[synthesisPane, chatPane],
            ),
          ),
        ],
      ),
    );
  }
}

class _SynthesisOverviewPane extends ConsumerStatefulWidget {
  const _SynthesisOverviewPane({super.key, required this.area});

  final ScientificArea area;

  @override
  ConsumerState<_SynthesisOverviewPane> createState() =>
      _SynthesisOverviewPaneState();
}

class _SynthesisOverviewPaneState
    extends ConsumerState<_SynthesisOverviewPane> {
  bool _isSynthesizing = false;

  Future<void> _runSynthesis() async {
    if (_isSynthesizing) return;
    setState(() => _isSynthesizing = true);
    try {
      await ref.read(skimRepositoryProvider).triggerPipeline(
            mode: 'synthesize',
            areaId: widget.area.id,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Synthesis triggered for "${widget.area.name}" — answers will update in ~1–2 minutes.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not trigger synthesis: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _isSynthesizing = false);
      }
    }
  }

  void _refreshAll() {
    ref.invalidate(synthesisQuestionsProvider(widget.area.id));
    ref.invalidate(synthesisAnswersProvider(widget.area.id));
    ref.invalidate(includedPapersProvider(widget.area.id));
  }

  void _openPaper(String workId) {
    ref.read(selectedPaperWorkIdProvider.notifier).state = workId;
    ref.read(activeTabIndexProvider.notifier).state = 1;
  }

  @override
  Widget build(BuildContext context) {
    final questionsAsync =
        ref.watch(synthesisQuestionsProvider(widget.area.id));
    final answersAsync = ref.watch(synthesisAnswersProvider(widget.area.id));
    final papersAsync = ref.watch(includedPapersProvider(widget.area.id));
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    final paperById = <String, IncludedPaperItem>{
      for (final item in papersAsync.valueOrNull ?? const <IncludedPaperItem>[])
        item.workId: item,
    };
    final answersMap =
        answersAsync.valueOrNull ?? const <String, AreaSynthesisAnswer>{};

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          color: skimColors.cardBg,
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text('Synthesis overview', style: theme.textTheme.titleMedium),
                  Text(
                    'Cross-paper answers updated by the pipeline',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: skimColors.subtleText,
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  FilledButton.tonalIcon(
                    onPressed: _isSynthesizing ? null : _runSynthesis,
                    icon: _isSynthesizing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.auto_awesome_outlined, size: 18),
                    label: Text(
                      _isSynthesizing ? 'Triggering...' : 'Synthesize now',
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => AreaQuestionsDialog.show(
                      context,
                      area: widget.area,
                      initialTabIndex: 1,
                    ),
                    icon: const Icon(Icons.quiz_outlined, size: 18),
                    label: const Text('Edit questions'),
                  ),
                  IconButton(
                    tooltip: 'Refresh synthesis',
                    onPressed: _refreshAll,
                    icon: const Icon(Icons.refresh, size: 20),
                  ),
                ],
              ),
            ],
          ),
        ),
        Divider(height: 1, color: skimColors.border),
        Expanded(
          child: questionsAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (Object error, StackTrace _) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      Icons.error_outline,
                      size: 40,
                      color: skimColors.exclude,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Could not load synthesis questions: $error',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: _refreshAll,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ),
            data: (List<AreaSynthesisQuestion> allQuestions) {
              final activeQuestions = allQuestions
                  .where((AreaSynthesisQuestion q) => q.isActive)
                  .toList();

              return RefreshIndicator(
                onRefresh: () async {
                  _refreshAll();
                  await ref
                      .read(synthesisQuestionsProvider(widget.area.id).future);
                },
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: <Widget>[
                    if (answersAsync.hasError) ...<Widget>[
                      _InlineErrorBanner(
                        message:
                            'Could not load synthesis answers: ${answersAsync.error}',
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (activeQuestions.isEmpty)
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(28),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.quiz_outlined,
                                size: 42,
                                color: scheme.primary,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                'No active synthesis questions',
                                style: theme.textTheme.titleMedium,
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Add or enable macro questions to synthesize insights across your included papers.',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: skimColors.subtleText,
                                ),
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 16),
                              FilledButton.icon(
                                onPressed: () => AreaQuestionsDialog.show(
                                  context,
                                  area: widget.area,
                                  initialTabIndex: 1,
                                ),
                                icon: const Icon(Icons.edit_outlined, size: 18),
                                label: const Text('Edit questions'),
                              ),
                            ],
                          ),
                        ),
                      )
                    else
                      for (var i = 0; i < activeQuestions.length; i++) ...<Widget>[
                        _SynthesisQuestionCard(
                          index: i + 1,
                          question: activeQuestions[i],
                          answer: answersMap[activeQuestions[i].id],
                          paperById: paperById,
                          onTapPaper: _openPaper,
                        ),
                        const SizedBox(height: 12),
                      ],
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _SynthesisQuestionCard extends StatelessWidget {
  const _SynthesisQuestionCard({
    required this.index,
    required this.question,
    required this.answer,
    required this.paperById,
    required this.onTapPaper,
  });

  final int index;
  final AreaSynthesisQuestion question;
  final AreaSynthesisAnswer? answer;
  final Map<String, IncludedPaperItem> paperById;
  final ValueChanged<String> onTapPaper;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final currentAnswer = answer;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: scheme.primary.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Text(
                    '$index',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontFamily: SkimTheme.monoFontFamily,
                      color: scheme.primary,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      question.questionText,
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                ),
                if (currentAnswer != null &&
                    currentAnswer.answerMarkdown.trim().isNotEmpty)
                  IconButton(
                    tooltip: 'Copy answer',
                    visualDensity: VisualDensity.compact,
                    iconSize: 17,
                    onPressed: () => _copyMarkdownToClipboard(
                      context,
                      text: currentAnswer.answerMarkdown,
                      confirmationMessage:
                          'Synthesis answer copied to clipboard.',
                    ),
                    icon: Icon(
                      Icons.content_copy_rounded,
                      color: skimColors.subtleText,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (currentAnswer == null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: skimColors.elevatedBg.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: skimColors.border),
                ),
                child: Row(
                  children: <Widget>[
                    Icon(
                      Icons.hourglass_empty_rounded,
                      size: 18,
                      color: skimColors.subtleText,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Not synthesized yet. Click "Synthesize now" to generate an answer from your included papers.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: skimColors.subtleText,
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else
              _SynthesisAnswerBody(
                answer: currentAnswer,
                paperById: paperById,
                onTapPaper: onTapPaper,
              ),
          ],
        ),
      ),
    );
  }
}

class _SynthesisAnswerBody extends StatelessWidget {
  const _SynthesisAnswerBody({
    required this.answer,
    required this.paperById,
    required this.onTapPaper,
  });

  final AreaSynthesisAnswer answer;
  final Map<String, IncludedPaperItem> paperById;
  final ValueChanged<String> onTapPaper;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final updatedAt =
        DateFormat.yMMMd().add_Hm().format(answer.generatedAt.toLocal());
    final modelUsed = answer.modelUsed?.trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            _TelemetryPill(
              icon: Icons.layers_outlined,
              label: 'P1 ${answer.seedCount} · P2 ${answer.priority2Count}',
              accentColor: scheme.primary,
            ),
            if (modelUsed != null && modelUsed.isNotEmpty)
              _TelemetryPill(
                icon: Icons.auto_awesome_outlined,
                label: modelUsed,
                accentColor: skimColors.frontier,
              ),
            Text(
              'Updated $updatedAt',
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
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
            decoration: BoxDecoration(
              color: skimColors.elevatedBg.withValues(alpha: 0.38),
              border: Border(
                left: BorderSide(color: skimColors.frontier, width: 2.5),
              ),
            ),
            child: SelectionArea(
              child: _SimpleMarkdownText(text: answer.answerMarkdown),
            ),
          ),
        ),
        if (answer.citedWorkIds.isNotEmpty) ...<Widget>[
          const SizedBox(height: 12),
          Text(
            'CITED PAPERS',
            style: TextStyle(
              fontSize: 10.5,
              letterSpacing: 0.8,
              color: skimColors.subtleText,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          _CitedPapersWrap(
            workIds: answer.citedWorkIds,
            paperById: paperById,
            onTapPaper: onTapPaper,
          ),
        ],
      ],
    );
  }
}

class _TelemetryPill extends StatelessWidget {
  const _TelemetryPill({
    required this.label,
    required this.accentColor,
    this.icon,
  });

  final String label;
  final Color accentColor;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final pillIcon = icon;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: accentColor.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: accentColor.withValues(alpha: 0.34)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (pillIcon != null) ...<Widget>[
            Icon(pillIcon, size: 12, color: accentColor),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: TextStyle(
              fontFamily: SkimTheme.monoFontFamily,
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: accentColor,
              height: 1.1,
              fontFeatures: const <FontFeature>[
                FontFeature.tabularFigures(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AreaChatPane extends ConsumerStatefulWidget {
  const _AreaChatPane({super.key, required this.area});

  final ScientificArea area;

  @override
  ConsumerState<_AreaChatPane> createState() => _AreaChatPaneState();
}

class _AreaChatPaneState extends ConsumerState<_AreaChatPane> {
  final TextEditingController _composerController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  late final FocusNode _composerFocusNode = FocusNode(
    onKeyEvent: _handleComposerKeyEvent,
  );

  String? _activeSessionId;
  String _scope = 'all_included';
  bool _isSending = false;
  String? _errorBanner;
  AreaChatMessage? _inFlightUserMessage;
  List<AreaChatMessage> _lastTurnMessages = const <AreaChatMessage>[];
  String? _lastTurnAssistantId;

  @override
  void dispose() {
    _composerFocusNode.dispose();
    _composerController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  KeyEventResult _handleComposerKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final isEnter = event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (!isEnter) {
      return KeyEventResult.ignored;
    }
    if (HardwareKeyboard.instance.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    if (!_isSending && _composerController.text.trim().isNotEmpty) {
      _sendMessage();
    }
    return KeyEventResult.handled;
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  void _startNewChat() {
    setState(() {
      _activeSessionId = null;
      _errorBanner = null;
      _inFlightUserMessage = null;
      _lastTurnMessages = const <AreaChatMessage>[];
      _lastTurnAssistantId = null;
    });
    _composerFocusNode.requestFocus();
  }

  void _selectSession(AreaChatSession session) {
    final nextScope =
        (session.scope == 'seeds_only' || session.scope == 'all_included')
            ? session.scope
            : _scope;
    setState(() {
      _activeSessionId = session.id;
      _scope = nextScope;
      _errorBanner = null;
      _inFlightUserMessage = null;
      _lastTurnMessages = const <AreaChatMessage>[];
      _lastTurnAssistantId = null;
    });
    _scrollToBottom();
  }

  String _formatChatError(Object error) {
    final raw = error.toString();
    final lower = raw.toLowerCase();
    final looksLikeSetupIssue = lower.contains('404') ||
        lower.contains('not found') ||
        lower.contains('gemini') ||
        lower.contains('api_key') ||
        lower.contains('failed to invoke') ||
        lower.contains('edge function') ||
        lower.contains('functionshttp');
    if (looksLikeSetupIssue) {
      return 'Chat request failed: $raw\nCheck that the "area-chat" Edge Function is deployed and GEMINI_API_KEY is set.';
    }
    return 'Chat request failed: $raw';
  }

  Future<void> _sendMessage([String? presetText]) async {
    if (_isSending) return;
    final text = (presetText ?? _composerController.text).trim();
    if (text.isEmpty) return;

    if (presetText == null) {
      _composerController.clear();
    }

    final now = DateTime.now().toUtc();
    final currentSessionId = _activeSessionId;
    final optimisticUser = AreaChatMessage(
      id: 'pending_user_${now.microsecondsSinceEpoch}',
      sessionId: currentSessionId ?? 'pending_session',
      areaId: widget.area.id,
      role: 'user',
      content: text,
      citedWorkIds: const <String>[],
      createdAt: now,
    );

    setState(() {
      _isSending = true;
      _errorBanner = null;
      _inFlightUserMessage = optimisticUser;
      _lastTurnMessages = const <AreaChatMessage>[];
      _lastTurnAssistantId = null;
    });
    _scrollToBottom();

    try {
      final result = await ref.read(skimRepositoryProvider).sendAreaChatMessage(
            areaId: widget.area.id,
            sessionId: currentSessionId,
            message: text,
            scope: _scope,
          );
      final settledUser = AreaChatMessage(
        id: optimisticUser.id,
        sessionId: result.sessionId,
        areaId: widget.area.id,
        role: 'user',
        content: text,
        citedWorkIds: const <String>[],
        createdAt: now,
      );
      if (!mounted) return;
      setState(() {
        _activeSessionId = result.sessionId;
        _inFlightUserMessage = null;
        _lastTurnMessages = <AreaChatMessage>[
          settledUser,
          result.assistantMessage,
        ];
        _lastTurnAssistantId = result.assistantMessage.id;
      });
      ref.invalidate(chatSessionsProvider(widget.area.id));
      ref.invalidate(chatMessagesProvider(result.sessionId));
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      final friendly = _formatChatError(e);
      setState(() {
        _inFlightUserMessage = null;
        _errorBanner = friendly;
      });
      _composerController.text = text;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(friendly),
          duration: const Duration(seconds: 6),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isSending = false);
      }
    }
  }

  void _openPaper(String workId) {
    ref.read(selectedPaperWorkIdProvider.notifier).state = workId;
    ref.read(activeTabIndexProvider.notifier).state = 1;
  }

  void _openTriage() {
    ref.read(activeTabIndexProvider.notifier).state = 0;
  }

  List<AreaChatMessage> _mergeMessages(List<AreaChatMessage> serverMessages) {
    final merged = <AreaChatMessage>[...serverMessages];
    final lastAssistantId = _lastTurnAssistantId;
    if (lastAssistantId != null &&
        !serverMessages.any(
          (AreaChatMessage m) => m.id == lastAssistantId,
        )) {
      merged.addAll(_lastTurnMessages);
    }
    final inFlight = _inFlightUserMessage;
    if (inFlight != null) {
      merged.add(inFlight);
    }
    return merged;
  }

  @override
  Widget build(BuildContext context) {
    final sessionsAsync = ref.watch(chatSessionsProvider(widget.area.id));
    final papersAsync = ref.watch(includedPapersProvider(widget.area.id));
    final activeSessionId = _activeSessionId;
    final messagesAsync = activeSessionId != null
        ? ref.watch(chatMessagesProvider(activeSessionId))
        : null;

    final sessions =
        sessionsAsync.valueOrNull ?? const <AreaChatSession>[];
    final hasMatchingSession = activeSessionId != null &&
        sessions.any((AreaChatSession s) => s.id == activeSessionId);
    final includedPapers =
        papersAsync.valueOrNull ?? const <IncludedPaperItem>[];
    final paperById = <String, IncludedPaperItem>{
      for (final item in includedPapers) item.workId: item,
    };

    final serverMessages =
        messagesAsync?.valueOrNull ?? const <AreaChatMessage>[];
    final visibleMessages = _mergeMessages(serverMessages);
    final isLoadingHistory = messagesAsync != null &&
        messagesAsync.isLoading &&
        visibleMessages.isEmpty;

    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final errorBanner = _errorBanner;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          color: skimColors.cardBg,
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 220),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: skimColors.elevatedBg.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: skimColors.border),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          isExpanded: true,
                          isDense: true,
                          dropdownColor: skimColors.cardBg,
                          value: hasMatchingSession ? activeSessionId : null,
                          hint: Text(
                            activeSessionId != null
                                ? 'Current chat'
                                : 'New conversation',
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          icon: Icon(
                            Icons.keyboard_arrow_down,
                            size: 18,
                            color: skimColors.subtleText,
                          ),
                          items: sessions
                              .map(
                                (AreaChatSession s) =>
                                    DropdownMenuItem<String>(
                                  value: s.id,
                                  child: Text(
                                    s.title.trim().isNotEmpty
                                        ? s.title.trim()
                                        : 'Untitled chat',
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyMedium,
                                  ),
                                ),
                              )
                              .toList(),
                          onChanged: (String? id) {
                            if (id == null) return;
                            for (final s in sessions) {
                              if (s.id == id) {
                                _selectSession(s);
                                break;
                              }
                            }
                          },
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: 'New chat',
                    onPressed: _isSending ? null : _startNewChat,
                    icon: const Icon(Icons.add_comment_outlined, size: 20),
                  ),
                ],
              ),
              SegmentedButton<String>(
                segments: const <ButtonSegment<String>>[
                  ButtonSegment<String>(
                    value: 'seeds_only',
                    label: Text('Seeds (P1)'),
                  ),
                  ButtonSegment<String>(
                    value: 'all_included',
                    label: Text('Seeds + P2'),
                  ),
                ],
                selected: <String>{_scope},
                showSelectedIcon: false,
                style: const ButtonStyle(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onSelectionChanged: (Set<String> next) {
                  if (next.isNotEmpty) {
                    setState(() => _scope = next.first);
                  }
                },
              ),
            ],
          ),
        ),
        Divider(height: 1, color: skimColors.border),
        if (errorBanner != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: _InlineErrorBanner(
              message: errorBanner,
              onDismiss: () => setState(() => _errorBanner = null),
            ),
          ),
        Expanded(
          child: isLoadingHistory
              ? const Center(child: CircularProgressIndicator())
              : visibleMessages.isEmpty
                  ? _ChatEmptyState(
                      scope: _scope,
                      includedPaperCount: includedPapers.length,
                      isLoadingPapers: papersAsync.isLoading,
                      onOpenTriage: _openTriage,
                      onTapPrompt: (String prompt) => _sendMessage(prompt),
                    )
                  : ListView.builder(
                      controller: _scrollController,
                      padding: const EdgeInsets.all(16),
                      itemCount: visibleMessages.length + (_isSending ? 1 : 0),
                      itemBuilder: (BuildContext ctx, int index) {
                        if (index >= visibleMessages.length) {
                          return const _ThinkingBubble();
                        }
                        final msg = visibleMessages[index];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: _ChatMessageBubble(
                            message: msg,
                            paperById: paperById,
                            onTapPaper: _openPaper,
                          ),
                        );
                      },
                    ),
        ),
        Divider(height: 1, color: skimColors.border),
        Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          color: skimColors.cardBg,
          child: ValueListenableBuilder<TextEditingValue>(
            valueListenable: _composerController,
            builder: (
              BuildContext context,
              TextEditingValue value,
              Widget? _,
            ) {
              final canSend = !_isSending && value.text.trim().isNotEmpty;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          controller: _composerController,
                          focusNode: _composerFocusNode,
                          enabled: !_isSending,
                          minLines: 1,
                          maxLines: 4,
                          keyboardType: TextInputType.multiline,
                          textInputAction: TextInputAction.newline,
                          decoration: InputDecoration(
                            hintText: _scope == 'seeds_only'
                                ? 'Ask across your P1 seed papers...'
                                : 'Ask across your seed (P1) and P2 papers...',
                            isDense: true,
                            suffixIcon: value.text.isNotEmpty && !_isSending
                                ? IconButton(
                                    tooltip: 'Clear draft',
                                    iconSize: 16,
                                    onPressed: _composerController.clear,
                                    icon: const Icon(Icons.close),
                                  )
                                : null,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        tooltip: 'Send message (Enter)',
                        onPressed: canSend ? () => _sendMessage() : null,
                        icon: _isSending
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.send_rounded, size: 18),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    'Enter to send · Shift+Enter for new line',
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontFamily: SkimTheme.monoFontFamily,
                      fontSize: 10.5,
                      color: skimColors.subtleText,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ChatEmptyState extends StatelessWidget {
  const _ChatEmptyState({
    required this.scope,
    required this.includedPaperCount,
    required this.isLoadingPapers,
    required this.onOpenTriage,
    required this.onTapPrompt,
  });

  final String scope;
  final int includedPaperCount;
  final bool isLoadingPapers;
  final VoidCallback onOpenTriage;
  final ValueChanged<String> onTapPrompt;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final scopeLabel = scope == 'seeds_only'
        ? 'P1 seed papers'
        : 'P1 seed and P2 included papers';

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.30),
                  ),
                ),
                child: Icon(
                  Icons.forum_outlined,
                  size: 30,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Ask about your papers',
                style: theme.textTheme.titleLarge,
              ),
              const SizedBox(height: 6),
              Text(
                'Answers are grounded in your $scopeLabel and include clickable citations.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: skimColors.subtleText,
                ),
                textAlign: TextAlign.center,
              ),
              if (!isLoadingPapers && includedPaperCount == 0) ...<Widget>[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: skimColors.defer.withValues(alpha: 0.11),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: skimColors.defer.withValues(alpha: 0.34),
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        Icons.info_outline_rounded,
                        size: 18,
                        color: skimColors.defer,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'No included papers in this area yet. Triage candidates or add seeds for grounded citations.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      TextButton(
                        onPressed: onOpenTriage,
                        child: const Text('Triage'),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 18),
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (final prompt in _kStarterPrompts)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Material(
                        color: skimColors.cardBg,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(color: skimColors.border),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () => onTapPrompt(prompt),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 11,
                            ),
                            child: Row(
                              children: <Widget>[
                                Icon(
                                  Icons.auto_awesome_outlined,
                                  size: 16,
                                  color: skimColors.frontier,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    prompt,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Icon(
                                  Icons.north_east_rounded,
                                  size: 15,
                                  color: skimColors.subtleText,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChatMessageBubble extends StatelessWidget {
  const _ChatMessageBubble({
    required this.message,
    required this.paperById,
    required this.onTapPaper,
  });

  final AreaChatMessage message;
  final Map<String, IncludedPaperItem> paperById;
  final ValueChanged<String> onTapPaper;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isUser = message.role == 'user';
    final modelUsed = message.modelUsed?.trim();

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: Container(
          padding: EdgeInsets.fromLTRB(
            14,
            isUser ? 10 : 8,
            isUser ? 14 : 10,
            10,
          ),
          decoration: BoxDecoration(
            color: isUser
                ? scheme.primary.withValues(alpha: isDark ? 0.16 : 0.10)
                : skimColors.cardBg,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(14),
              topRight: const Radius.circular(14),
              bottomLeft: Radius.circular(isUser ? 14 : 4),
              bottomRight: Radius.circular(isUser ? 4 : 14),
            ),
            border: Border.all(
              color: isUser
                  ? scheme.primary.withValues(alpha: isDark ? 0.40 : 0.28)
                  : skimColors.border,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (!isUser) ...<Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.auto_awesome_outlined,
                      size: 13,
                      color: skimColors.frontier,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'SYNTHESIS',
                      style: TextStyle(
                        fontFamily: SkimTheme.monoFontFamily,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.7,
                        color: skimColors.frontier,
                      ),
                    ),
                    if (modelUsed != null && modelUsed.isNotEmpty) ...<Widget>[
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          modelUsed,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: SkimTheme.monoFontFamily,
                            fontSize: 10.5,
                            color: skimColors.subtleText,
                          ),
                        ),
                      ),
                    ] else
                      const Spacer(),
                    IconButton(
                      tooltip: 'Copy answer',
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 26,
                        minHeight: 26,
                      ),
                      iconSize: 14.5,
                      onPressed: () => _copyMarkdownToClipboard(
                        context,
                        text: message.content,
                        confirmationMessage: 'Response copied to clipboard.',
                      ),
                      icon: Icon(
                        Icons.content_copy_rounded,
                        color: skimColors.subtleText,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
              ],
              SelectionArea(
                child: isUser
                    ? Text(
                        message.content,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurface,
                        ),
                      )
                    : _SimpleMarkdownText(text: message.content),
              ),
              if (!isUser && message.citedWorkIds.isNotEmpty) ...<Widget>[
                const SizedBox(height: 10),
                _CitedPapersWrap(
                  workIds: message.citedWorkIds,
                  paperById: paperById,
                  onTapPaper: onTapPaper,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ThinkingBubble extends StatelessWidget {
  const _ThinkingBubble();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: skimColors.cardBg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: skimColors.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: skimColors.frontier,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              'Synthesizing reply...',
              style: theme.textTheme.bodySmall?.copyWith(
                color: skimColors.subtleText,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CitedPapersWrap extends StatelessWidget {
  const _CitedPapersWrap({
    required this.workIds,
    required this.paperById,
    required this.onTapPaper,
  });

  final List<String> workIds;
  final Map<String, IncludedPaperItem> paperById;
  final ValueChanged<String> onTapPaper;

  String _shortLabel(String workId) {
    final item = paperById[workId];
    final rawTitle = item?.work?.title.trim() ?? '';
    if (rawTitle.isNotEmpty) {
      return rawTitle.length > 42 ? '${rawTitle.substring(0, 40)}…' : rawTitle;
    }
    final shortId = workId.length > 8 ? workId.substring(0, 8) : workId;
    return 'Paper $shortId';
  }

  String _tooltipLabel(String workId) {
    final item = paperById[workId];
    final rawTitle = item?.work?.title.trim() ?? '';
    if (rawTitle.isNotEmpty) {
      final tag = (item != null && item.isPriority1) ? ' [P1 Seed]' : '';
      return '$rawTitle$tag';
    }
    return 'Open paper $workId';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final skimColors = SkimColors.of(context);
    final seen = <String>{};
    final uniqueIds = <String>[
      for (final id in workIds)
        if (id.trim().isNotEmpty && seen.add(id.trim())) id.trim(),
    ];
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: <Widget>[
        for (final workId in uniqueIds)
          Tooltip(
            message: _tooltipLabel(workId),
            child: ActionChip(
              avatar: Icon(
                paperById[workId]?.isPriority1 == true
                    ? Icons.star_outline_rounded
                    : Icons.description_outlined,
                size: 14,
                color: paperById[workId]?.isPriority1 == true
                    ? scheme.primary
                    : skimColors.subtleText,
              ),
              label: Text(_shortLabel(workId)),
              visualDensity: VisualDensity.compact,
              onPressed: () => onTapPaper(workId),
            ),
          ),
      ],
    );
  }
}

class _InlineErrorBanner extends StatelessWidget {
  const _InlineErrorBanner({
    required this.message,
    this.onDismiss,
  });

  final String message;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final skimColors = SkimColors.of(context);
    final dismiss = onDismiss;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: skimColors.exclude.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: skimColors.exclude.withValues(alpha: 0.36),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(
            Icons.warning_amber_rounded,
            size: 18,
            color: skimColors.exclude,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: skimColors.exclude,
                  ),
            ),
          ),
          if (dismiss != null)
            IconButton(
              tooltip: 'Dismiss',
              onPressed: dismiss,
              iconSize: 18,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              icon: Icon(Icons.close, color: skimColors.exclude),
            ),
        ],
      ),
    );
  }
}

/// Lightweight markdown-style renderer (headings, bullets, bold & inline-code spans)
/// avoiding an extra package dependency. Wrap in [SelectionArea] for multi-line selection.
class _SimpleMarkdownText extends StatelessWidget {
  const _SimpleMarkdownText({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final baseStyle = (theme.textTheme.bodyMedium ?? const TextStyle())
        .copyWith(height: 1.52, color: scheme.onSurface);
    final boldStyle = baseStyle.copyWith(fontWeight: FontWeight.w700);
    final codeStyle = baseStyle.copyWith(
      fontFamily: SkimTheme.monoFontFamily,
      fontSize: (baseStyle.fontSize ?? 14) - 1,
      backgroundColor: skimColors.elevatedBg,
      color: scheme.primary,
    );

    final lines = text.split('\n');
    final children = <Widget>[];

    for (final rawLine in lines) {
      final line = rawLine.trimRight();
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        children.add(const SizedBox(height: 6));
        continue;
      }

      if (trimmed.startsWith('### ')) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 2),
            child: Text(
              trimmed.substring(4),
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        );
        continue;
      }
      if (trimmed.startsWith('## ')) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 3),
            child: Text(
              trimmed.substring(3),
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        );
        continue;
      }
      if (trimmed.startsWith('# ')) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 4),
            child: Text(
              trimmed.substring(2),
              style: theme.textTheme.titleMedium,
            ),
          ),
        );
        continue;
      }

      if (trimmed.startsWith('- ') || trimmed.startsWith('* ')) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '•  ',
                  style: boldStyle.copyWith(color: skimColors.frontier),
                ),
                Expanded(
                  child: Text.rich(
                    _parseInlineSpans(
                      trimmed.substring(2),
                      baseStyle,
                      boldStyle,
                      codeStyle,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        continue;
      }

      children.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text.rich(
            _parseInlineSpans(trimmed, baseStyle, boldStyle, codeStyle),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  TextSpan _parseInlineSpans(
    String input,
    TextStyle baseStyle,
    TextStyle boldStyle,
    TextStyle codeStyle,
  ) {
    final pattern = RegExp(r'\*\*(.+?)\*\*|`([^`]+)`');
    final spans = <InlineSpan>[];
    var lastEnd = 0;

    for (final match in pattern.allMatches(input)) {
      if (match.start > lastEnd) {
        spans.add(
          TextSpan(
            text: input.substring(lastEnd, match.start),
            style: baseStyle,
          ),
        );
      }
      final boldText = match.group(1);
      final codeText = match.group(2);
      if (boldText != null) {
        spans.add(TextSpan(text: boldText, style: boldStyle));
      } else if (codeText != null) {
        spans.add(TextSpan(text: codeText, style: codeStyle));
      }
      lastEnd = match.end;
    }
    if (lastEnd < input.length) {
      spans.add(TextSpan(text: input.substring(lastEnd), style: baseStyle));
    }
    return TextSpan(style: baseStyle, children: spans);
  }
}

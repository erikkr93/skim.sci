import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/llm_defaults.dart';
import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../screens/area_synthesis_screen.dart'
    show InlineCitationChipToken, InlineTextToken, parseInlineCitations;
import '../theme/skim_theme.dart';
import 'status_badges.dart';

const String _kResetModelSentinel = '__reset_default_model__';

/// Copies Markdown text to the system clipboard and displays a confirmation snackbar.
Future<void> copyMarkdownToClipboard(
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

/// Reusable grounded chat pane shared by Insights synthesis and Frontier questions.
class AreaGroundedChatPane extends ConsumerStatefulWidget {
  const AreaGroundedChatPane({
    super.key,
    required this.area,
    required this.chatKind,
    required this.badgeLabel,
    required this.emptyTitle,
    required this.emptyDescription,
    required this.starterPrompts,
    this.composerHintSeeds = 'Ask across your Core Anchor (Tier 1) papers...',
    this.composerHintAll =
        'Ask across Core Anchors (Tier 1) and Peripheral / Partial (Tier 2) papers...',
    this.draftPrompt,
    this.draftRevision = 0,
    this.onPromoteAssistantMessage,
  });

  final ScientificArea area;
  final String chatKind;
  final String badgeLabel;
  final String emptyTitle;
  final String emptyDescription;
  final List<String> starterPrompts;
  final String composerHintSeeds;
  final String composerHintAll;
  final String? draftPrompt;
  final int draftRevision;
  final ValueChanged<AreaChatMessage>? onPromoteAssistantMessage;

  @override
  ConsumerState<AreaGroundedChatPane> createState() =>
      _AreaGroundedChatPaneState();
}

class _AreaGroundedChatPaneState extends ConsumerState<AreaGroundedChatPane> {
  final TextEditingController _composerController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  late final FocusNode _composerFocusNode = FocusNode(
    onKeyEvent: _handleComposerKeyEvent,
  );

  String? _activeSessionId;
  String _scope = 'all_included';
  String? _selectedModelOverride;
  bool _isSending = false;
  String? _errorBanner;
  AreaChatMessage? _inFlightUserMessage;
  List<AreaChatMessage> _lastTurnMessages = const <AreaChatMessage>[];
  String? _lastTurnAssistantId;

  @override
  void initState() {
    super.initState();
    final initialDraft = widget.draftPrompt?.trim();
    if (initialDraft != null && initialDraft.isNotEmpty) {
      _composerController.value = TextEditingValue(
        text: initialDraft,
        selection: TextSelection.collapsed(offset: initialDraft.length),
      );
    }
  }

  @override
  void didUpdateWidget(covariant AreaGroundedChatPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.draftRevision != oldWidget.draftRevision) {
      final nextDraft = widget.draftPrompt?.trim();
      if (nextDraft != null && nextDraft.isNotEmpty) {
        _composerController.value = TextEditingValue(
          text: nextDraft,
          selection: TextSelection.collapsed(offset: nextDraft.length),
        );
        _composerFocusNode.requestFocus();
      }
    }
  }

  @override
  void dispose() {
    _composerFocusNode.dispose();
    _composerController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  String _resolveDefaultModel(UserLlmSettings? settings) {
    return settings?.modelForSlot('chat') ?? kDefaultFastModel;
  }

  String _resolveEffectiveModel(UserLlmSettings? settings) {
    final override = _selectedModelOverride?.trim();
    if (override != null && override.isNotEmpty) {
      return override;
    }
    return _resolveDefaultModel(settings);
  }

  String _shortModelLabel(String modelId) {
    for (final option in kPresetGeminiModels) {
      if (option.id == modelId) {
        return option.label;
      }
    }
    return modelId;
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

    final llmSettings = ref.read(userLlmSettingsProvider).valueOrNull;
    final effectiveModel = _resolveEffectiveModel(llmSettings);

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
            chatKind: widget.chatKind,
            model: effectiveModel,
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
      ref.invalidate(
        areaChatSessionsProvider(
          ChatSessionsQuery(
            areaId: widget.area.id,
            chatKind: widget.chatKind,
          ),
        ),
      );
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
    final sessionsQuery = ChatSessionsQuery(
      areaId: widget.area.id,
      chatKind: widget.chatKind,
    );
    final sessionsAsync = ref.watch(areaChatSessionsProvider(sessionsQuery));
    final papersAsync = ref.watch(includedPapersProvider(widget.area.id));
    final llmSettings = ref.watch(userLlmSettingsProvider).valueOrNull;
    final defaultModel = _resolveDefaultModel(llmSettings);
    final effectiveModel = _resolveEffectiveModel(llmSettings);
    final hasLocalModelOverride = _selectedModelOverride != null &&
        _selectedModelOverride!.trim().isNotEmpty;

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
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final errorBanner = _errorBanner;
    final thinkingLabel = widget.chatKind == 'frontier'
        ? 'Analyzing frontier...'
        : 'Synthesizing reply...';

    final sessionDropdown = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      decoration: BoxDecoration(
        color: skimColors.elevatedBg.withValues(alpha: isDark ? 0.8 : 0.72),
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
            activeSessionId != null ? 'Current chat' : 'New conversation',
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w500,
              color: scheme.onSurface,
            ),
          ),
          icon: Icon(
            Icons.keyboard_arrow_down,
            size: 18,
            color: skimColors.subtleText,
          ),
          items: sessions
              .map(
                (AreaChatSession s) => DropdownMenuItem<String>(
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
    );

    final newChatButton = IconButton(
      tooltip: 'New chat',
      visualDensity: VisualDensity.compact,
      onPressed: _isSending ? null : _startNewChat,
      icon: const Icon(Icons.add_comment_outlined, size: 19),
    );

    final modelMenuButton = PopupMenuButton<String>(
      tooltip: hasLocalModelOverride
          ? 'Active chat model: $effectiveModel (override)'
          : 'Active chat model: $effectiveModel (default)',
      enabled: !_isSending,
      onSelected: (String value) {
        setState(() {
          if (value == _kResetModelSentinel) {
            _selectedModelOverride = null;
          } else {
            _selectedModelOverride = value;
          }
        });
      },
      itemBuilder: (BuildContext ctx) => <PopupMenuEntry<String>>[
        for (final option in kPresetGeminiModels)
          PopupMenuItem<String>(
            value: option.id,
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        option.label,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: option.id == effectiveModel
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                      Text(
                        '${option.tier} · ${option.id}'
                        '${option.id == defaultModel ? ' · default' : ''}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontFamily: SkimTheme.monoFontFamily,
                          color: skimColors.subtleText,
                        ),
                      ),
                    ],
                  ),
                ),
                if (option.id == effectiveModel) ...<Widget>[
                  const SizedBox(width: 8),
                  Icon(
                    Icons.check_rounded,
                    size: 16,
                    color: scheme.primary,
                  ),
                ],
              ],
            ),
          ),
        if (hasLocalModelOverride) ...<PopupMenuEntry<String>>[
          const PopupMenuDivider(),
          PopupMenuItem<String>(
            value: _kResetModelSentinel,
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.restart_alt_rounded,
                  size: 16,
                  color: skimColors.subtleText,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Use saved default (${_shortModelLabel(defaultModel)})',
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: hasLocalModelOverride
              ? skimColors.frontier.withValues(alpha: isDark ? 0.18 : 0.11)
              : skimColors.elevatedBg.withValues(alpha: isDark ? 0.85 : 0.78),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: hasLocalModelOverride
                ? skimColors.frontier.withValues(alpha: isDark ? 0.56 : 0.44)
                : skimColors.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.auto_awesome_outlined,
              size: 14,
              color: hasLocalModelOverride
                  ? skimColors.frontier
                  : scheme.primary,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                _shortModelLabel(effectiveModel),
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
            ),
            const SizedBox(width: 2),
            Icon(
              Icons.arrow_drop_down_rounded,
              size: 17,
              color: scheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );

    final scopeSelector = SegmentedButton<String>(
      segments: <ButtonSegment<String>>[
        ButtonSegment<String>(
          value: 'seeds_only',
          tooltip: CorpusTier.coreAnchor.tooltipMessage,
          label: const Text('Core Anchors (T1)'),
        ),
        ButtonSegment<String>(
          value: 'all_included',
          tooltip:
              '${CorpusTier.coreAnchor.fullLabel} + ${CorpusTier.peripheralBridging.fullLabel}',
          label: const Text('T1 + T2 Bridging'),
        ),
      ],
      selected: <String>{_scope},
      showSelectedIcon: false,
      style: ButtonStyle(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
          EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        ),
        textStyle: WidgetStatePropertyAll<TextStyle?>(
          theme.textTheme.labelMedium?.copyWith(
            fontWeight: FontWeight.w600,
            letterSpacing: 0.1,
          ),
        ),
        backgroundColor: WidgetStateProperty.resolveWith<Color>(
          (Set<WidgetState> states) {
            if (states.contains(WidgetState.selected)) {
              return scheme.primary.withValues(alpha: isDark ? 0.24 : 0.14);
            }
            return skimColors.elevatedBg.withValues(alpha: isDark ? 0.55 : 0.45);
          },
        ),
        foregroundColor: WidgetStateProperty.resolveWith<Color>(
          (Set<WidgetState> states) {
            if (states.contains(WidgetState.selected)) {
              return scheme.primary;
            }
            return scheme.onSurfaceVariant;
          },
        ),
        side: WidgetStateProperty.resolveWith<BorderSide>(
          (Set<WidgetState> states) {
            if (states.contains(WidgetState.selected)) {
              return BorderSide(
                color: scheme.primary.withValues(alpha: isDark ? 0.56 : 0.45),
              );
            }
            return BorderSide(color: skimColors.border);
          },
        ),
      ),
      onSelectionChanged: (Set<String> next) {
        if (next.isNotEmpty) {
          setState(() => _scope = next.first);
        }
      },
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          color: skimColors.cardBg,
          child: LayoutBuilder(
            builder: (BuildContext ctx, BoxConstraints constraints) {
              final isCompact = constraints.maxWidth < 540;
              if (isCompact) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(child: sessionDropdown),
                        const SizedBox(width: 4),
                        newChatButton,
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: modelMenuButton,
                          ),
                        ),
                        const SizedBox(width: 8),
                        scopeSelector,
                      ],
                    ),
                  ],
                );
              }
              return Row(
                children: <Widget>[
                  ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 150,
                      maxWidth: 220,
                    ),
                    child: sessionDropdown,
                  ),
                  const SizedBox(width: 4),
                  newChatButton,
                  const SizedBox(width: 10),
                  const Spacer(),
                  Flexible(child: modelMenuButton),
                  const SizedBox(width: 8),
                  scopeSelector,
                ],
              );
            },
          ),
        ),
        Divider(height: 1, color: skimColors.border),
        if (errorBanner != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: InlineErrorBanner(
              message: errorBanner,
              onDismiss: () => setState(() => _errorBanner = null),
            ),
          ),
        Expanded(
          child: isLoadingHistory
              ? const Center(child: CircularProgressIndicator())
              : visibleMessages.isEmpty
                  ? _ChatEmptyState(
                      emptyTitle: widget.emptyTitle,
                      emptyDescription: widget.emptyDescription,
                      starterPrompts: widget.starterPrompts,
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
                          return _ThinkingBubble(label: thinkingLabel);
                        }
                        final msg = visibleMessages[index];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: _ChatMessageBubble(
                            message: msg,
                            badgeLabel: widget.badgeLabel,
                            paperById: paperById,
                            onTapPaper: _openPaper,
                            onPromoteAssistantMessage:
                                widget.onPromoteAssistantMessage,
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
                                ? widget.composerHintSeeds
                                : widget.composerHintAll,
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
    required this.emptyTitle,
    required this.emptyDescription,
    required this.starterPrompts,
    required this.scope,
    required this.includedPaperCount,
    required this.isLoadingPapers,
    required this.onOpenTriage,
    required this.onTapPrompt,
  });

  final String emptyTitle;
  final String emptyDescription;
  final List<String> starterPrompts;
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
                emptyTitle,
                style: theme.textTheme.titleLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                emptyDescription,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: skimColors.subtleText,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                alignment: WrapAlignment.center,
                children: <Widget>[
                  const CorpusTierBadge(
                    tier: CorpusTier.coreAnchor,
                    compact: true,
                  ),
                  if (scope != 'seeds_only')
                    const CorpusTierBadge(
                      tier: CorpusTier.peripheralBridging,
                      compact: true,
                    ),
                ],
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
                          'No included papers in this area yet. Triage candidates or add Core Anchors for grounded citations.',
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
                  for (final prompt in starterPrompts)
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
    required this.badgeLabel,
    required this.paperById,
    required this.onTapPaper,
    this.onPromoteAssistantMessage,
  });

  final AreaChatMessage message;
  final String badgeLabel;
  final Map<String, IncludedPaperItem> paperById;
  final ValueChanged<String> onTapPaper;
  final ValueChanged<AreaChatMessage>? onPromoteAssistantMessage;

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
                      badgeLabel,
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
                      onPressed: () => copyMarkdownToClipboard(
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
                    : SimpleMarkdownText(
                        text: message.content,
                        paperById: paperById,
                        onTapPaper: onTapPaper,
                      ),
              ),
              if (!isUser && message.citedWorkIds.isNotEmpty) ...<Widget>[
                const SizedBox(height: 10),
                CitedPapersWrap(
                  workIds: message.citedWorkIds,
                  paperById: paperById,
                  onTapPaper: onTapPaper,
                ),
              ],
              if (!isUser && onPromoteAssistantMessage != null) ...<Widget>[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                    ),
                    onPressed: () => onPromoteAssistantMessage!(message),
                    icon: const Icon(Icons.add_task_rounded, size: 15),
                    label: const Text('Promote to Frontier'),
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

class _ThinkingBubble extends StatelessWidget {
  const _ThinkingBubble({this.label = 'Synthesizing reply...'});

  final String label;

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
              label,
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

/// Interactive citation chips linking to included papers by `workId`.
class CitedPapersWrap extends StatelessWidget {
  const CitedPapersWrap({
    super.key,
    required this.workIds,
    required this.paperById,
    required this.onTapPaper,
  });

  final List<String> workIds;
  final Map<String, IncludedPaperItem> paperById;
  final ValueChanged<String> onTapPaper;

  String _shortLabel(String workId) {
    final item = paperById[workId];
    final work = item?.work;
    final rawTitle = work?.title.trim() ?? '';
    if (work != null && rawTitle.isNotEmpty) {
      final authorYear = work.shortAuthorYearLabel();
      const maxTitleLen = 36;
      final shortTitle = rawTitle.length > maxTitleLen
          ? '${rawTitle.substring(0, maxTitleLen - 2).trimRight()}…'
          : rawTitle;
      return '$authorYear — $shortTitle';
    }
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
      final tier = item?.corpusTier;
      final suffix =
          tier != null ? '\n[${tier.fullLabel}] ${tier.epistemicRole}' : '';
      return '$rawTitle$suffix';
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
              label: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Flexible(
                    child: Text(
                      _shortLabel(workId),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (paperById[workId]?.hasFulltextMismatch == true) ...<Widget>[
                    const SizedBox(width: 4),
                    FulltextMismatchBadge(
                      work: paperById[workId]?.work,
                      compact: true,
                      iconOnly: true,
                    ),
                  ],
                ],
              ),
              visualDensity: VisualDensity.compact,
              onPressed: () => onTapPaper(workId),
            ),
          ),
      ],
    );
  }
}

/// Inline dismissible error banner for chat and synthesis panes.
class InlineErrorBanner extends StatelessWidget {
  const InlineErrorBanner({
    super.key,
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
class SimpleMarkdownText extends StatelessWidget {
  const SimpleMarkdownText({
    super.key,
    required this.text,
    this.paperById,
    this.onTapPaper,
  });

  final String text;
  final Map<String, IncludedPaperItem>? paperById;
  final ValueChanged<String>? onTapPaper;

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
                      skimColors,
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
            _parseInlineSpans(
              trimmed,
              baseStyle,
              boldStyle,
              codeStyle,
              skimColors,
            ),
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
    SkimColors skimColors,
  ) {
    final lookup = paperById;
    if (lookup == null) {
      return TextSpan(
        style: baseStyle,
        children: _parseFormattingSpans(input, baseStyle, boldStyle, codeStyle),
      );
    }

    final tokens = parseInlineCitations(input, lookup);
    final spans = <InlineSpan>[];
    for (final token in tokens) {
      switch (token) {
        case InlineTextToken(:final text):
          spans.addAll(
            _parseFormattingSpans(text, baseStyle, boldStyle, codeStyle),
          );
        case InlineCitationChipToken():
          final matchedItem = lookup[token.workId];
          final hasMismatch = matchedItem?.hasFulltextMismatch == true;
          final tapHandler = onTapPaper;
          spans.add(
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: _ChatInlineCitationChip(
                token: token,
                skimColors: skimColors,
                hasFulltextMismatch: hasMismatch,
                mismatchTooltip: matchedItem?.fulltextMismatchReason,
                onTap: (token.isKnownPaper && tapHandler != null)
                    ? () => tapHandler(token.workId)
                    : null,
              ),
            ),
          );
      }
    }
    return TextSpan(style: baseStyle, children: spans);
  }

  List<InlineSpan> _parseFormattingSpans(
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
    return spans;
  }
}

class _ChatInlineCitationChip extends StatelessWidget {
  const _ChatInlineCitationChip({
    required this.token,
    required this.skimColors,
    required this.hasFulltextMismatch,
    this.mismatchTooltip,
    this.onTap,
  });

  final InlineCitationChipToken token;
  final SkimColors skimColors;
  final bool hasFulltextMismatch;
  final String? mismatchTooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final accent = switch (token.tier) {
      CorpusTier.coreAnchor => skimColors.defer,
      CorpusTier.peripheralBridging => skimColors.info,
      CorpusTier.negativeBoundary => skimColors.exclude,
      null => skimColors.neutral,
    };

    final chip = Container(
      margin: const EdgeInsets.symmetric(horizontal: 1.5, vertical: 0.5),
      padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: token.isKnownPaper ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: accent.withValues(alpha: token.isKnownPaper ? 0.42 : 0.22),
          width: 0.8,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            token.label,
            style: TextStyle(
              fontFamily: SkimTheme.monoFontFamily,
              fontSize: 10.5,
              fontWeight: token.isKnownPaper ? FontWeight.w700 : FontWeight.w500,
              color: token.isKnownPaper ? accent : skimColors.subtleText,
              height: 1.15,
            ),
          ),
          if (hasFulltextMismatch) ...<Widget>[
            const SizedBox(width: 3),
            Icon(
              Icons.warning_amber_rounded,
              size: 11,
              color: skimColors.defer,
            ),
          ],
        ],
      ),
    );

    final tooltipMessage = token.isKnownPaper
        ? (hasFulltextMismatch
            ? 'Open paper: ${token.label}\nPossible wrong full-text file${mismatchTooltip != null && mismatchTooltip!.trim().isNotEmpty ? ': ${mismatchTooltip!.trim()}' : ''}'
            : 'Open paper: ${token.label}')
        : 'Unresolved reference (${token.workId})';

    if (onTap == null) {
      return Tooltip(
        message: tooltipMessage,
        child: chip,
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 0.5),
      child: Tooltip(
        message: tooltipMessage,
        child: InkWell(
          borderRadius: BorderRadius.circular(5),
          onTap: onTap,
          child: chip,
        ),
      ),
    );
  }
}

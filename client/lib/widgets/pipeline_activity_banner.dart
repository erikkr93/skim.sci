import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';

/// Slim telemetry bar rendered directly below the AppBar while a tracked
/// pipeline job is active/recently completed or an external scan/analysis is
/// detected for the active area.
class PipelineActivityBanner extends ConsumerStatefulWidget {
  const PipelineActivityBanner({
    super.key,
    required this.area,
    this.onOpenTriage,
    this.onRefreshNow,
  });

  final ScientificArea area;
  final VoidCallback? onOpenTriage;
  final VoidCallback? onRefreshNow;

  @override
  ConsumerState<PipelineActivityBanner> createState() =>
      _PipelineActivityBannerState();
}

class _PipelineActivityBannerState
    extends ConsumerState<PipelineActivityBanner> {
  Timer? _tickerTimer;
  DateTime _now = DateTime.now().toUtc();
  String? _dismissedExternalKey;

  void _syncTicker(bool shouldTick) {
    if (shouldTick) {
      if (_tickerTimer != null) return;
      _tickerTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() {
          _now = DateTime.now().toUtc();
        });
      });
    } else {
      _tickerTimer?.cancel();
      _tickerTimer = null;
    }
  }

  @override
  void dispose() {
    _tickerTimer?.cancel();
    _tickerTimer = null;
    super.dispose();
  }

  String _formatElapsed(Duration duration) {
    final totalSeconds = duration.isNegative ? 0 : duration.inSeconds;
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    final mm = minutes.toString().padLeft(2, '0');
    final ss = seconds.toString().padLeft(2, '0');
    return '$mm:$ss';
  }

  Future<void> _openWorkflowUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      return;
    }
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // Ignore launcher failures in unsupported or test environments.
    }
  }

  void _defaultRefresh() {
    final areaId = widget.area.id;
    ref.invalidate(areasProvider);
    ref.invalidate(scanRunsProvider(areaId));
    ref.invalidate(triageCandidatesProvider(areaId));
    ref.invalidate(includedPapersProvider(areaId));
    ref.invalidate(paperQuestionAnswersProvider(areaId));
    ref.invalidate(synthesisAnswersProvider(areaId));
    ref.invalidate(questionsProvider(areaId));
  }

  @override
  Widget build(BuildContext context) {
    final areaId = widget.area.id;
    final activeJob = ref.watch(areaPipelineJobProvider(areaId));
    final scanRuns =
        ref.watch(scanRunsProvider(areaId)).valueOrNull ?? const <AreaScanRun>[];
    final included = ref.watch(includedPapersProvider(areaId)).valueOrNull ??
        const <IncludedPaperItem>[];
    final tabIndex = ref.watch(activeTabIndexProvider);

    AreaScanRun? runningExternalScan;
    for (final run in scanRuns) {
      if (run.status == ScanRunStatus.running) {
        if (runningExternalScan == null ||
            run.startedAt.toUtc().isBefore(
                  runningExternalScan.startedAt.toUtc(),
                )) {
          runningExternalScan = run;
        }
      }
    }

    var processingCount = 0;
    DateTime? earliestProcessingAt;
    for (final item in included) {
      if (item.analysisStatus == AnalysisStatus.processing) {
        processingCount += 1;
        final updated = item.analysis?.updatedAt.toUtc();
        if (updated != null &&
            (earliestProcessingAt == null ||
                updated.isBefore(earliestProcessingAt))) {
          earliestProcessingAt = updated;
        }
      }
    }

    final _BannerViewState? viewState;
    if (activeJob != null) {
      _dismissedExternalKey = null;
      final isFailed = activeJob.isCompleted &&
          (activeJob.completionSummary?.toLowerCase().contains('failed') ??
              false);
      viewState = _BannerViewState(
        label: activeJob.isCompleted
            ? (activeJob.completionSummary ?? 'Pipeline complete')
            : activeJob.label,
        startedAt: activeJob.startedAt.toUtc(),
        endedAt: activeJob.completedAt?.toUtc(),
        isRunning: activeJob.isRunning,
        isCompleted: activeJob.isCompleted,
        isFailed: isFailed,
        isScanKind: activeJob.isScanLike,
        showOpenTriage:
            activeJob.isCompleted && activeJob.isScanLike && tabIndex != 0,
        workflowUrl: activeJob.workflowUrl,
        onDismiss: () {
          ref.read(pipelineActivityProvider.notifier).dismissAreaJob(areaId);
        },
      );
    } else if (runningExternalScan != null || processingCount > 0) {
      final externalKey =
          '$areaId:${runningExternalScan?.id ?? 'none'}:$processingCount';
      if (_dismissedExternalKey == externalKey) {
        viewState = null;
      } else {
        final String label;
        if (runningExternalScan != null && processingCount > 0) {
          label = 'Scan running · $processingCount '
              '${processingCount == 1 ? 'paper' : 'papers'} analyzing';
        } else if (runningExternalScan != null) {
          label = 'Scan running';
        } else {
          label = processingCount == 1
              ? '1 paper analyzing'
              : '$processingCount papers analyzing';
        }
        final startedAt = (runningExternalScan?.startedAt.toUtc() ??
            earliestProcessingAt ??
            _now);
        viewState = _BannerViewState(
          label: label,
          startedAt: startedAt,
          isRunning: true,
          isCompleted: false,
          isFailed: false,
          isScanKind: runningExternalScan != null,
          showOpenTriage: false,
          onDismiss: () {
            setState(() {
              _dismissedExternalKey = externalKey;
            });
          },
        );
      }
    } else {
      _dismissedExternalKey = null;
      viewState = null;
    }

    _syncTicker(viewState != null && viewState.isRunning);

    if (viewState == null) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isCompact = MediaQuery.sizeOf(context).width < 560;

    final Color accentColor;
    if (viewState.isFailed) {
      accentColor = skimColors.exclude;
    } else if (viewState.isCompleted) {
      accentColor = skimColors.include;
    } else if (viewState.isScanKind) {
      accentColor = scheme.primary;
    } else {
      accentColor = skimColors.info;
    }

    final elapsedDuration = (viewState.endedAt ?? _now).difference(
      viewState.startedAt,
    );
    final elapsedText = _formatElapsed(elapsedDuration);
    final background = Color.alphaBlend(
      accentColor.withValues(alpha: isDark ? 0.12 : 0.08),
      skimColors.elevatedBg,
    );
    final borderColor = accentColor.withValues(alpha: isDark ? 0.42 : 0.30);

    final Widget statusAndLabel = Row(
      children: <Widget>[
        _StatusIndicator(
          color: accentColor,
          isRunning: viewState.isRunning,
          isFailed: viewState.isFailed,
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            viewState.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurface,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
          decoration: BoxDecoration(
            color: skimColors.cardBg.withValues(alpha: isDark ? 0.72 : 0.85),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: accentColor.withValues(alpha: isDark ? 0.36 : 0.28),
            ),
          ),
          child: Text(
            elapsedText,
            style: TextStyle(
              color: accentColor,
              fontFamily: SkimTheme.monoFontFamily,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              height: 1.15,
              fontFeatures: const <FontFeature>[
                FontFeature.tabularFigures(),
              ],
            ),
          ),
        ),
      ],
    );

    final Widget actionControls = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (viewState.showOpenTriage) ...<Widget>[
          _BannerChipButton(
            label: 'Open Triage',
            color: accentColor,
            icon: Icons.style_outlined,
            onPressed: widget.onOpenTriage ??
                () {
                  ref.read(activeTabIndexProvider.notifier).state = 0;
                },
          ),
          const SizedBox(width: 4),
        ],
        if (isCompact)
          IconButton(
            tooltip: 'Refresh now',
            icon: Icon(
              Icons.refresh_rounded,
              size: 17,
              color: skimColors.subtleText,
            ),
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            padding: EdgeInsets.zero,
            onPressed: widget.onRefreshNow ?? _defaultRefresh,
          )
        else
          TextButton.icon(
            style: TextButton.styleFrom(
              foregroundColor: scheme.onSurface,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(
                horizontal: 8,
                vertical: 4,
              ),
              minimumSize: const Size(0, 28),
              textStyle: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            onPressed: widget.onRefreshNow ?? _defaultRefresh,
            icon: const Icon(Icons.refresh_rounded, size: 15),
            label: const Text('Refresh now'),
          ),
        if (viewState.workflowUrl != null)
          IconButton(
            tooltip: 'Open Actions run',
            icon: Icon(
              Icons.open_in_new_rounded,
              size: 16,
              color: skimColors.subtleText,
            ),
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            padding: EdgeInsets.zero,
            onPressed: () => _openWorkflowUrl(viewState!.workflowUrl!),
          ),
        IconButton(
          tooltip: 'Dismiss',
          icon: Icon(
            Icons.close_rounded,
            size: 16,
            color: skimColors.subtleText,
          ),
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          padding: EdgeInsets.zero,
          onPressed: viewState.onDismiss,
        ),
      ],
    );

    final bool stackActions = isCompact && viewState.showOpenTriage;

    return Material(
      color: background,
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.symmetric(
          horizontal: isCompact ? 12 : 16,
          vertical: 6,
        ),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: borderColor)),
        ),
        child: stackActions
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  statusAndLabel,
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerRight,
                    child: actionControls,
                  ),
                ],
              )
            : Row(
                children: <Widget>[
                  Expanded(child: statusAndLabel),
                  const SizedBox(width: 6),
                  actionControls,
                ],
              ),
      ),
    );
  }
}

class _BannerViewState {
  const _BannerViewState({
    required this.label,
    required this.startedAt,
    required this.isRunning,
    required this.isCompleted,
    required this.isFailed,
    required this.isScanKind,
    required this.showOpenTriage,
    required this.onDismiss,
    this.endedAt,
    this.workflowUrl,
  });

  final String label;
  final DateTime startedAt;
  final DateTime? endedAt;
  final bool isRunning;
  final bool isCompleted;
  final bool isFailed;
  final bool isScanKind;
  final bool showOpenTriage;
  final String? workflowUrl;
  final VoidCallback onDismiss;
}

class _StatusIndicator extends StatelessWidget {
  const _StatusIndicator({
    required this.color,
    required this.isRunning,
    required this.isFailed,
  });

  final Color color;
  final bool isRunning;
  final bool isFailed;

  @override
  Widget build(BuildContext context) {
    if (isRunning) {
      return Container(
        width: 9,
        height: 9,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: color.withValues(alpha: 0.50),
              blurRadius: 6,
            ),
          ],
        ),
      );
    }
    return Icon(
      isFailed ? Icons.error_rounded : Icons.check_circle_rounded,
      size: 16,
      color: color,
    );
  }
}

class _BannerChipButton extends StatelessWidget {
  const _BannerChipButton({
    required this.label,
    required this.color,
    required this.icon,
    required this.onPressed,
  });

  final String label;
  final Color color;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return TextButton.icon(
      style: TextButton.styleFrom(
        foregroundColor: color,
        backgroundColor: color.withValues(alpha: isDark ? 0.18 : 0.12),
        side: BorderSide(color: color.withValues(alpha: isDark ? 0.45 : 0.34)),
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        minimumSize: const Size(0, 28),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        textStyle: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
      onPressed: onPressed,
      icon: Icon(icon, size: 14),
      label: Text(label),
    );
  }
}

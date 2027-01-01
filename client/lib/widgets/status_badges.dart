import 'package:flutter/material.dart';

import '../models/skim_models.dart';
import '../theme/skim_theme.dart';

class StatusPill extends StatelessWidget {
  const StatusPill({
    super.key,
    required this.label,
    required this.color,
    this.icon,
    this.compact = false,
    this.tabularFigures = false,
    this.emphasized = false,
    this.tooltip,
  });

  final String label;
  final Color color;
  final IconData? icon;
  final bool compact;
  final bool tabularFigures;
  final bool emphasized;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fillAlpha = emphasized
        ? (isDark ? 0.24 : 0.16)
        : (isDark ? 0.16 : 0.11);
    final borderAlpha = emphasized
        ? (isDark ? 0.58 : 0.48)
        : (isDark ? 0.36 : 0.28);

    final pill = Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 3.5 : 5,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: fillAlpha),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: color.withValues(alpha: borderAlpha),
          width: emphasized ? 1.2 : 1.0,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: compact ? 12 : 14, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: compact ? 11 : 12,
              fontWeight: emphasized ? FontWeight.w700 : FontWeight.w600,
              letterSpacing: 0.1,
              height: 1.1,
              fontFeatures: tabularFigures
                  ? const <FontFeature>[FontFeature.tabularFigures()]
                  : null,
            ),
          ),
        ],
      ),
    );

    final trimmedTooltip = tooltip?.trim();
    if (trimmedTooltip != null && trimmedTooltip.isNotEmpty) {
      return MouseRegion(
        cursor: SystemMouseCursors.help,
        child: Tooltip(
          message: trimmedTooltip,
          child: pill,
        ),
      );
    }
    return pill;
  }
}

class CorpusTierBadge extends StatelessWidget {
  const CorpusTierBadge({
    super.key,
    required this.tier,
    this.compact = true,
    this.useShortLabel = false,
    this.labelOverride,
    this.tooltipOverride,
  });

  final CorpusTier tier;
  final bool compact;
  final bool useShortLabel;
  final String? labelOverride;
  final String? tooltipOverride;

  @override
  Widget build(BuildContext context) {
    final skimColors = SkimColors.of(context);
    final (Color color, IconData icon, bool emphasized) = switch (tier) {
      CorpusTier.coreAnchor => (skimColors.defer, Icons.star_rounded, true),
      CorpusTier.peripheralBridging => (
          skimColors.info,
          Icons.alt_route_rounded,
          false,
        ),
      CorpusTier.negativeBoundary => (
          skimColors.exclude,
          Icons.block_rounded,
          false,
        ),
    };
    return StatusPill(
      label: labelOverride ?? (useShortLabel ? tier.shortLabel : tier.fullLabel),
      color: color,
      icon: icon,
      compact: compact,
      emphasized: emphasized,
      tooltip: tooltipOverride ?? tier.tooltipMessage,
    );
  }
}

class AnalysisStatusBadge extends StatelessWidget {
  const AnalysisStatusBadge({
    super.key,
    required this.status,
    this.compact = true,
  });

  final AnalysisStatus status;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final skimColors = SkimColors.of(context);
    final (String label, Color color, IconData icon, bool emphasized) =
        switch (status) {
      AnalysisStatus.queued => (
          status.label,
          skimColors.neutral,
          Icons.schedule_rounded,
          false,
        ),
      AnalysisStatus.processing => (
          'Processing…',
          skimColors.info,
          Icons.autorenew_rounded,
          true,
        ),
      AnalysisStatus.completed => (
          status.label,
          skimColors.include,
          Icons.check_circle_outline_rounded,
          false,
        ),
      AnalysisStatus.failed => (
          status.label,
          skimColors.exclude,
          Icons.error_outline_rounded,
          false,
        ),
    };
    return StatusPill(
      label: label,
      color: color,
      icon: icon,
      compact: compact,
      emphasized: emphasized,
    );
  }
}

class AnalysisDepthBadge extends StatelessWidget {
  const AnalysisDepthBadge({
    super.key,
    required this.depth,
    this.hasStoredFulltext = false,
    this.compact = true,
  });

  final AnalysisDepth depth;
  final bool hasStoredFulltext;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final (String label, Color color, IconData icon) = switch (depth) {
      AnalysisDepth.fullText => (
          depth.label,
          theme.colorScheme.primary,
          Icons.description_outlined,
        ),
      AnalysisDepth.abstractOnly when hasStoredFulltext => (
          'Full text ready',
          skimColors.info,
          Icons.task_alt_rounded,
        ),
      AnalysisDepth.abstractOnly => (
          depth.label,
          skimColors.defer,
          Icons.short_text_rounded,
        ),
    };
    return StatusPill(
      label: label,
      color: color,
      icon: icon,
      compact: compact,
    );
  }
}

class RelationTypeBadge extends StatelessWidget {
  const RelationTypeBadge({
    super.key,
    required this.type,
    this.compact = true,
  });

  final RelationType type;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final (Color color, IconData icon) = switch (type) {
      RelationType.extendsWork => (
          theme.colorScheme.primary,
          Icons.trending_up,
        ),
      RelationType.contradicts => (skimColors.exclude, Icons.call_split),
      RelationType.replicates => (
          skimColors.include,
          Icons.verified_outlined,
        ),
      RelationType.borrowsMethod => (
          skimColors.frontier,
          Icons.build_outlined,
        ),
      RelationType.opensNewBranch => (skimColors.info, Icons.alt_route),
      RelationType.supersedes => (skimColors.defer, Icons.upgrade),
      RelationType.related => (skimColors.neutral, Icons.link),
    };
    return StatusPill(
      label: type.label,
      color: color,
      icon: icon,
      compact: compact,
    );
  }
}

class QuestionStatusBadge extends StatelessWidget {
  const QuestionStatusBadge({
    super.key,
    required this.status,
    this.compact = true,
  });

  final QuestionStatus status;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final Color color = switch (status) {
      QuestionStatus.open => skimColors.frontier,
      QuestionStatus.active => theme.colorScheme.primary,
      QuestionStatus.partiallyAddressed => skimColors.defer,
      QuestionStatus.resolved => skimColors.include,
      QuestionStatus.split => skimColors.info,
      QuestionStatus.merged => skimColors.neutral,
      QuestionStatus.dismissed => skimColors.exclude,
      QuestionStatus.archived => skimColors.neutral,
    };
    return StatusPill(
      label: status.label,
      color: color,
      compact: compact,
    );
  }
}

class ChannelBadge extends StatelessWidget {
  const ChannelBadge({super.key, required this.channel});

  final String channel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final label = _friendlyChannelName(channel);
    final badge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: skimColors.elevatedBg,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: skimColors.border),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: skimColors.subtleText,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.15,
        ),
      ),
    );
    if (channel == 'seed') {
      return MouseRegion(
        cursor: SystemMouseCursors.help,
        child: Tooltip(
          message: CorpusTier.coreAnchor.tooltipMessage,
          child: badge,
        ),
      );
    }
    return badge;
  }

  String _friendlyChannelName(String raw) {
    return switch (raw) {
      'openalex' => 'OpenAlex',
      'arxiv' => 'arXiv',
      'biorxiv' => 'bioRxiv',
      'medrxiv' => 'medRxiv',
      'epmc' || 'europe_pmc' => 'Europe PMC',
      'semantic_scholar_rec' || 's2_rec' => 'S2 Recs',
      'semantic_scholar_citation' || 'citation' => 'Citation',
      'seed' => 'Core Anchor',
      _ => raw.replaceAll('_', ' '),
    };
  }
}

class ScoreBadge extends StatelessWidget {
  const ScoreBadge({
    super.key,
    required this.label,
    required this.score,
  });

  final String label;
  final double score;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final clamped = score.clamp(0.0, 1.0);
    final pct = (clamped * 100).round();
    final Color color;
    if (clamped >= 0.75) {
      color = skimColors.include;
    } else if (clamped >= 0.5) {
      color = theme.colorScheme.primary;
    } else {
      color = skimColors.neutral;
    }
    return StatusPill(
      label: '$label $pct%',
      color: color,
      compact: true,
      tabularFigures: true,
    );
  }
}

/// Warning indicator shown when an uploaded full-text file appears not to
/// match the expected paper metadata.
class FulltextMismatchBadge extends StatelessWidget {
  const FulltextMismatchBadge({
    super.key,
    this.work,
    this.match,
    this.reason,
    this.compact = true,
    this.iconOnly = false,
  });

  final Work? work;
  final FulltextMetadataMatch? match;
  final String? reason;
  final bool compact;
  final bool iconOnly;

  @override
  Widget build(BuildContext context) {
    final skimColors = SkimColors.of(context);
    final effectiveMatch = match ?? work?.fulltextMatch;
    final trimmedReason = reason?.trim();
    final effectiveReason =
        (trimmedReason != null && trimmedReason.isNotEmpty)
            ? trimmedReason
            : (effectiveMatch?.reason.trim() ?? '');

    final String tooltipText;
    if (effectiveMatch != null) {
      tooltipText = effectiveMatch.tooltipMessageFor(work);
    } else {
      final lines = <String>['Possible wrong full-text file'];
      if (effectiveReason.isNotEmpty) {
        lines.add(effectiveReason);
      }
      if (work != null) {
        lines.add('Expected: ${work!.title}');
      }
      tooltipText = lines.join('\n');
    }

    if (iconOnly) {
      return MouseRegion(
        cursor: SystemMouseCursors.help,
        child: Tooltip(
          message: tooltipText,
          child: Icon(
            Icons.warning_amber_rounded,
            size: compact ? 16 : 18,
            color: skimColors.defer,
          ),
        ),
      );
    }

    return StatusPill(
      label: 'File mismatch',
      color: skimColors.defer,
      icon: Icons.warning_amber_rounded,
      compact: compact,
      emphasized: true,
      tooltip: tooltipText,
    );
  }
}

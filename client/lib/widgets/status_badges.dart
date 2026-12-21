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
  });

  final String label;
  final Color color;
  final IconData? icon;
  final bool compact;
  final bool tabularFigures;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fillAlpha = isDark ? 0.16 : 0.11;
    final borderAlpha = isDark ? 0.36 : 0.28;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 3.5 : 5,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: fillAlpha),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: borderAlpha)),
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
              fontWeight: FontWeight.w600,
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
    final (Color color, IconData icon) = switch (status) {
      AnalysisStatus.queued => (skimColors.neutral, Icons.schedule),
      AnalysisStatus.processing => (skimColors.info, Icons.autorenew),
      AnalysisStatus.completed => (
          skimColors.include,
          Icons.check_circle_outline,
        ),
      AnalysisStatus.failed => (skimColors.exclude, Icons.error_outline),
    };
    return StatusPill(
      label: status.label,
      color: color,
      icon: icon,
      compact: compact,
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
    return Container(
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
      'seed' => 'Seed',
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

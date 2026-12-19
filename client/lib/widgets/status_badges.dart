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
  });

  final String label;
  final Color color;
  final IconData? icon;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 3 : 5,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.28)),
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
              height: 1.1,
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
    final (Color color, IconData icon) = switch (status) {
      AnalysisStatus.queued => (const Color(0xFF64748B), Icons.schedule),
      AnalysisStatus.processing => (
          const Color(0xFF0284C7),
          Icons.autorenew,
        ),
      AnalysisStatus.completed => (
          SkimTheme.includeGreen,
          Icons.check_circle_outline,
        ),
      AnalysisStatus.failed => (SkimTheme.excludeRed, Icons.error_outline),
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
    this.compact = true,
  });

  final AnalysisDepth depth;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final (Color color, IconData icon) = switch (depth) {
      AnalysisDepth.fullText => (SkimTheme.seedTeal, Icons.description_outlined),
      AnalysisDepth.abstractOnly => (
          SkimTheme.deferAmber,
          Icons.short_text_rounded,
        ),
    };
    return StatusPill(
      label: depth.label,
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
    final (Color color, IconData icon) = switch (type) {
      RelationType.extendsWork => (SkimTheme.seedTeal, Icons.trending_up),
      RelationType.contradicts => (SkimTheme.excludeRed, Icons.call_split),
      RelationType.replicates => (SkimTheme.includeGreen, Icons.verified_outlined),
      RelationType.borrowsMethod => (const Color(0xFF4F46E5), Icons.build_outlined),
      RelationType.opensNewBranch => (const Color(0xFF7C3AED), Icons.alt_route),
      RelationType.supersedes => (SkimTheme.deferAmber, Icons.upgrade),
      RelationType.related => (const Color(0xFF64748B), Icons.link),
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
    final Color color = switch (status) {
      QuestionStatus.open => const Color(0xFF475569),
      QuestionStatus.active => SkimTheme.seedTeal,
      QuestionStatus.partiallyAddressed => SkimTheme.deferAmber,
      QuestionStatus.resolved => SkimTheme.includeGreen,
      QuestionStatus.archived => const Color(0xFF64748B),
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
    final label = _friendlyChannelName(channel);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w500,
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
    final clamped = score.clamp(0.0, 1.0);
    final pct = (clamped * 100).round();
    final Color color;
    if (clamped >= 0.75) {
      color = SkimTheme.includeGreen;
    } else if (clamped >= 0.5) {
      color = SkimTheme.seedTeal;
    } else {
      color = const Color(0xFF64748B);
    }
    return StatusPill(
      label: '$label $pct%',
      color: color,
      compact: true,
    );
  }
}

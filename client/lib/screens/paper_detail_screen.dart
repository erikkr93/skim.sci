import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../widgets/status_badges.dart';

/// Full-page route wrapper for mobile viewports.
class PaperDetailScreen extends StatelessWidget {
  const PaperDetailScreen({super.key, required this.item});

  final IncludedPaperItem item;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Paper analysis')),
      body: PaperDetailPane(item: item),
    );
  }
}

/// Reusable detail panel rendered inline on desktop split-view and pushed on mobile.
class PaperDetailPane extends ConsumerStatefulWidget {
  const PaperDetailPane({super.key, required this.item});

  final IncludedPaperItem item;

  @override
  ConsumerState<PaperDetailPane> createState() => _PaperDetailPaneState();
}

const Color _seedGold = Color(0xFFD97706);

class _PaperDetailPaneState extends ConsumerState<PaperDetailPane> {
  bool _uploadingPdf = false;
  bool _togglingPriority = false;
  int? _priorityOverride;

  @override
  void didUpdateWidget(covariant PaperDetailPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.candidate.id != widget.item.candidate.id ||
        oldWidget.item.priority != widget.item.priority) {
      _priorityOverride = null;
    }
  }

  bool get _isPriority1 {
    final override = _priorityOverride;
    if (override != null) return override == 1;
    return widget.item.isPriority1;
  }

  Future<void> _togglePriority() async {
    if (_togglingPriority) return;
    final nextPriority = _isPriority1 ? 2 : 1;
    setState(() => _togglingPriority = true);
    try {
      await ref.read(skimRepositoryProvider).setCandidatePriority(
            candidateId: widget.item.candidate.id,
            priority: nextPriority,
          );
      ref.invalidate(includedPapersProvider(widget.item.areaId));
      ref.invalidate(seedPapersProvider(widget.item.areaId));
      if (!mounted) return;
      setState(() => _priorityOverride = nextPriority);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            nextPriority == 1
                ? 'Promoted to Seed (Priority 1).'
                : 'Moved to Priority 2.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not update priority: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _togglingPriority = false);
      }
    }
  }

  Future<void> _openUrl(Uri uri) async {
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open $uri')),
      );
    }
  }

  Future<void> _attachPdf() async {
    setState(() => _uploadingPdf = true);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const <String>['pdf'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;

      final file = result.files.single;
      final bytes = file.bytes;
      if (bytes == null || bytes.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not read selected PDF bytes.')),
        );
        return;
      }

      final path = await ref.read(skimRepositoryProvider).uploadManualPdf(
            areaId: widget.item.areaId,
            workId: widget.item.workId,
            bytes: bytes,
          );
      ref.invalidate(includedPapersProvider(widget.item.areaId));

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Uploaded "${file.name}" to $path and queued re-analysis.',
          ),
        ),
      );
    } on StorageException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Upload failed: ${e.message}')),
      );
    } on FormatException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not upload PDF: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _uploadingPdf = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final item = widget.item;
    final work = item.work;
    final analysis = item.analysis;
    final structured = analysis?.findingsStructured ?? const FindingsStructured();
    final primaryUrl = work?.primaryUrl;
    final publishedAt = work?.publishedAt;
    final published =
        publishedAt != null ? DateFormat.yMMMd().format(publishedAt) : null;
    final venue = work?.venue;
    final abstractText = work?.abstractText;
    final failedError =
        analysis?.status == AnalysisStatus.failed ? analysis?.errorMessage : null;
    final findingsSummary = analysis?.mainFindingsSummary;
    final frontierSummary = analysis?.frontierMovementSummary;
    final methodsTags = analysis?.methodsTags ?? const <String>[];
    final datasetsTags = analysis?.datasetsTags ?? const <String>[];
    final modelUsed = analysis?.modelUsed;

    final relationsAsync = ref.watch(
      paperRelationsProvider(
        PaperRelationsQuery(areaId: item.areaId, workId: item.workId),
      ),
    );
    final extractionQuestionsAsync =
        ref.watch(extractionQuestionsProvider(item.areaId));
    final questionAnswersAsync =
        ref.watch(paperQuestionAnswersProvider(item.areaId));
    final isSeed = _isPriority1;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: <Widget>[
                  StatusPill(
                    label: isSeed ? 'P1 Seed' : 'Priority 2',
                    color: isSeed ? _seedGold : const Color(0xFF64748B),
                    icon: isSeed ? Icons.star_rounded : Icons.label_outline,
                    compact: false,
                  ),
                  AnalysisStatusBadge(status: item.analysisStatus, compact: false),
                  AnalysisDepthBadge(depth: item.analysisDepth, compact: false),
                  if (analysis?.noveltyScore != null)
                    ScoreBadge(label: 'Novelty', score: analysis!.noveltyScore!),
                  if (work != null)
                    StatusPill(
                      label: work.fulltextSource.label,
                      color: const Color(0xFF475569),
                      compact: false,
                    ),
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
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: <Widget>[
                  OutlinedButton.icon(
                    onPressed: _togglingPriority ? null : _togglePriority,
                    style: isSeed
                        ? OutlinedButton.styleFrom(
                            foregroundColor: _seedGold,
                            side: BorderSide(
                              color: _seedGold.withValues(alpha: 0.6),
                            ),
                          )
                        : null,
                    icon: _togglingPriority
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            isSeed
                                ? Icons.star_rounded
                                : Icons.star_border_rounded,
                            size: 18,
                          ),
                    label: Text(
                      isSeed ? 'Seed (P1) · Demote to P2' : 'Promote to Seed (P1)',
                    ),
                  ),
                  if (primaryUrl != null)
                    FilledButton.tonalIcon(
                      onPressed: () => _openUrl(primaryUrl),
                      icon: const Icon(Icons.open_in_new, size: 18),
                      label: Text(
                        work?.doi != null
                            ? 'Open DOI'
                            : work?.arxivId != null
                                ? 'Open arXiv'
                                : 'Open OA URL',
                      ),
                    ),
                  OutlinedButton.icon(
                    onPressed: _uploadingPdf ? null : _attachPdf,
                    icon: _uploadingPdf
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.upload_file_outlined, size: 18),
                    label: Text(_uploadingPdf ? 'Uploading...' : 'Attach PDF'),
                  ),
                ],
              ),
              if (failedError != null) ...<Widget>[
                const SizedBox(height: 18),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.errorContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    'Analysis failed: $failedError',
                    style: TextStyle(color: theme.colorScheme.onErrorContainer),
                  ),
                ),
              ],
              if (analysis?.status == AnalysisStatus.queued ||
                  analysis?.status == AnalysisStatus.processing ||
                  analysis == null) ...<Widget>[
                const SizedBox(height: 18),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Row(
                      children: <Widget>[
                        const Icon(Icons.schedule, color: SkimTheme.seedTeal),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            analysis?.status == AnalysisStatus.processing
                                ? 'Deep analysis is currently running for this paper.'
                                : 'Queued for deep analysis. Run the analysis pipeline or wait for the daily job.',
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              if (findingsSummary != null &&
                  findingsSummary.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 22),
                _SectionCard(
                  title: 'Main findings',
                  icon: Icons.summarize_outlined,
                  child: Text(
                    findingsSummary,
                    style: theme.textTheme.bodyLarge,
                  ),
                ),
              ],
              if (!structured.isEmpty) ...<Widget>[
                const SizedBox(height: 16),
                _SectionCard(
                  title: 'Structured synthesis',
                  icon: Icons.science_outlined,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      if (structured.evidenceStrength != null) ...<Widget>[
                        Row(
                          children: <Widget>[
                            Text(
                              'Evidence strength: ',
                              style: theme.textTheme.labelLarge,
                            ),
                            StatusPill(
                              label: structured.evidenceStrength!,
                              color: _evidenceColor(structured.evidenceStrength!),
                              compact: true,
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (structured.coreClaim != null) ...<Widget>[
                        _LabeledParagraph(
                          label: 'Core claim',
                          text: structured.coreClaim!,
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (structured.methodology != null) ...<Widget>[
                        _LabeledParagraph(
                          label: 'Methodology',
                          text: structured.methodology!,
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (structured.keyResults.isNotEmpty) ...<Widget>[
                        _BulletList(
                          label: 'Key results',
                          items: structured.keyResults,
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (structured.limitations.isNotEmpty) ...<Widget>[
                        _BulletList(
                          label: 'Limitations',
                          items: structured.limitations,
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (structured.groundingQuotes.isNotEmpty) ...<Widget>[
                        Text(
                          'Grounding quotes',
                          style: theme.textTheme.labelLarge,
                        ),
                        const SizedBox(height: 6),
                        for (final quote in structured.groundingQuotes)
                          Container(
                            width: double.infinity,
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest
                                  .withValues(alpha: 0.55),
                              borderRadius: BorderRadius.circular(8),
                              border: const Border(
                                left: BorderSide(
                                  color: SkimTheme.seedTeal,
                                  width: 3,
                                ),
                              ),
                            ),
                            child: Text(
                              '"$quote"',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ],
              if (methodsTags.isNotEmpty || datasetsTags.isNotEmpty) ...<Widget>[
                const SizedBox(height: 16),
                _SectionCard(
                  title: 'Methods & datasets',
                  icon: Icons.label_outline,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      for (final tag in methodsTags)
                        Chip(
                          avatar: const Icon(Icons.build_outlined, size: 14),
                          label: Text(tag),
                        ),
                      for (final ds in datasetsTags)
                        Chip(
                          avatar: const Icon(Icons.dataset_outlined, size: 14),
                          label: Text(ds),
                        ),
                    ],
                  ),
                ),
              ],
              if (frontierSummary != null &&
                  frontierSummary.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 16),
                _SectionCard(
                  title: 'Frontier movement',
                  icon: Icons.explore_outlined,
                  child: Text(
                    frontierSummary,
                    style: theme.textTheme.bodyLarge,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              _SectionCard(
                title: 'Extracted table answers',
                icon: Icons.table_chart_outlined,
                child: _buildExtractedAnswersSection(
                  theme: theme,
                  workId: item.workId,
                  questionsAsync: extractionQuestionsAsync,
                  answersAsync: questionAnswersAsync,
                ),
              ),
              const SizedBox(height: 16),
              _SectionCard(
                title: 'Related papers in this area',
                icon: Icons.hub_outlined,
                child: relationsAsync.when(
                  loading: () => const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                  error: (Object e, StackTrace _) => Text(
                    'Could not load relations: $e',
                    style: theme.textTheme.bodySmall,
                  ),
                  data: (List<PaperRelation> relations) {
                    if (relations.isEmpty) {
                      return Text(
                        'No lineage edges recorded for this paper yet.',
                        style: theme.textTheme.bodySmall,
                      );
                    }
                    return Column(
                      children: <Widget>[
                        for (final rel in relations)
                          _RelationTile(
                            relation: rel,
                            currentWorkId: item.workId,
                            onSelectWork: (String targetId) {
                              ref
                                  .read(selectedPaperWorkIdProvider.notifier)
                                  .state = targetId;
                            },
                          ),
                      ],
                    );
                  },
                ),
              ),
              if (abstractText != null &&
                  abstractText.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 16),
                _SectionCard(
                  title: 'Abstract',
                  icon: Icons.article_outlined,
                  child: Text(
                    abstractText,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
              if (modelUsed != null) ...<Widget>[
                const SizedBox(height: 12),
                Text(
                  'Analyzed with $modelUsed',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildExtractedAnswersSection({
    required ThemeData theme,
    required String workId,
    required AsyncValue<List<AreaExtractionQuestion>> questionsAsync,
    required AsyncValue<List<PaperQuestionAnswer>> answersAsync,
  }) {
    if (questionsAsync.isLoading || answersAsync.isLoading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (questionsAsync.hasError || answersAsync.hasError) {
      return Text(
        'Could not load extracted table answers: '
        '${questionsAsync.error ?? answersAsync.error}',
        style: theme.textTheme.bodySmall,
      );
    }

    final questions = (questionsAsync.valueOrNull ??
            const <AreaExtractionQuestion>[])
        .toList()
      ..sort((AreaExtractionQuestion a, AreaExtractionQuestion b) {
        final orderCmp = a.displayOrder.compareTo(b.displayOrder);
        if (orderCmp != 0) return orderCmp;
        return a.label.compareTo(b.label);
      });
    final answersByQuestionId = <String, PaperQuestionAnswer>{};
    final allAnswers =
        answersAsync.valueOrNull ?? const <PaperQuestionAnswer>[];
    for (final ans in allAnswers) {
      if (ans.workId == workId) {
        answersByQuestionId[ans.questionId] = ans;
      }
    }

    if (answersByQuestionId.isEmpty) {
      return Text(
        'No extracted table answers recorded for this paper yet.',
        style: theme.textTheme.bodySmall,
      );
    }

    final questionRows = <Widget>[];
    for (final question in questions) {
      final ans = answersByQuestionId[question.id];
      if (ans == null) continue;
      final evidenceQuote = ans.evidenceQuote;
      final confidenceColor = switch (ans.confidence.toLowerCase()) {
        'high' => SkimTheme.includeGreen,
        'not_stated' => const Color(0xFF64748B),
        _ => SkimTheme.seedTeal,
      };
      final confidenceLabel = switch (ans.confidence.toLowerCase()) {
        'high' => 'High',
        'not_stated' => 'Not stated',
        _ => 'Medium',
      };

      questionRows.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text(
                    question.label,
                    style: theme.textTheme.labelLarge,
                  ),
                  StatusPill(
                    label: confidenceLabel,
                    color: confidenceColor,
                    compact: true,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                ans.answerText,
                style: theme.textTheme.bodyMedium,
              ),
              if (evidenceQuote != null &&
                  evidenceQuote.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(8),
                    border: const Border(
                      left: BorderSide(
                        color: SkimTheme.seedTeal,
                        width: 3,
                      ),
                    ),
                  ),
                  child: Text(
                    '"$evidenceQuote"',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (questionRows.isEmpty) {
      return Text(
        'No extracted table answers recorded for this paper yet.',
        style: theme.textTheme.bodySmall,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: questionRows,
    );
  }

  Color _evidenceColor(String strength) {
    return switch (strength.toLowerCase()) {
      'strong' => SkimTheme.includeGreen,
      'moderate' => SkimTheme.seedTeal,
      _ => SkimTheme.deferAmber,
    };
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.icon,
    required this.child,
  });

  final String title;
  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(icon, size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Text(title, style: theme.textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }
}

class _LabeledParagraph extends StatelessWidget {
  const _LabeledParagraph({required this.label, required this.text});

  final String label;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: theme.textTheme.labelLarge),
        const SizedBox(height: 4),
        Text(text, style: theme.textTheme.bodyMedium),
      ],
    );
  }
}

class _BulletList extends StatelessWidget {
  const _BulletList({required this.label, required this.items});

  final String label;
  final List<String> items;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: theme.textTheme.labelLarge),
        const SizedBox(height: 6),
        for (final entry in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Padding(
                  padding: EdgeInsets.only(top: 6, right: 8),
                  child: Icon(Icons.circle, size: 6),
                ),
                Expanded(
                  child: Text(entry, style: theme.textTheme.bodyMedium),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _RelationTile extends StatelessWidget {
  const _RelationTile({
    required this.relation,
    required this.currentWorkId,
    required this.onSelectWork,
  });

  final PaperRelation relation;
  final String currentWorkId;
  final ValueChanged<String> onSelectWork;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isOutgoing = relation.sourceWorkId == currentWorkId;
    final linkedWork = isOutgoing ? relation.targetWork : relation.sourceWork;
    final linkedId =
        isOutgoing ? relation.targetWorkId : relation.sourceWorkId;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              RelationTypeBadge(type: relation.relationType),
              Text(
                isOutgoing ? '→ prior work' : '← cited by newer work',
                style: theme.textTheme.bodySmall,
              ),
              if (relation.similarityScore != null)
                Text(
                  '${(relation.similarityScore!.clamp(0.0, 1.0) * 100).round()}% similar',
                  style: theme.textTheme.bodySmall,
                ),
            ],
          ),
          const SizedBox(height: 6),
          InkWell(
            onTap: () => onSelectWork(linkedId),
            child: Text(
              linkedWork?.title ?? 'Paper $linkedId',
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(relation.explanation, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }
}

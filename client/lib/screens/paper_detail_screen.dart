import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../utils/fulltext_metadata_verifier.dart';
import '../utils/fulltext_pdf_opener.dart';
import '../utils/vpn_fulltext_fetcher.dart';
import '../widgets/analysis_options_dialog.dart';
import '../widgets/fulltext_viewer_dialog.dart';
import '../widgets/status_badges.dart';

String _formatAcademicCitation(Work? work) {
  if (work == null) return 'Untitled paper';
  final parts = <String>[];
  final year = work.publishedAt?.year;
  final authorPart = year != null
      ? '${work.formattedAuthors} ($year).'
      : '${work.formattedAuthors}.';
  parts.add(authorPart);
  parts.add('${work.title.trim()}.');
  final venue = work.venue?.trim();
  if (venue != null && venue.isNotEmpty) {
    parts.add('$venue.');
  }
  final rawDoi = work.doi?.trim();
  if (rawDoi != null && rawDoi.isNotEmpty) {
    final clean = rawDoi.replaceFirst(RegExp(r'^https?://doi\.org/'), '');
    parts.add('https://doi.org/$clean');
  } else if (work.arxivId != null && work.arxivId!.trim().isNotEmpty) {
    parts.add('arXiv:${work.arxivId!.trim()}');
  } else if (work.primaryUrl != null) {
    parts.add(work.primaryUrl.toString());
  }
  return parts.join(' ');
}

({String value, String buttonLabel, String toastLabel})? _copyableDoiOrUrl(
  Work? work,
) {
  if (work == null) return null;
  final rawDoi = work.doi?.trim();
  if (rawDoi != null && rawDoi.isNotEmpty) {
    final clean = rawDoi.replaceFirst(RegExp(r'^https?://doi\.org/'), '');
    return (
      value: 'https://doi.org/$clean',
      buttonLabel: 'Copy DOI',
      toastLabel: 'DOI',
    );
  }
  final rawArxiv = work.arxivId?.trim();
  if (rawArxiv != null && rawArxiv.isNotEmpty) {
    return (
      value: 'https://arxiv.org/abs/$rawArxiv',
      buttonLabel: 'Copy arXiv',
      toastLabel: 'arXiv URL',
    );
  }
  final primary = work.primaryUrl;
  if (primary != null) {
    return (
      value: primary.toString(),
      buttonLabel: 'Copy URL',
      toastLabel: 'URL',
    );
  }
  return null;
}

enum _PaperMoreAction {
  viewFulltext,
  removeFulltext,
  copyCitation,
  copyIdentifier,
  returnToTriage,
}

/// Full-page route wrapper for mobile viewports and table row drill-downs.
class PaperDetailScreen extends ConsumerWidget {
  const PaperDetailScreen({super.key, required this.item});

  final IncludedPaperItem item;

  IncludedPaperItem _resolveLatest(WidgetRef ref) {
    final papers = ref.watch(includedPapersProvider(item.areaId)).valueOrNull;
    if (papers == null) return item;
    for (final candidate in papers) {
      if (candidate.workId == item.workId) {
        return candidate;
      }
    }
    return item;
  }

  Future<void> _copyCitation(BuildContext context, Work? work) async {
    final citation = _formatAcademicCitation(work);
    await Clipboard.setData(ClipboardData(text: citation));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        const SnackBar(
          duration: Duration(seconds: 2),
          content: Text('Citation copied to clipboard.'),
        ),
      );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeItem = _resolveLatest(ref);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Paper analysis'),
        actions: <Widget>[
          IconButton(
            tooltip: 'Copy citation',
            onPressed: () => _copyCitation(context, activeItem.work),
            icon: const Icon(Icons.format_quote_rounded),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: PaperDetailPane(item: activeItem, isPushedRoute: true),
    );
  }
}

/// Reusable detail panel rendered inline on desktop split-view and pushed on mobile.
class PaperDetailPane extends ConsumerStatefulWidget {
  const PaperDetailPane({
    super.key,
    required this.item,
    this.isPushedRoute = false,
  });

  final IncludedPaperItem item;
  final bool isPushedRoute;

  @override
  ConsumerState<PaperDetailPane> createState() => _PaperDetailPaneState();
}

class _PaperDetailPaneState extends ConsumerState<PaperDetailPane> {
  bool _uploadingPdf = false;
  bool _viewingFulltext = false;
  bool _removingFulltext = false;
  bool _fetchingVpn = false;
  bool _togglingPriority = false;
  bool _returningToTriage = false;
  bool _triggeringAnalysis = false;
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
                ? 'Promoted to Core Anchor (Tier 1 · Defining).'
                : 'Moved to Peripheral / Partial (Tier 2 · Bridging).',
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

  Future<void> _returnToTriage() async {
    if (_returningToTriage) return;
    setState(() => _returningToTriage = true);
    try {
      await ref.read(skimRepositoryProvider).updateCandidateDecision(
            candidateId: widget.item.candidate.id,
            decision: CandidateDecision.pending,
          );
      ref.invalidate(includedPapersProvider(widget.item.areaId));
      ref.invalidate(triageCandidatesProvider(widget.item.areaId));
      if (_isPriority1) {
        ref.invalidate(seedPapersProvider(widget.item.areaId));
      }
      if (ref.read(selectedPaperWorkIdProvider) == widget.item.workId) {
        ref.read(selectedPaperWorkIdProvider.notifier).state = null;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          const SnackBar(
            duration: Duration(seconds: 2),
            content: Text('Moved paper back to Triage queue.'),
          ),
        );
      if (widget.isPushedRoute && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not move paper to triage: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _returningToTriage = false);
      }
    }
  }

  Future<void> _copyText(String text, String message) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(message),
        ),
      );
  }

  Future<void> _openUrl(Uri uri) async {
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open $uri')),
      );
    }
  }

  String _resolveAreaName() {
    final areas =
        ref.read(areasProvider).valueOrNull ?? const <ScientificArea>[];
    for (final a in areas) {
      if (a.id == widget.item.areaId) {
        return a.name;
      }
    }
    return 'Current area';
  }

  Future<void> _launchSinglePaperAnalysis({
    String? modelOverride,
    bool isUpgrade = false,
  }) async {
    if (_triggeringAnalysis) return;
    final areaName = _resolveAreaName();
    final paperTitle = widget.item.work?.title.trim();
    final displayTitle = (paperTitle != null && paperTitle.isNotEmpty)
        ? paperTitle
        : 'Selected paper';

    setState(() => _triggeringAnalysis = true);
    try {
      final repo = ref.read(skimRepositoryProvider);
      await repo.queuePapersForReanalysis(
        areaId: widget.item.areaId,
        workIds: <String>[widget.item.workId],
      );
      final dispatch = await repo.triggerPipeline(
        mode: 'analyze',
        areaId: widget.item.areaId,
        workId: widget.item.workId,
        modelOverride: modelOverride,
      );
      ref.read(pipelineActivityProvider.notifier).recordLaunch(
            areaId: widget.item.areaId,
            areaName: areaName,
            mode: 'analyze',
            label: displayTitle,
            workId: widget.item.workId,
            dispatchResponse: dispatch,
          );
      ref.invalidate(includedPapersProvider(widget.item.areaId));
      if (!mounted) return;
      final suffix = modelOverride != null && modelOverride.isNotEmpty
          ? ' ($modelOverride)'
          : '';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isUpgrade
                ? 'Full-text upgrade triggered for this paper$suffix — '
                    'results will update automatically when ready.'
                : 'Analysis triggered for this paper$suffix — '
                    'results will update automatically when ready.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not trigger analysis: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _triggeringAnalysis = false);
      }
    }
  }

  Future<void> _analyzeThisPaper() async {
    if (_triggeringAnalysis) return;
    final areaName = _resolveAreaName();
    final paperTitle = widget.item.work?.title.trim();
    final options = await AnalysisOptionsDialog.show(
      context,
      areaName: areaName,
      singlePaperTitle: (paperTitle != null && paperTitle.isNotEmpty)
          ? paperTitle
          : 'Selected paper',
    );
    if (options == null || !mounted) return;
    await _launchSinglePaperAnalysis(modelOverride: options.modelOverride);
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

      final work = widget.item.work;
      FulltextMetadataMatch? precomputedMatch;
      if (work != null) {
        precomputedMatch = verifyFulltextMatchesWork(
          bytes: bytes,
          isPdf: true,
          work: work,
          fileName: file.name,
        );
        if (precomputedMatch.isMismatch && mounted) {
          final proceed = await _confirmMismatchUpload(
            work: work,
            match: precomputedMatch,
            fileName: file.name,
          );
          if (proceed != true || !mounted) return;
        }
      }

      final path = await ref.read(skimRepositoryProvider).uploadManualPdf(
            areaId: widget.item.areaId,
            workId: widget.item.workId,
            bytes: bytes,
            work: work,
            precomputedMatch: precomputedMatch,
          );
      ref.invalidate(includedPapersProvider(widget.item.areaId));

      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 6),
            content: Text(
              'Uploaded "${file.name}" to $path and queued re-analysis.',
            ),
            action: SnackBarAction(
              label: 'Undo',
              onPressed: () => _removeFulltext(skipConfirm: true),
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

  Future<bool?> _confirmMismatchUpload({
    required Work work,
    required FulltextMetadataMatch match,
    required String fileName,
  }) {
    final expectedDoi = work.doi?.trim() ?? '';
    final expectedArxiv = work.arxivId?.trim() ?? '';
    final detectedTitle = match.detectedTitle?.trim() ?? '';
    final detectedDoi = match.detectedDoi?.trim() ?? '';
    final detectedArxiv = match.detectedArxivId?.trim() ?? '';

    return showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        final theme = Theme.of(dialogContext);
        final skimColors = SkimColors.of(dialogContext);
        return AlertDialog(
          title: Row(
            children: <Widget>[
              Icon(Icons.warning_amber_rounded, color: skimColors.defer),
              const SizedBox(width: 8),
              const Expanded(
                child: Text('PDF may not match this paper'),
              ),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  match.reason.trim().isNotEmpty
                      ? match.reason.trim()
                      : 'Detected PDF metadata does not match the expected paper.',
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 12),
                Text(
                  'File: $fileName',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: skimColors.subtleText,
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: skimColors.elevatedBg,
                    borderRadius: const BorderRadius.all(Radius.circular(10)),
                    border: Border.all(color: skimColors.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'EXPECTED PAPER',
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontFamily: SkimTheme.monoFontFamily,
                          color: skimColors.subtleText,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(work.title, style: theme.textTheme.bodySmall),
                      if (expectedDoi.isNotEmpty)
                        Text(
                          'DOI: $expectedDoi',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontFamily: SkimTheme.monoFontFamily,
                            color: skimColors.subtleText,
                          ),
                        ),
                      if (expectedArxiv.isNotEmpty)
                        Text(
                          'arXiv: $expectedArxiv',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontFamily: SkimTheme.monoFontFamily,
                            color: skimColors.subtleText,
                          ),
                        ),
                      const SizedBox(height: 10),
                      Text(
                        'DETECTED IN PDF',
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontFamily: SkimTheme.monoFontFamily,
                          color: skimColors.defer,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        detectedTitle.isNotEmpty
                            ? detectedTitle
                            : 'No title detected',
                        style: theme.textTheme.bodySmall,
                      ),
                      if (detectedDoi.isNotEmpty)
                        Text(
                          'DOI: $detectedDoi',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontFamily: SkimTheme.monoFontFamily,
                            color: skimColors.subtleText,
                          ),
                        ),
                      if (detectedArxiv.isNotEmpty)
                        Text(
                          'arXiv: $detectedArxiv',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontFamily: SkimTheme.monoFontFamily,
                            color: skimColors.subtleText,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton.tonal(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Upload anyway'),
            ),
          ],
        );
      },
    );
  }

  String _safePdfDownloadName(Work work) {
    final slug = work.title
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final base = slug.isEmpty ? 'paper_${work.id.substring(0, 8)}' : slug;
    final clipped = base.length > 64 ? base.substring(0, 64) : base;
    return '$clipped.pdf';
  }

  Future<void> _viewFulltext() async {
    final work = widget.item.work;
    if (_viewingFulltext || work == null || !widget.item.hasStoredFulltext) {
      return;
    }
    final knownMd = (work.fulltextStoragePath
                ?.trim()
                .toLowerCase()
                .endsWith('.md') ??
            false) ||
        work.fulltextSource == FulltextSource.epmcXml;
    // Open the tab synchronously inside the click gesture on Web so popup
    // blockers never interfere with viewing stored PDFs.
    final tabHandle =
        knownMd ? null : preparePdfPreviewTab(title: work.title);

    setState(() => _viewingFulltext = true);
    try {
      final repo = ref.read(skimRepositoryProvider);
      final payload = await repo.downloadWorkFulltext(work);
      if (payload.isPdf) {
        final note = await openStoredPdfBytes(
          bytes: payload.bytes,
          fileName: _safePdfDownloadName(work),
          tabHandle: tabHandle,
          createSignedUrl: () =>
              repo.createWorkFulltextSignedUrl(payload.storagePath),
        );
        if (!mounted) return;
        if (note.isNotEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(note)),
          );
        }
      } else {
        closePdfPreviewTab(tabHandle);
        if (!mounted) return;
        final text = utf8.decode(payload.bytes, allowMalformed: true);
        await FulltextViewerDialog.show(
          context,
          title: work.title,
          source: payload.source,
          storagePath: payload.storagePath,
          markdownText: text,
          onRemove: () => _removeFulltext(skipConfirm: false),
        );
      }
    } on StorageException catch (e) {
      closePdfPreviewTab(tabHandle);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not load stored full text: ${e.message}')),
      );
    } catch (e) {
      closePdfPreviewTab(tabHandle);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open stored full text: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _viewingFulltext = false);
      }
    }
  }

  Future<void> _removeFulltext({bool skipConfirm = false}) async {
    if (_removingFulltext || _uploadingPdf) return;
    final work = widget.item.work;

    if (!skipConfirm) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (BuildContext dialogContext) {
          final skimColors = SkimColors.of(dialogContext);
          return AlertDialog(
            title: const Text('Remove stored full text?'),
            content: Text(
              'This deletes the stored '
              '${work?.fulltextSource.label ?? 'full text'} file from Storage '
              'and reverts this paper to Abstract only.\n\n'
              'If the current summary was generated from that full text, it '
              'will be queued for clean re-analysis.',
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: skimColors.exclude,
                  foregroundColor: Colors.white,
                ),
                onPressed: () => Navigator.of(dialogContext).pop(true),
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: const Text('Remove'),
              ),
            ],
          );
        },
      );
      if (confirmed != true || !mounted) return;
    }

    setState(() => _removingFulltext = true);
    try {
      await ref.read(skimRepositoryProvider).removeWorkFulltext(
            areaId: widget.item.areaId,
            workId: widget.item.workId,
            storagePath: work?.fulltextStoragePath,
          );
      ref.invalidate(includedPapersProvider(widget.item.areaId));
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          const SnackBar(
            duration: Duration(seconds: 3),
            content: Text(
              'Removed stored full text — paper reverted to abstract only.',
            ),
          ),
        );
    } on StorageException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not remove full text: ${e.message}')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not remove full text: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _removingFulltext = false);
      }
    }
  }

  Future<void> _fetchViaVpn() async {
    final work = widget.item.work;
    if (_fetchingVpn || work == null) return;
    setState(() => _fetchingVpn = true);
    try {
      final credentials = ref.read(localTdmCredentialsProvider);
      final institutional = ref.read(institutionalSettingsProvider);
      final outcome = await fetchWorkFulltextOverVpn(
        work: work,
        credentials: credentials,
        unpaywallEmail: institutional.unpaywallEmail,
      );
      if (!mounted) return;
      final bytes = outcome.bytes;
      if (outcome.fetched && bytes != null && bytes.isNotEmpty) {
        await ref.read(skimRepositoryProvider).uploadFulltextPayload(
              areaId: widget.item.areaId,
              workId: widget.item.workId,
              bytes: bytes,
              isPdf: outcome.isPdf,
              source: outcome.source,
            );
        if (!mounted) return;
        ref.invalidate(includedPapersProvider(widget.item.areaId));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Full text (${outcome.isPdf ? 'PDF' : 'XML'}) saved via '
              '${outcome.source} and queued — click "Analyze now" to update '
              'the summary.',
            ),
          ),
        );
      } else {
        final reason = outcome.skipReason?.trim();
        final detail = outcome.detail.trim();
        final message = (reason != null && reason.isNotEmpty)
            ? reason
            : (detail.isNotEmpty
                ? detail
                : 'Full text not available over current VPN / TDM keys.');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message)),
        );
      }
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
        SnackBar(content: Text('Could not fetch full text via VPN: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _fetchingVpn = false);
      }
    }
  }

  void _handleSelectRelatedWork(String targetId) {
    final includedItems =
        ref.read(includedPapersProvider(widget.item.areaId)).valueOrNull ??
            const <IncludedPaperItem>[];
    IncludedPaperItem? matched;
    for (final candidate in includedItems) {
      if (candidate.workId == targetId) {
        matched = candidate;
        break;
      }
    }

    if (matched == null) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          const SnackBar(
            duration: Duration(seconds: 2),
            content: Text('Related paper is not in your Included list yet.'),
          ),
        );
      return;
    }

    ref.read(selectedPaperWorkIdProvider.notifier).state = targetId;
    if (widget.isPushedRoute) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (BuildContext _) => PaperDetailScreen(item: matched!),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final item = widget.item;
    final work = item.work;
    final analysis = item.analysis;
    final structured =
        analysis?.findingsStructured ?? const FindingsStructured();
    final primaryUrl = work?.primaryUrl;
    final copyableId = _copyableDoiOrUrl(work);
    final publishedAt = work?.publishedAt;
    final published =
        publishedAt != null ? DateFormat.yMMMd().format(publishedAt) : null;
    final venue = work?.venue;
    final abstractText = work?.abstractText;
    final failedError = analysis?.status == AnalysisStatus.failed
        ? analysis?.errorMessage
        : null;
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
    final institutionalSettings = ref.watch(institutionalSettingsProvider);
    final proxyUri = institutionalSettings.proxyUriForWork(work);
    final extractionQuestionsAsync =
        ref.watch(extractionQuestionsProvider(item.areaId));
    final questionAnswersAsync =
        ref.watch(paperQuestionAnswersProvider(item.areaId));
    final areaJob = ref.watch(areaPipelineJobProvider(item.areaId));
    final isThisPaperJobRunning = areaJob != null &&
        areaJob.isRunning &&
        areaJob.isAnalyzeLike &&
        (areaJob.workId == null || areaJob.workId == item.workId);
    final isExactPaperJobRunning = areaJob != null &&
        areaJob.isRunning &&
        areaJob.isAnalyzeLike &&
        areaJob.workId == item.workId;
    final isUpgradeAvailable = item.hasStoredFulltext &&
        item.analysisDepth == AnalysisDepth.abstractOnly;
    final isSeed = _isPriority1;
    final workflowUri = areaJob?.workflowUrl != null
        ? Uri.tryParse(areaJob!.workflowUrl!)
        : null;
    final isAnalyzeBusy = _triggeringAnalysis || isExactPaperJobRunning;
    final analyzeButtonLabel = _triggeringAnalysis
        ? 'Triggering...'
        : isThisPaperJobRunning
            ? 'Analyzing...'
            : (analysis?.status == AnalysisStatus.completed
                ? 'Re-analyze'
                : 'Analyze now');

    final identifierTokens = <String>[
      if (work?.doi != null && work!.doi!.trim().isNotEmpty)
        'DOI: ${work.doi!.trim().replaceFirst(RegExp(r'^https?://doi\.org/'), '')}',
      if (work?.arxivId != null && work!.arxivId!.trim().isNotEmpty)
        'arXiv: ${work.arxivId!.trim()}',
      if (work?.pmid != null && work!.pmid!.trim().isNotEmpty)
        'PMID: ${work.pmid!.trim()}',
    ];

    return SelectionArea(
      child: SingleChildScrollView(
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
                    CorpusTierBadge(
                      tier: isSeed
                          ? CorpusTier.coreAnchor
                          : CorpusTier.peripheralBridging,
                      compact: false,
                    ),
                    AnalysisStatusBadge(
                      status: item.analysisStatus,
                      compact: false,
                    ),
                    AnalysisDepthBadge(
                      depth: item.analysisDepth,
                      hasStoredFulltext: item.hasStoredFulltext,
                      compact: false,
                    ),
                    if (item.hasFulltextMismatch)
                      FulltextMismatchBadge(
                        work: work,
                        compact: false,
                      ),
                    if (analysis?.noveltyScore != null)
                      ScoreBadge(
                        label: 'Novelty',
                        score: analysis!.noveltyScore!,
                      ),
                    if (work != null)
                      StatusPill(
                        label: work.fulltextSource.label,
                        color: work.fulltextSource == FulltextSource.none
                            ? skimColors.neutral
                            : skimColors.info,
                        compact: false,
                      ),
                    if (modelUsed != null && modelUsed.trim().isNotEmpty)
                      StatusPill(
                        label: modelUsed.trim(),
                        color: skimColors.frontier,
                        icon: Icons.auto_awesome_outlined,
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
                    style: theme.textTheme.bodySmall,
                  ),
                ],
                if (identifierTokens.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    identifierTokens.join('   ·   '),
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontFamily: SkimTheme.monoFontFamily,
                      color: skimColors.subtleText,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    // Tier 1: Primary actions
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        if (primaryUrl != null)
                          FilledButton.icon(
                            onPressed: () => _openUrl(primaryUrl),
                            icon: const Icon(
                              Icons.open_in_new_rounded,
                              size: 18,
                            ),
                            label: Text(
                              work?.doi != null
                                  ? 'Open DOI'
                                  : work?.arxivId != null
                                      ? 'Open arXiv'
                                      : 'Open OA URL',
                            ),
                          ),
                        FilledButton.tonalIcon(
                          onPressed: isAnalyzeBusy ? null : _analyzeThisPaper,
                          icon: (_triggeringAnalysis || isThisPaperJobRunning)
                              ? const SizedBox(
                                  width: 15,
                                  height: 15,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(
                                  Icons.auto_awesome_outlined,
                                  size: 18,
                                ),
                          label: Text(analyzeButtonLabel),
                        ),
                        Tooltip(
                          message: isSeed
                              ? CorpusTier.coreAnchor.tooltipMessage
                              : 'Promote to ${CorpusTier.coreAnchor.fullLabel}\n${CorpusTier.coreAnchor.epistemicRole}',
                          child: OutlinedButton.icon(
                            onPressed: _togglingPriority ? null : _togglePriority,
                            style: isSeed
                                ? OutlinedButton.styleFrom(
                                    foregroundColor: skimColors.defer,
                                    backgroundColor:
                                        skimColors.defer.withValues(alpha: 0.1),
                                    side: BorderSide(
                                      color: skimColors.defer.withValues(
                                        alpha: 0.55,
                                      ),
                                    ),
                                  )
                                : null,
                            icon: _togglingPriority
                                ? const SizedBox(
                                    width: 15,
                                    height: 15,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : Icon(
                                    isSeed
                                        ? Icons.star_rounded
                                        : Icons.star_border_rounded,
                                    size: 18,
                                  ),
                            label: Text(
                              isSeed
                                  ? 'Core Anchor (Tier 1)'
                                  : 'Promote to Core Anchor',
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    // Tier 2: Full-text acquisition & compact utilities
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        OutlinedButton.icon(
                          onPressed: _uploadingPdf ? null : _attachPdf,
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                          icon: _uploadingPdf
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(
                                  Icons.upload_file_outlined,
                                  size: 17,
                                ),
                          label: Text(
                            _uploadingPdf
                                ? 'Uploading...'
                                : (item.hasStoredFulltext
                                    ? 'Replace PDF'
                                    : 'Attach PDF'),
                          ),
                        ),
                        if (item.hasStoredFulltext && work != null) ...<Widget>[
                          OutlinedButton.icon(
                            onPressed: _viewingFulltext ? null : _viewFulltext,
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            icon: _viewingFulltext
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(
                                    Icons.visibility_outlined,
                                    size: 17,
                                  ),
                            label: Text(
                              _viewingFulltext
                                  ? 'Opening...'
                                  : 'View full text',
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed: (_removingFulltext || _uploadingPdf)
                                ? null
                                : () => _removeFulltext(),
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              foregroundColor: skimColors.exclude,
                              side: BorderSide(
                                color:
                                    skimColors.exclude.withValues(alpha: 0.45),
                              ),
                            ),
                            icon: _removingFulltext
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(
                                    Icons.delete_outline_rounded,
                                    size: 17,
                                  ),
                            label: Text(
                              _removingFulltext
                                  ? 'Removing...'
                                  : 'Remove full text',
                            ),
                          ),
                        ],
                        if (isNativeVpnFetchSupported && work != null)
                          OutlinedButton.icon(
                            onPressed: _fetchingVpn ? null : _fetchViaVpn,
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            icon: _fetchingVpn
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.vpn_lock_outlined, size: 17),
                            label: Text(
                              _fetchingVpn
                                  ? 'Fetching...'
                                  : (item.hasStoredFulltext
                                      ? 'Re-fetch (VPN)'
                                      : 'Fetch via VPN'),
                            ),
                          ),
                        if (proxyUri != null)
                          OutlinedButton.icon(
                            onPressed: () => _openUrl(proxyUri),
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            icon: const Icon(
                              Icons.account_balance_outlined,
                              size: 17,
                            ),
                            label: Text(institutionalSettings.openButtonLabel),
                          ),
                        IconButton(
                          tooltip: 'Copy citation',
                          visualDensity: VisualDensity.compact,
                          onPressed: () => _copyText(
                            _formatAcademicCitation(work),
                            'Citation copied to clipboard.',
                          ),
                          icon: Icon(
                            Icons.format_quote_rounded,
                            size: 19,
                            color: skimColors.subtleText,
                          ),
                        ),
                        if (copyableId != null)
                          IconButton(
                            tooltip: copyableId.buttonLabel,
                            visualDensity: VisualDensity.compact,
                            onPressed: () => _copyText(
                              copyableId.value,
                              'Copied ${copyableId.toastLabel}: ${copyableId.value}',
                            ),
                            icon: Icon(
                              Icons.link_rounded,
                              size: 19,
                              color: skimColors.subtleText,
                            ),
                          ),
                        PopupMenuButton<_PaperMoreAction>(
                          tooltip: 'More actions',
                          onSelected: (_PaperMoreAction action) {
                            switch (action) {
                              case _PaperMoreAction.viewFulltext:
                                _viewFulltext();
                              case _PaperMoreAction.removeFulltext:
                                _removeFulltext();
                              case _PaperMoreAction.copyCitation:
                                _copyText(
                                  _formatAcademicCitation(work),
                                  'Citation copied to clipboard.',
                                );
                              case _PaperMoreAction.copyIdentifier:
                                if (copyableId != null) {
                                  _copyText(
                                    copyableId.value,
                                    'Copied ${copyableId.toastLabel}: ${copyableId.value}',
                                  );
                                }
                              case _PaperMoreAction.returnToTriage:
                                _returnToTriage();
                            }
                          },
                          itemBuilder: (BuildContext context) =>
                              <PopupMenuEntry<_PaperMoreAction>>[
                            if (item.hasStoredFulltext &&
                                work != null) ...<PopupMenuEntry<
                                _PaperMoreAction>>[
                              PopupMenuItem<_PaperMoreAction>(
                                value: _PaperMoreAction.viewFulltext,
                                enabled: !_viewingFulltext,
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: const Icon(
                                    Icons.visibility_outlined,
                                    size: 18,
                                  ),
                                  title: Text(
                                    _viewingFulltext
                                        ? 'Opening...'
                                        : 'View full text',
                                  ),
                                ),
                              ),
                              PopupMenuItem<_PaperMoreAction>(
                                value: _PaperMoreAction.removeFulltext,
                                enabled: !_removingFulltext && !_uploadingPdf,
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(
                                    Icons.delete_outline_rounded,
                                    size: 18,
                                    color: skimColors.exclude,
                                  ),
                                  title: Text(
                                    _removingFulltext
                                        ? 'Removing...'
                                        : 'Remove full text',
                                    style: TextStyle(color: skimColors.exclude),
                                  ),
                                ),
                              ),
                              const PopupMenuDivider(),
                            ],
                            const PopupMenuItem<_PaperMoreAction>(
                              value: _PaperMoreAction.copyCitation,
                              child: ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: Icon(
                                  Icons.format_quote_rounded,
                                  size: 18,
                                ),
                                title: Text('Copy citation'),
                              ),
                            ),
                            if (copyableId != null)
                              PopupMenuItem<_PaperMoreAction>(
                                value: _PaperMoreAction.copyIdentifier,
                                child: ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: const Icon(
                                    Icons.link_rounded,
                                    size: 18,
                                  ),
                                  title: Text(copyableId.buttonLabel),
                                ),
                              ),
                            const PopupMenuDivider(),
                            PopupMenuItem<_PaperMoreAction>(
                              value: _PaperMoreAction.returnToTriage,
                              enabled: !_returningToTriage,
                              child: ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: Icon(
                                  Icons.replay_rounded,
                                  size: 18,
                                  color: skimColors.subtleText,
                                ),
                                title: Text(
                                  _returningToTriage
                                      ? 'Returning...'
                                      : 'Return to triage',
                                ),
                              ),
                            ),
                          ],
                          icon: Icon(
                            Icons.more_horiz_rounded,
                            size: 20,
                            color: skimColors.subtleText,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                if (item.hasFulltextMismatch) ...<Widget>[
                  const SizedBox(height: 16),
                  _buildFulltextMismatchBanner(
                    theme: theme,
                    skimColors: skimColors,
                    item: item,
                    work: work,
                  ),
                ],
                if (isUpgradeAvailable) ...<Widget>[
                  const SizedBox(height: 16),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: skimColors.info.withValues(alpha: 0.1),
                      borderRadius: const BorderRadius.all(Radius.circular(14)),
                      border: Border.all(
                        color: skimColors.info.withValues(alpha: 0.36),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: <Widget>[
                        Icon(
                          Icons.upgrade_rounded,
                          color: skimColors.info,
                          size: 22,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                'Full text is stored, while this summary was generated from the abstract only',
                                style: theme.textTheme.titleSmall?.copyWith(
                                  color: theme.colorScheme.onSurface,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Source: ${work?.fulltextSource.label ?? 'Attached full text'}. Upgrade to extract full-text findings, grounding quotes, and table answers.',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: skimColors.subtleText,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        FilledButton.icon(
                          onPressed: isAnalyzeBusy
                              ? null
                              : () => _launchSinglePaperAnalysis(
                                    isUpgrade: true,
                                  ),
                          icon: (_triggeringAnalysis || isThisPaperJobRunning)
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(
                                  Icons.auto_awesome_rounded,
                                  size: 16,
                                ),
                          label: Text(
                            (_triggeringAnalysis || isThisPaperJobRunning)
                                ? 'Upgrading...'
                                : 'Upgrade analysis',
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (failedError != null) ...<Widget>[
                  const SizedBox(height: 16),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.errorContainer,
                      borderRadius: const BorderRadius.all(
                        Radius.circular(12),
                      ),
                      border: Border.all(
                        color: skimColors.exclude.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Icon(
                          Icons.error_outline,
                          size: 18,
                          color: theme.colorScheme.onErrorContainer,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Analysis failed: $failedError',
                            style: TextStyle(
                              color: theme.colorScheme.onErrorContainer,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (isThisPaperJobRunning ||
                    ((analysis?.status == AnalysisStatus.queued ||
                            analysis?.status == AnalysisStatus.processing ||
                            analysis == null) &&
                        !isUpgradeAvailable)) ...<Widget>[
                  const SizedBox(height: 16),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: isThisPaperJobRunning
                          ? skimColors.info.withValues(alpha: 0.08)
                          : skimColors.elevatedBg,
                      borderRadius: const BorderRadius.all(
                        Radius.circular(14),
                      ),
                      border: Border.all(
                        color: isThisPaperJobRunning
                            ? skimColors.info.withValues(alpha: 0.35)
                            : skimColors.border,
                      ),
                    ),
                    child: Row(
                      children: <Widget>[
                        if (isThisPaperJobRunning)
                          SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: skimColors.info,
                            ),
                          )
                        else
                          Icon(
                            analysis?.status == AnalysisStatus.processing
                                ? Icons.autorenew_rounded
                                : Icons.schedule_rounded,
                            color: skimColors.info,
                          ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            isThisPaperJobRunning
                                ? (isExactPaperJobRunning
                                    ? 'Live pipeline running for this paper — new findings will appear automatically when finished.'
                                    : 'Area analysis pipeline is currently running — this view will update automatically as papers complete.')
                                : (analysis?.status == AnalysisStatus.processing
                                    ? 'Deep analysis is currently running for this paper.'
                                    : 'Queued for deep analysis. Run the analysis pipeline or wait for the daily job.'),
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                        if (workflowUri != null) ...<Widget>[
                          const SizedBox(width: 8),
                          TextButton(
                            onPressed: () => _openUrl(workflowUri),
                            child: const Text('Run log'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
                if (findingsSummary != null &&
                    findingsSummary.trim().isNotEmpty) ...<Widget>[
                  const SizedBox(height: 22),
                  _SectionCard(
                    title: 'Main findings',
                    icon: Icons.summarize_outlined,
                    trailing: IconButton(
                      tooltip: 'Copy main findings',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _copyText(
                        findingsSummary,
                        'Main findings copied to clipboard.',
                      ),
                      icon: Icon(
                        Icons.content_copy_rounded,
                        size: 16,
                        color: skimColors.subtleText,
                      ),
                    ),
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
                                color: _evidenceColor(
                                  structured.evidenceStrength!,
                                  skimColors,
                                ),
                                compact: true,
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                        ],
                        if (structured.coreClaim != null) ...<Widget>[
                          _LabeledParagraph(
                            label: 'CORE CLAIM',
                            text: structured.coreClaim!,
                            highlighted: true,
                          ),
                          const SizedBox(height: 14),
                        ],
                        if (structured.methodology != null) ...<Widget>[
                          _LabeledParagraph(
                            label: 'METHODOLOGY',
                            text: structured.methodology!,
                          ),
                          const SizedBox(height: 14),
                        ],
                        if (structured.keyResults.isNotEmpty) ...<Widget>[
                          _BulletList(
                            label: 'KEY RESULTS',
                            items: structured.keyResults,
                            bulletColor: theme.colorScheme.primary,
                          ),
                          const SizedBox(height: 14),
                        ],
                        if (structured.limitations.isNotEmpty) ...<Widget>[
                          _BulletList(
                            label: 'LIMITATIONS',
                            items: structured.limitations,
                            bulletColor: skimColors.defer,
                          ),
                          const SizedBox(height: 14),
                        ],
                        if (structured.groundingQuotes.isNotEmpty) ...<Widget>[
                          Text(
                            'GROUNDING QUOTES',
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontFamily: SkimTheme.monoFontFamily,
                              color: skimColors.subtleText,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.8,
                            ),
                          ),
                          const SizedBox(height: 8),
                          for (final quote in structured.groundingQuotes)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: _QuoteCallout(
                                quote: quote,
                                accentColor: theme.colorScheme.primary,
                                onCopy: () => _copyText(
                                  '"$quote"',
                                  'Quote copied to clipboard.',
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ],
                if (methodsTags.isNotEmpty ||
                    datasetsTags.isNotEmpty) ...<Widget>[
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
                            backgroundColor: skimColors.elevatedBg,
                            side: BorderSide(color: skimColors.border),
                            avatar: Icon(
                              Icons.build_outlined,
                              size: 14,
                              color: theme.colorScheme.primary,
                            ),
                            label: Text(tag),
                          ),
                        for (final ds in datasetsTags)
                          Chip(
                            backgroundColor: skimColors.elevatedBg,
                            side: BorderSide(color: skimColors.border),
                            avatar: Icon(
                              Icons.dataset_outlined,
                              size: 14,
                              color: skimColors.frontier,
                            ),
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
                    accentColor: skimColors.frontier,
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
                    skimColors: skimColors,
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
                              onSelectWork: _handleSelectRelatedWork,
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
                        color: skimColors.subtleText,
                      ),
                    ),
                  ),
                ],
                if (modelUsed != null) ...<Widget>[
                  const SizedBox(height: 14),
                  Row(
                    children: <Widget>[
                      Icon(
                        Icons.memory_rounded,
                        size: 14,
                        color: skimColors.subtleText,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Analyzed with $modelUsed',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFamily: SkimTheme.monoFontFamily,
                          color: skimColors.subtleText,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFulltextMismatchBanner({
    required ThemeData theme,
    required SkimColors skimColors,
    required IncludedPaperItem item,
    required Work? work,
  }) {
    final match = work?.fulltextMatch;
    final reason = item.fulltextMismatchReason ??
        'Please inspect the attached file or replace it with the correct PDF.';
    final detectedTitle = match?.detectedTitle?.trim() ?? '';
    final detectedDoi = match?.detectedDoi?.trim() ?? '';
    final detectedArxiv = match?.detectedArxivId?.trim() ?? '';
    final detectedParts = <String>[
      if (detectedTitle.isNotEmpty) detectedTitle,
      if (detectedDoi.isNotEmpty) 'DOI: $detectedDoi',
      if (detectedArxiv.isNotEmpty) 'arXiv: $detectedArxiv',
    ];

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: skimColors.defer.withValues(alpha: 0.12),
        borderRadius: const BorderRadius.all(Radius.circular(14)),
        border: Border.all(
          color: skimColors.defer.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                Icons.warning_amber_rounded,
                color: skimColors.defer,
                size: 22,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      'Possible wrong full-text file attached',
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: theme.colorScheme.onSurface,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      reason,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: skimColors.subtleText,
                      ),
                    ),
                    if (detectedParts.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 4),
                      Text(
                        'Detected: ${detectedParts.join(' · ')}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontFamily: SkimTheme.monoFontFamily,
                          color: skimColors.subtleText,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: <Widget>[
              if (item.hasStoredFulltext && work != null)
                OutlinedButton.icon(
                  onPressed: _viewingFulltext ? null : _viewFulltext,
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.visibility_outlined, size: 16),
                  label: Text(
                    _viewingFulltext ? 'Opening...' : 'View full text',
                  ),
                ),
              FilledButton.tonalIcon(
                onPressed: _uploadingPdf ? null : _attachPdf,
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.upload_file_outlined, size: 16),
                label: Text(_uploadingPdf ? 'Uploading...' : 'Replace PDF'),
              ),
              OutlinedButton.icon(
                onPressed: (_removingFulltext || _uploadingPdf)
                    ? null
                    : () => _removeFulltext(),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: skimColors.exclude,
                  side: BorderSide(
                    color: skimColors.exclude.withValues(alpha: 0.45),
                  ),
                ),
                icon: const Icon(Icons.delete_outline_rounded, size: 16),
                label: Text(
                  _removingFulltext ? 'Removing...' : 'Remove full text',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildExtractedAnswersSection({
    required ThemeData theme,
    required SkimColors skimColors,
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
        'high' => skimColors.include,
        'low' => skimColors.defer,
        'not_stated' => skimColors.neutral,
        _ => skimColors.info,
      };
      final confidenceLabel = switch (ans.confidence.toLowerCase()) {
        'high' => 'High',
        'low' => 'Low',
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
                _QuoteCallout(
                  quote: evidenceQuote,
                  accentColor: skimColors.info,
                  dense: true,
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

  Color _evidenceColor(String strength, SkimColors skimColors) {
    return switch (strength.toLowerCase()) {
      'strong' => skimColors.include,
      'moderate' => skimColors.info,
      _ => skimColors.defer,
    };
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.icon,
    required this.child,
    this.accentColor,
    this.trailing,
  });

  final String title;
  final IconData icon;
  final Widget child;
  final Color? accentColor;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    final effectiveAccent = accentColor ?? theme.colorScheme.primary;

    return Card(
      color: skimColors.cardBg,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(14)),
        side: BorderSide(color: skimColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: effectiveAccent.withValues(alpha: 0.12),
                    borderRadius: const BorderRadius.all(Radius.circular(8)),
                    border: Border.all(
                      color: effectiveAccent.withValues(alpha: 0.25),
                    ),
                  ),
                  child: Icon(icon, size: 16, color: effectiveAccent),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(title, style: theme.textTheme.titleMedium),
                ),
                if (trailing != null) trailing!,
              ],
            ),
            const SizedBox(height: 14),
            child,
          ],
        ),
      ),
    );
  }
}

class _LabeledParagraph extends StatelessWidget {
  const _LabeledParagraph({
    required this.label,
    required this.text,
    this.highlighted = false,
  });

  final String label;
  final String text;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final skimColors = SkimColors.of(context);

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            fontFamily: SkimTheme.monoFontFamily,
            color: highlighted
                ? theme.colorScheme.primary
                : skimColors.subtleText,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.8,
          ),
        ),
        const SizedBox(height: 5),
        Text(text, style: theme.textTheme.bodyMedium),
      ],
    );

    if (!highlighted) return content;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          theme.colorScheme.primary.withValues(alpha: isDark ? 0.10 : 0.06),
          skimColors.elevatedBg,
        ),
        borderRadius: const BorderRadius.all(Radius.circular(10)),
        border: Border.all(
          color: theme.colorScheme.primary.withValues(
            alpha: isDark ? 0.28 : 0.18,
          ),
        ),
      ),
      child: content,
    );
  }
}

class _BulletList extends StatelessWidget {
  const _BulletList({
    required this.label,
    required this.items,
    required this.bulletColor,
  });

  final String label;
  final List<String> items;
  final Color bulletColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            fontFamily: SkimTheme.monoFontFamily,
            color: skimColors.subtleText,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.8,
          ),
        ),
        const SizedBox(height: 6),
        for (final entry in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 5),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(top: 7, right: 9),
                  child: Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: bulletColor,
                      shape: BoxShape.circle,
                    ),
                  ),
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

class _QuoteCallout extends StatelessWidget {
  const _QuoteCallout({
    required this.quote,
    required this.accentColor,
    this.dense = false,
    this.onCopy,
  });

  final String quote;
  final Color accentColor;
  final bool dense;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final skimColors = SkimColors.of(context);

    return ClipRRect(
      borderRadius: const BorderRadius.all(Radius.circular(10)),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: skimColors.elevatedBg,
          border: Border(
            left: BorderSide(color: accentColor, width: 3),
          ),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: dense ? 10 : 12,
            vertical: dense ? 8 : 10,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Text(
                  '"$quote"',
                  style: (dense
                          ? theme.textTheme.bodySmall
                          : theme.textTheme.bodyMedium)
                      ?.copyWith(
                    color: theme.colorScheme.onSurface,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ),
              if (onCopy != null) ...<Widget>[
                const SizedBox(width: 6),
                IconButton(
                  tooltip: 'Copy quote',
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints(
                    minWidth: 26,
                    minHeight: 26,
                  ),
                  padding: EdgeInsets.zero,
                  onPressed: onCopy,
                  icon: Icon(
                    Icons.content_copy_rounded,
                    size: 14,
                    color: skimColors.subtleText,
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
    final skimColors = SkimColors.of(context);
    final isOutgoing = relation.sourceWorkId == currentWorkId;
    final linkedWork = isOutgoing ? relation.targetWork : relation.sourceWork;
    final linkedId =
        isOutgoing ? relation.targetWorkId : relation.sourceWorkId;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: skimColors.elevatedBg,
        borderRadius: const BorderRadius.all(Radius.circular(12)),
        border: Border.all(color: skimColors.border),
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
                style: theme.textTheme.bodySmall?.copyWith(
                  color: skimColors.subtleText,
                ),
              ),
              if (relation.similarityScore != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: skimColors.cardBg,
                    borderRadius: const BorderRadius.all(Radius.circular(999)),
                    border: Border.all(color: skimColors.border),
                  ),
                  child: Text(
                    '${(relation.similarityScore!.clamp(0.0, 1.0) * 100).round()}% sim',
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontFamily: SkimTheme.monoFontFamily,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                      color: skimColors.subtleText,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          InkWell(
            borderRadius: const BorderRadius.all(Radius.circular(6)),
            onTap: () => onSelectWork(linkedId),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      linkedWork?.title ?? 'Paper $linkedId',
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.arrow_forward_rounded,
                    size: 16,
                    color: theme.colorScheme.primary,
                  ),
                ],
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

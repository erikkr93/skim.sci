import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../screens/llm_settings_screen.dart';
import '../theme/skim_theme.dart';
import '../utils/vpn_fulltext_fetcher.dart';
import 'batch_pdf_upload_dialog.dart';
import 'status_badges.dart';

enum _WebAccessAction { batchUpload, configureSettings }

enum _VpnRowState { pending, fetching, uploaded, skipped, failed }

class _VpnTargetRow {
  _VpnTargetRow({
    required this.item,
  });

  final IncludedPaperItem item;
  _VpnRowState state = _VpnRowState.pending;
  String? message;
}

class VpnFulltextSyncDialog extends ConsumerStatefulWidget {
  const VpnFulltextSyncDialog({
    super.key,
    required this.area,
    required this.papers,
  });

  final ScientificArea area;
  final List<IncludedPaperItem> papers;

  static Future<void> show(
    BuildContext context, {
    required ScientificArea area,
    required List<IncludedPaperItem> papers,
  }) async {
    if (!isNativeVpnFetchSupported) {
      final action = await showDialog<_WebAccessAction>(
        context: context,
        builder: (BuildContext ctx) => _WebInstitutionalAccessDialog(
          area: area,
          papers: papers,
        ),
      );
      if (!context.mounted || action == null) return;
      switch (action) {
        case _WebAccessAction.batchUpload:
          await BatchPdfUploadDialog.show(
            context,
            area: area,
            papers: papers,
          );
        case _WebAccessAction.configureSettings:
          await LlmSettingsScreen.open(
            context,
            initialSection: 'fulltext',
          );
      }
      return;
    }

    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (BuildContext ctx) => VpnFulltextSyncDialog(
        area: area,
        papers: papers,
      ),
    );
  }

  @override
  ConsumerState<VpnFulltextSyncDialog> createState() =>
      _VpnFulltextSyncDialogState();
}

class _WebInstitutionalAccessDialog extends ConsumerWidget {
  const _WebInstitutionalAccessDialog({
    required this.area,
    required this.papers,
  });

  final ScientificArea area;
  final List<IncludedPaperItem> papers;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final institutional = ref.watch(institutionalSettingsProvider);
    final missingCount = papers
        .where(
          (IncludedPaperItem item) =>
              (item.work?.fulltextSource ?? FulltextSource.none) ==
              FulltextSource.none,
        )
        .length;

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(22, 20, 14, 8),
      contentPadding: const EdgeInsets.fromLTRB(22, 8, 22, 8),
      actionsPadding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
      title: Row(
        children: <Widget>[
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.12),
              borderRadius: const BorderRadius.all(Radius.circular(10)),
              border: Border.all(
                color: scheme.primary.withValues(alpha: 0.28),
              ),
            ),
            child: Icon(
              Icons.account_balance_outlined,
              size: 18,
              color: scheme.primary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Institutional Full-Text Access',
              style: theme.textTheme.titleLarge,
            ),
          ),
          IconButton(
            tooltip: 'Close',
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 500),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'Web browsers cannot background-fetch publisher PDFs due to CORS '
              'restrictions. Use one of these options to attach full text for '
              '$missingCount abstract-only paper${missingCount == 1 ? '' : 's'} '
              'in "${area.name}":',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 14),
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
                        Icons.upload_file_outlined,
                        size: 16,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '1. Open via ${institutional.institutionLabel} & batch attach PDFs',
                          style: theme.textTheme.titleSmall,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Click "${institutional.openButtonLabel}" on any paper to '
                    'download its PDF in your browser, then drop all PDFs into '
                    'Batch attach PDFs for automatic DOI matching.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: skimColors.subtleText,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: <Widget>[
                      Icon(
                        Icons.vpn_lock_outlined,
                        size: 16,
                        color: skimColors.info,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '2. Windows desktop app over Chalmers VPN',
                          style: theme.textTheme.titleSmall,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Run the skim.sci Windows app while connected to Chalmers VPN '
                    '(optionally with Elsevier, Wiley, or Springer TDM keys) to '
                    'fetch and upload licensed full text automatically.',
                    style: theme.textTheme.bodySmall?.copyWith(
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
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
        OutlinedButton.icon(
          onPressed: () =>
              Navigator.of(context).pop(_WebAccessAction.configureSettings),
          icon: const Icon(Icons.tune_outlined, size: 18),
          label: const Text('Configure Chalmers proxy & TDM keys'),
        ),
        FilledButton.icon(
          onPressed: () =>
              Navigator.of(context).pop(_WebAccessAction.batchUpload),
          icon: const Icon(Icons.upload_file_outlined, size: 18),
          label: const Text('Batch attach PDFs'),
        ),
      ],
    );
  }
}

class _VpnFulltextSyncDialogState extends ConsumerState<VpnFulltextSyncDialog> {
  late final List<_VpnTargetRow> _rows;
  bool _running = false;
  bool _cancelRequested = false;
  bool _triggeringAnalysis = false;
  int _processed = 0;
  int _fetchedCount = 0;
  int _skippedCount = 0;
  int _failedCount = 0;
  String? _statusNote;

  @override
  void initState() {
    super.initState();
    final targets = widget.papers
        .where(
          (IncludedPaperItem item) =>
              (item.work?.fulltextSource ?? FulltextSource.none) ==
              FulltextSource.none,
        )
        .toList()
      ..sort((IncludedPaperItem a, IncludedPaperItem b) {
        if (a.isPriority1 != b.isPriority1) {
          return a.isPriority1 ? -1 : 1;
        }
        final aDate = a.work?.publishedAt;
        final bDate = b.work?.publishedAt;
        if (aDate != null && bDate != null) {
          final cmp = bDate.compareTo(aDate);
          if (cmp != 0) return cmp;
        }
        return (a.work?.title ?? '').compareTo(b.work?.title ?? '');
      });
    _rows = targets
        .map((IncludedPaperItem item) => _VpnTargetRow(item: item))
        .toList();
  }

  Future<void> _openExternalUri(Uri uri) async {
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open $uri')),
      );
    }
  }

  Future<void> _startSync() async {
    if (_running || _rows.isEmpty) return;

    final credentials = ref.read(localTdmCredentialsProvider);
    final institutional = ref.read(institutionalSettingsProvider);
    final repo = ref.read(skimRepositoryProvider);

    setState(() {
      _running = true;
      _cancelRequested = false;
      _processed = 0;
      _fetchedCount = 0;
      _skippedCount = 0;
      _failedCount = 0;
      _statusNote = null;
      for (final row in _rows) {
        row.state = _VpnRowState.pending;
        row.message = null;
      }
    });

    for (final row in _rows) {
      if (_cancelRequested || !mounted) break;
      final work = row.item.work;
      if (work == null) {
        setState(() {
          row.state = _VpnRowState.skipped;
          row.message = 'Missing paper metadata.';
          _processed++;
          _skippedCount++;
        });
        continue;
      }

      setState(() {
        row.state = _VpnRowState.fetching;
        row.message = 'Checking publisher TDM / campus VPN endpoints...';
      });

      try {
        final outcome = await fetchWorkFulltextOverVpn(
          work: work,
          credentials: credentials,
          unpaywallEmail: institutional.unpaywallEmail,
        );
        if (!mounted) break;
        final bytes = outcome.bytes;
        if (outcome.fetched && bytes != null && bytes.isNotEmpty) {
          await repo.uploadFulltextPayload(
            areaId: widget.area.id,
            workId: row.item.workId,
            bytes: bytes,
            isPdf: outcome.isPdf,
            source: outcome.source,
          );
          if (!mounted) break;
          setState(() {
            row.state = _VpnRowState.uploaded;
            row.message = outcome.detail.trim().isNotEmpty
                ? 'Uploaded (${outcome.isPdf ? 'PDF' : 'XML'}) · ${outcome.detail.trim()}'
                : 'Uploaded ${outcome.isPdf ? 'PDF' : 'XML'} (${outcome.source})';
            _processed++;
            _fetchedCount++;
          });
        } else {
          final reason = outcome.skipReason?.trim();
          final detail = outcome.detail.trim();
          setState(() {
            row.state = _VpnRowState.skipped;
            row.message = (reason != null && reason.isNotEmpty)
                ? reason
                : (detail.isNotEmpty
                    ? detail
                    : 'Not available over current VPN / TDM keys.');
            _processed++;
            _skippedCount++;
          });
        }
      } on StorageException catch (e) {
        if (!mounted) break;
        setState(() {
          row.state = _VpnRowState.failed;
          row.message = 'Upload failed: ${e.message}';
          _processed++;
          _failedCount++;
        });
      } on FormatException catch (e) {
        if (!mounted) break;
        setState(() {
          row.state = _VpnRowState.failed;
          row.message = e.message;
          _processed++;
          _failedCount++;
        });
      } catch (e) {
        if (!mounted) break;
        setState(() {
          row.state = _VpnRowState.failed;
          row.message = e.toString();
          _processed++;
          _failedCount++;
        });
      }
    }

    if (!mounted) return;
    if (_fetchedCount > 0) {
      ref.invalidate(includedPapersProvider(widget.area.id));
    }
    setState(() {
      _running = false;
      if (_cancelRequested) {
        _statusNote = 'Stopped after $_processed of ${_rows.length} papers.';
      }
    });
  }

  Future<void> _analyzeFetchedNow() async {
    if (_triggeringAnalysis || _running || _fetchedCount == 0) return;

    final fetchedWorkIds = _rows
        .where((_VpnTargetRow r) => r.state == _VpnRowState.uploaded)
        .map((_VpnTargetRow r) => r.item.workId)
        .toSet()
        .toList();

    setState(() => _triggeringAnalysis = true);
    try {
      final repo = ref.read(skimRepositoryProvider);
      if (fetchedWorkIds.isNotEmpty) {
        await repo.queuePapersForReanalysis(
          areaId: widget.area.id,
          workIds: fetchedWorkIds,
        );
      }
      final dispatch = await repo.triggerPipeline(
        mode: 'analyze',
        areaId: widget.area.id,
      );
      ref.read(pipelineActivityProvider.notifier).recordLaunch(
            areaId: widget.area.id,
            areaName: widget.area.name,
            mode: 'analyze',
            label:
                '$_fetchedCount fetched full text${_fetchedCount == 1 ? '' : 's'}',
            dispatchResponse: dispatch,
          );
      if (!mounted) return;
      ref.invalidate(includedPapersProvider(widget.area.id));
      final messenger = ScaffoldMessenger.of(context);
      Navigator.of(context).pop();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Full-text analysis triggered for $_fetchedCount upgraded '
            'paper${_fetchedCount == 1 ? '' : 's'} in "${widget.area.name}" — '
            'results will update automatically.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusNote = 'Could not trigger analysis: $e');
    } finally {
      if (mounted) {
        setState(() => _triggeringAnalysis = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final credentials = ref.watch(localTdmCredentialsProvider);
    final institutional = ref.watch(institutionalSettingsProvider);

    final hasElsevier = credentials.elsevierApiKey.trim().isNotEmpty;
    final hasWiley = credentials.wileyTdmToken.trim().isNotEmpty;
    final hasSpringer = credentials.springerApiKey.trim().isNotEmpty;
    final alreadyStoredCount = widget.papers
        .where((IncludedPaperItem i) => i.hasStoredFulltext)
        .length;
    final awaitingReanalysisCount = widget.papers
        .where(
          (IncludedPaperItem i) =>
              i.hasStoredFulltext &&
              i.analysisDepth == AnalysisDepth.abstractOnly,
        )
        .length;

    return PopScope(
      canPop: !_running,
      child: AlertDialog(
        titlePadding: const EdgeInsets.fromLTRB(22, 20, 14, 8),
        contentPadding: const EdgeInsets.fromLTRB(22, 8, 22, 8),
        actionsPadding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
        title: Row(
          children: <Widget>[
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.12),
                borderRadius: const BorderRadius.all(Radius.circular(10)),
                border: Border.all(
                  color: scheme.primary.withValues(alpha: 0.28),
                ),
              ),
              child: Icon(
                Icons.vpn_lock_outlined,
                size: 18,
                color: scheme.primary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    'Fetch full text over VPN',
                    style: theme.textTheme.titleLarge,
                  ),
                  Text(
                    widget.area.name,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: skimColors.subtleText,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Close',
              onPressed: _running ? null : () => Navigator.of(context).pop(),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        content: SizedBox(
          width: 720,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 540),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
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
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          Text(
                            'TDM keys:',
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          StatusPill(
                            label: hasElsevier ? 'Elsevier ✓' : 'Elsevier —',
                            color: hasElsevier
                                ? skimColors.include
                                : skimColors.neutral,
                            compact: true,
                          ),
                          StatusPill(
                            label: hasWiley ? 'Wiley ✓' : 'Wiley —',
                            color: hasWiley
                                ? skimColors.include
                                : skimColors.neutral,
                            compact: true,
                          ),
                          StatusPill(
                            label: hasSpringer ? 'Springer ✓' : 'Springer —',
                            color: hasSpringer
                                ? skimColors.include
                                : skimColors.neutral,
                            compact: true,
                          ),
                          TextButton.icon(
                            onPressed: _running
                                ? null
                                : () => LlmSettingsScreen.open(
                                      context,
                                      initialSection: 'fulltext',
                                    ),
                            icon: const Icon(Icons.tune_outlined, size: 15),
                            label: const Text('Configure keys'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Connect to Chalmers VPN before starting. Uses legitimate '
                        'publisher TDM APIs, campus-IP PDF endpoints, CrossRef TDM, '
                        'arXiv, and Unpaywall — never bypasses paywalls.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: skimColors.subtleText,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: <Widget>[
                    StatusPill(
                      label:
                          'Stored: $alreadyStoredCount / ${widget.papers.length}',
                      color: alreadyStoredCount > 0
                          ? skimColors.include
                          : skimColors.neutral,
                      compact: true,
                      tabularFigures: true,
                    ),
                    StatusPill(
                      label: 'Missing: ${_rows.length}',
                      color: skimColors.info,
                      compact: true,
                      tabularFigures: true,
                    ),
                    StatusPill(
                      label: 'Fetched: $_fetchedCount',
                      color: _fetchedCount > 0
                          ? skimColors.include
                          : skimColors.neutral,
                      compact: true,
                      tabularFigures: true,
                    ),
                    StatusPill(
                      label: 'Skipped: $_skippedCount',
                      color: _skippedCount > 0
                          ? skimColors.defer
                          : skimColors.neutral,
                      compact: true,
                      tabularFigures: true,
                    ),
                    if (_failedCount > 0)
                      StatusPill(
                        label: 'Failed: $_failedCount',
                        color: skimColors.exclude,
                        compact: true,
                        tabularFigures: true,
                      ),
                  ],
                ),
                if (_fetchedCount > 0 && !_running) ...<Widget>[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: skimColors.include.withValues(alpha: 0.1),
                      borderRadius: const BorderRadius.all(Radius.circular(10)),
                      border: Border.all(
                        color: skimColors.include.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      children: <Widget>[
                        Icon(
                          Icons.task_alt_rounded,
                          size: 18,
                          color: skimColors.include,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '$_fetchedCount full text${_fetchedCount == 1 ? '' : 's'} saved — ready to upgrade summaries from abstract-only to full text.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurface,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (awaitingReanalysisCount > 0) ...<Widget>[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: skimColors.info.withValues(alpha: 0.1),
                      borderRadius: const BorderRadius.all(Radius.circular(10)),
                      border: Border.all(
                        color: skimColors.info.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Row(
                      children: <Widget>[
                        Icon(
                          Icons.info_outline_rounded,
                          size: 16,
                          color: skimColors.info,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '$awaitingReanalysisCount paper'
                            '${awaitingReanalysisCount == 1 ? '' : 's'} already '
                            'have full text stored and are waiting for '
                            '"Analyze now" to upgrade their summaries from '
                            'abstract-only to full text.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (_running) ...<Widget>[
                  const SizedBox(height: 10),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: LinearProgressIndicator(
                          value:
                              _rows.isNotEmpty ? _processed / _rows.length : null,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        '$_processed / ${_rows.length}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontFamily: SkimTheme.monoFontFamily,
                          fontFeatures: const <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
                if (_statusNote != null) ...<Widget>[
                  const SizedBox(height: 8),
                  Text(
                    _statusNote!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: skimColors.subtleText,
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Flexible(
                  child: _rows.isEmpty
                      ? Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(24),
                          decoration: BoxDecoration(
                            color: skimColors.elevatedBg,
                            borderRadius:
                                const BorderRadius.all(Radius.circular(12)),
                            border: Border.all(color: skimColors.border),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.task_alt_rounded,
                                size: 38,
                                color: skimColors.include,
                              ),
                              const SizedBox(height: 10),
                              Text(
                                'All included papers already have full text.',
                                style: theme.textTheme.titleSmall,
                              ),
                            ],
                          ),
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          itemCount: _rows.length,
                          separatorBuilder: (BuildContext context, int index) =>
                              const SizedBox(height: 6),
                          itemBuilder: (BuildContext ctx, int index) {
                            final row = _rows[index];
                            final work = row.item.work;
                            final proxyUri =
                                institutional.proxyUriForWork(work);
                            final (stateColor, stateIcon, stateLabel) =
                                switch (row.state) {
                              _VpnRowState.pending => (
                                  skimColors.neutral,
                                  Icons.schedule_rounded,
                                  'Pending',
                                ),
                              _VpnRowState.fetching => (
                                  skimColors.info,
                                  Icons.autorenew_rounded,
                                  'Fetching',
                                ),
                              _VpnRowState.uploaded => (
                                  skimColors.include,
                                  Icons.check_circle_outline,
                                  'Fetched',
                                ),
                              _VpnRowState.skipped => (
                                  skimColors.defer,
                                  Icons.lock_outline_rounded,
                                  'Skipped',
                                ),
                              _VpnRowState.failed => (
                                  skimColors.exclude,
                                  Icons.error_outline,
                                  'Failed',
                                ),
                            };

                            return Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 9,
                              ),
                              decoration: BoxDecoration(
                                color: row.state == _VpnRowState.uploaded
                                    ? skimColors.include.withValues(alpha: 0.06)
                                    : skimColors.elevatedBg,
                                borderRadius:
                                    const BorderRadius.all(Radius.circular(10)),
                                border: Border.all(color: skimColors.border),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: <Widget>[
                                  if (row.state == _VpnRowState.fetching)
                                    const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  else
                                    Icon(
                                      stateIcon,
                                      size: 18,
                                      color: stateColor,
                                    ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        Row(
                                          children: <Widget>[
                                            if (row.item.isPriority1) ...<Widget>[
                                              const CorpusTierBadge(
                                                tier: CorpusTier.coreAnchor,
                                                compact: true,
                                                useShortLabel: true,
                                              ),
                                              const SizedBox(width: 6),
                                            ],
                                            Expanded(
                                              child: Text(
                                                work?.title ?? 'Untitled paper',
                                                style: theme
                                                    .textTheme.bodyMedium
                                                    ?.copyWith(
                                                  fontWeight: FontWeight.w600,
                                                ),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ),
                                        if (row.message != null &&
                                            row.message!
                                                .trim()
                                                .isNotEmpty) ...<Widget>[
                                          const SizedBox(height: 2),
                                          Text(
                                            row.message!,
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(color: stateColor),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ] else if (work?.doi != null &&
                                            work!.doi!.trim().isNotEmpty) ...<Widget>[
                                          const SizedBox(height: 2),
                                          Text(
                                            work.doi!.trim(),
                                            style: theme.textTheme.labelSmall
                                                ?.copyWith(
                                              fontFamily:
                                                  SkimTheme.monoFontFamily,
                                              color: skimColors.subtleText,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  StatusPill(
                                    label: stateLabel,
                                    color: stateColor,
                                    compact: true,
                                  ),
                                  if (proxyUri != null &&
                                      (row.state == _VpnRowState.skipped ||
                                          row.state == _VpnRowState.failed))
                                    IconButton(
                                      tooltip: institutional.openButtonLabel,
                                      visualDensity: VisualDensity.compact,
                                      onPressed: () =>
                                          _openExternalUri(proxyUri),
                                      icon: const Icon(
                                        Icons.account_balance_outlined,
                                        size: 18,
                                      ),
                                    ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
        actions: <Widget>[
          if (_running)
            TextButton(
              onPressed: _cancelRequested
                  ? null
                  : () => setState(() => _cancelRequested = true),
              child: Text(_cancelRequested ? 'Cancelling...' : 'Cancel'),
            )
          else
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
            ),
          if (_fetchedCount > 0 && !_running)
            FilledButton.tonalIcon(
              onPressed: _triggeringAnalysis ? null : _analyzeFetchedNow,
              icon: _triggeringAnalysis
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.auto_awesome_outlined, size: 18),
              label: Text(
                _triggeringAnalysis
                    ? 'Triggering...'
                    : 'Analyze upgraded papers now',
              ),
            ),
          FilledButton.icon(
            onPressed: (_running || _rows.isEmpty) ? null : _startSync,
            icon: _running
                ? const SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.vpn_lock_outlined, size: 18),
            label: Text(
              _running
                  ? 'Fetching $_processed/${_rows.length}...'
                  : 'Start VPN fetch (${_rows.length} paper${_rows.length == 1 ? '' : 's'})',
            ),
          ),
        ],
      ),
    );
  }
}

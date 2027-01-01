import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';
import '../theme/skim_theme.dart';
import '../utils/fulltext_metadata_verifier.dart';
import '../utils/pdf_doi_matcher.dart';
import 'status_badges.dart';

enum _BatchUploadState { idle, uploading, uploaded, failed }

class _BatchPdfRow {
  _BatchPdfRow({
    required this.rowId,
    required this.file,
    required this.match,
    required this.selectedWorkId,
    required this.selected,
  });

  final int rowId;
  final PdfCandidateFile file;
  PdfPaperMatchResult match;
  String? selectedWorkId;
  bool selected;
  bool userOverridden = false;
  _BatchUploadState uploadState = _BatchUploadState.idle;
  String? errorMessage;
  String? storagePath;
  String? verifiedForWorkId;
  FulltextMetadataMatch? verificationMatch;
}

class BatchPdfUploadDialog extends ConsumerStatefulWidget {
  const BatchPdfUploadDialog({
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
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (BuildContext ctx) => BatchPdfUploadDialog(
        area: area,
        papers: papers,
      ),
    );
  }

  @override
  ConsumerState<BatchPdfUploadDialog> createState() =>
      _BatchPdfUploadDialogState();
}

class _BatchPdfUploadDialogState extends ConsumerState<BatchPdfUploadDialog> {
  final List<_BatchPdfRow> _rows = <_BatchPdfRow>[];
  late final List<IncludedPaperItem> _sortedPapers;
  late final Set<String> _validWorkIds;
  late final Map<String, IncludedPaperItem> _papersById;

  final Set<int> _undoingRowIds = <int>{};
  int _nextRowId = 1;
  int _matchGeneration = 0;
  bool _picking = false;
  bool _uploading = false;
  bool _cancelRequested = false;
  bool _triggeringAnalysis = false;
  int _uploadDone = 0;
  int _uploadTotal = 0;
  String? _statusNote;

  @override
  void initState() {
    super.initState();
    _sortedPapers = List<IncludedPaperItem>.from(widget.papers)
      ..sort((IncludedPaperItem a, IncludedPaperItem b) {
        final aMissing =
            (a.work?.fulltextSource ?? FulltextSource.none) ==
                FulltextSource.none;
        final bMissing =
            (b.work?.fulltextSource ?? FulltextSource.none) ==
                FulltextSource.none;
        if (aMissing != bMissing) {
          return aMissing ? -1 : 1;
        }
        if (a.isPriority1 != b.isPriority1) {
          return a.isPriority1 ? -1 : 1;
        }
        final aTitle = (a.work?.title ?? '').toLowerCase();
        final bTitle = (b.work?.title ?? '').toLowerCase();
        return aTitle.compareTo(bTitle);
      });
    _validWorkIds =
        widget.papers.map((IncludedPaperItem p) => p.workId).toSet();
    _papersById = <String, IncludedPaperItem>{
      for (final p in widget.papers) p.workId: p,
    };
  }

  FulltextMetadataMatch? _verificationForRow(_BatchPdfRow row) {
    final targetWorkId = row.selectedWorkId;
    if (targetWorkId == null ||
        row.match.confidence == PdfMatchConfidence.invalidPdf) {
      row.verifiedForWorkId = null;
      row.verificationMatch = null;
      return null;
    }
    if (row.verifiedForWorkId == targetWorkId) {
      return row.verificationMatch;
    }
    final targetWork = _papersById[targetWorkId]?.work;
    if (targetWork == null || row.file.bytes.isEmpty) {
      row.verifiedForWorkId = targetWorkId;
      row.verificationMatch = null;
      return null;
    }
    final match = verifyFulltextMatchesWork(
      bytes: row.file.bytes,
      isPdf: true,
      work: targetWork,
      fileName: row.file.name,
    );
    row.verifiedForWorkId = targetWorkId;
    row.verificationMatch = match;
    return match;
  }

  String _formatFileSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  String _paperDropdownLabel(IncludedPaperItem item) {
    final work = item.work;
    final missingFulltext =
        (work?.fulltextSource ?? FulltextSource.none) == FulltextSource.none;
    final year = work?.publishedAt?.year;
    final rawTitle = (work?.title ?? 'Untitled paper').trim();
    final shortTitle = rawTitle.length > 72
        ? '${rawTitle.substring(0, 71).trimRight()}…'
        : rawTitle;
    final prefixes = <String>[
      if (missingFulltext) '[Abstract only]',
      if (item.isPriority1) '[T1 · Core Anchor]',
    ];
    final prefixText = prefixes.isEmpty ? '' : '${prefixes.join(' ')} ';
    final yearText = year != null ? ' ($year)' : '';
    return '$prefixText$shortTitle$yearText';
  }

  Future<void> _pickPdfs() async {
    if (_picking || _uploading) return;
    setState(() {
      _picking = true;
      _statusNote = null;
    });

    try {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        type: FileType.custom,
        allowedExtensions: const <String>['pdf'],
        withData: true,
      );
      if (result == null || result.files.isEmpty || !mounted) return;

      final existingKeys = <String>{
        for (final row in _rows) '${row.file.name}::${row.file.bytes.length}',
      };
      var skippedDuplicates = 0;
      var unreadableCount = 0;
      final addedCandidates = <PdfCandidateFile>[];

      for (final file in result.files) {
        final bytes = file.bytes;
        if (bytes == null) {
          unreadableCount++;
          addedCandidates.add(
            PdfCandidateFile(name: file.name, bytes: Uint8List(0)),
          );
          continue;
        }
        final key = '${file.name}::${bytes.length}';
        if (existingKeys.contains(key)) {
          skippedDuplicates++;
          continue;
        }
        existingKeys.add(key);
        addedCandidates.add(
          PdfCandidateFile(name: file.name, bytes: bytes),
        );
      }

      if (addedCandidates.isEmpty) {
        setState(() {
          _statusNote = skippedDuplicates > 0
              ? 'All selected PDFs are already in the list.'
              : 'No readable PDF files selected.';
        });
        return;
      }

      // Re-run matcher across all un-uploaded files so duplicate assignment
      // resolution stays globally consistent across batches.
      final filesToMatch = <PdfCandidateFile>[];
      final targetRows = <_BatchPdfRow>[];
      for (final row in _rows) {
        if (row.uploadState != _BatchUploadState.uploaded) {
          filesToMatch.add(row.file);
          targetRows.add(row);
        }
      }
      final newRowStart = filesToMatch.length;
      filesToMatch.addAll(addedCandidates);

      final matches = matchPdfFilesToPapers(
        files: filesToMatch,
        papers: widget.papers,
      );

      setState(() {
        _matchGeneration++;
        for (int i = 0; i < targetRows.length; i++) {
          final row = targetRows[i];
          final m = matches[i];
          row.match = m;
          if (!row.userOverridden) {
            final matchedId = m.matchedPaper?.workId;
            row.selectedWorkId = (matchedId != null &&
                    _validWorkIds.contains(matchedId))
                ? matchedId
                : null;
            row.selected = m.isMatched && row.selectedWorkId != null;
          }
        }
        for (int i = newRowStart; i < matches.length; i++) {
          final m = matches[i];
          final matchedId = m.matchedPaper?.workId;
          final validId = (matchedId != null &&
                  _validWorkIds.contains(matchedId) &&
                  m.confidence != PdfMatchConfidence.invalidPdf)
              ? matchedId
              : null;
          _rows.add(
            _BatchPdfRow(
              rowId: _nextRowId++,
              file: m.file,
              match: m,
              selectedWorkId: validId,
              selected: m.isMatched && validId != null,
            ),
          );
        }

        final notes = <String>[
          if (skippedDuplicates > 0)
            'Skipped $skippedDuplicates duplicate file${skippedDuplicates == 1 ? '' : 's'}.',
          if (unreadableCount > 0)
            '$unreadableCount file${unreadableCount == 1 ? '' : 's'} had unreadable bytes.',
        ];
        _statusNote = notes.isEmpty ? null : notes.join(' ');
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusNote = 'Could not read PDF files: $e');
    } finally {
      if (mounted) {
        setState(() => _picking = false);
      }
    }
  }

  List<_BatchPdfRow> get _eligibleUploadRows {
    return _rows.where((_BatchPdfRow row) {
      return row.selected &&
          row.selectedWorkId != null &&
          row.match.confidence != PdfMatchConfidence.invalidPdf &&
          row.uploadState != _BatchUploadState.uploaded;
    }).toList();
  }

  int get _matchedCount {
    var count = 0;
    for (final row in _rows) {
      if (row.uploadState == _BatchUploadState.uploaded) continue;
      if (row.match.confidence == PdfMatchConfidence.invalidPdf) continue;
      if (row.selectedWorkId != null) {
        count++;
      }
    }
    return count;
  }

  int get _needsReviewCount {
    var count = 0;
    for (final row in _rows) {
      if (row.uploadState == _BatchUploadState.uploaded) continue;
      if (row.match.confidence == PdfMatchConfidence.invalidPdf ||
          row.match.confidence == PdfMatchConfidence.unmatched ||
          (row.match.confidence == PdfMatchConfidence.fuzzyTitle &&
              !row.userOverridden) ||
          row.selectedWorkId == null) {
        count++;
      }
    }
    return count;
  }

  int get _uploadedCount {
    var count = 0;
    for (final row in _rows) {
      if (row.uploadState == _BatchUploadState.uploaded) {
        count++;
      }
    }
    return count;
  }

  Set<String> get _duplicateTargetWorkIds {
    final counts = <String, int>{};
    for (final row in _eligibleUploadRows) {
      final wid = row.selectedWorkId;
      if (wid != null) {
        counts[wid] = (counts[wid] ?? 0) + 1;
      }
    }
    return counts.entries
        .where((MapEntry<String, int> e) => e.value > 1)
        .map((MapEntry<String, int> e) => e.key)
        .toSet();
  }

  Future<void> _uploadSelected() async {
    final queue = _eligibleUploadRows;
    if (queue.isEmpty || _uploading) return;

    setState(() {
      _uploading = true;
      _cancelRequested = false;
      _uploadDone = 0;
      _uploadTotal = queue.length;
      _statusNote = null;
    });

    final repo = ref.read(skimRepositoryProvider);
    var anySuccess = false;
    var failedCount = 0;

    for (final row in queue) {
      if (_cancelRequested || !mounted) break;
      final targetWorkId = row.selectedWorkId;
      if (targetWorkId == null) continue;

      setState(() {
        row.uploadState = _BatchUploadState.uploading;
        row.errorMessage = null;
      });

      try {
        final targetPaper = _papersById[targetWorkId];
        final targetWork = targetPaper?.work;
        final precomputedMatch = _verificationForRow(row);
        final storagePath = await repo.uploadManualPdf(
          areaId: widget.area.id,
          workId: targetWorkId,
          bytes: row.file.bytes,
          work: targetWork,
          precomputedMatch: precomputedMatch,
        );
        anySuccess = true;
        if (!mounted) break;
        setState(() {
          row.uploadState = _BatchUploadState.uploaded;
          row.storagePath = storagePath;
          row.selected = false;
          _uploadDone++;
        });
      } on StorageException catch (e) {
        failedCount++;
        if (!mounted) break;
        setState(() {
          row.uploadState = _BatchUploadState.failed;
          row.errorMessage = 'Storage error: ${e.message}';
          _uploadDone++;
        });
      } on FormatException catch (e) {
        failedCount++;
        if (!mounted) break;
        setState(() {
          row.uploadState = _BatchUploadState.failed;
          row.errorMessage = e.message;
          _uploadDone++;
        });
      } catch (e) {
        failedCount++;
        if (!mounted) break;
        setState(() {
          row.uploadState = _BatchUploadState.failed;
          row.errorMessage = e.toString();
          _uploadDone++;
        });
      }
    }

    if (!mounted) return;
    if (anySuccess) {
      ref.invalidate(includedPapersProvider(widget.area.id));
    }
    setState(() {
      _uploading = false;
      if (_cancelRequested) {
        _statusNote = 'Upload cancelled after $_uploadDone of $_uploadTotal.';
      } else if (failedCount > 0) {
        _statusNote =
            'Uploaded ${_uploadDone - failedCount} PDFs; $failedCount failed.';
      }
    });
  }

  Future<void> _analyzeUploadedNow() async {
    if (_triggeringAnalysis || _uploading) return;
    final uploadedCount = _uploadedCount;
    if (uploadedCount == 0) return;

    final uploadedWorkIds = _rows
        .where(
          (_BatchPdfRow r) =>
              r.uploadState == _BatchUploadState.uploaded &&
              r.selectedWorkId != null,
        )
        .map((_BatchPdfRow r) => r.selectedWorkId!)
        .toSet()
        .toList();

    setState(() => _triggeringAnalysis = true);
    try {
      final repo = ref.read(skimRepositoryProvider);
      if (uploadedWorkIds.isNotEmpty) {
        await repo.queuePapersForReanalysis(
          areaId: widget.area.id,
          workIds: uploadedWorkIds,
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
                '$uploadedCount upgraded PDF${uploadedCount == 1 ? '' : 's'}',
            dispatchResponse: dispatch,
          );
      if (!mounted) return;
      ref.invalidate(includedPapersProvider(widget.area.id));
      final messenger = ScaffoldMessenger.of(context);
      Navigator.of(context).pop();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Full-text analysis triggered for $uploadedCount upgraded '
            'paper${uploadedCount == 1 ? '' : 's'} in "${widget.area.name}" — '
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

  Future<void> _undoUploadedRow(_BatchPdfRow row) async {
    final targetWorkId = row.selectedWorkId;
    if (targetWorkId == null ||
        _uploading ||
        _undoingRowIds.contains(row.rowId)) {
      return;
    }
    setState(() {
      _undoingRowIds.add(row.rowId);
      _statusNote = null;
    });
    try {
      await ref.read(skimRepositoryProvider).removeWorkFulltext(
            areaId: widget.area.id,
            workId: targetWorkId,
            storagePath: row.storagePath,
          );
      if (!mounted) return;
      ref.invalidate(includedPapersProvider(widget.area.id));
      setState(() {
        row.uploadState = _BatchUploadState.idle;
        row.storagePath = null;
        row.selected = true;
        row.errorMessage = null;
        _statusNote = 'Undid upload for "${row.file.name}".';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusNote = 'Could not undo "${row.file.name}": $e';
      });
    } finally {
      if (mounted) {
        setState(() => _undoingRowIds.remove(row.rowId));
      }
    }
  }

  (String label, Color color, IconData icon) _confidenceBadge(
    PdfMatchConfidence confidence,
    SkimColors skimColors,
  ) {
    return switch (confidence) {
      PdfMatchConfidence.exactDoi => (
          'Exact DOI',
          skimColors.include,
          Icons.verified_outlined,
        ),
      PdfMatchConfidence.doiSuffix => (
          'DOI suffix',
          skimColors.include,
          Icons.check_circle_outline,
        ),
      PdfMatchConfidence.exactArxiv => (
          'arXiv ID',
          skimColors.info,
          Icons.article_outlined,
        ),
      PdfMatchConfidence.fuzzyTitle => (
          'Title match',
          skimColors.defer,
          Icons.manage_search_rounded,
        ),
      PdfMatchConfidence.unmatched => (
          'Unmatched',
          skimColors.neutral,
          Icons.help_outline_rounded,
        ),
      PdfMatchConfidence.invalidPdf => (
          'Invalid PDF',
          skimColors.exclude,
          Icons.error_outline,
        ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);
    final eligibleCount = _eligibleUploadRows.length;
    final duplicateTargets = _duplicateTargetWorkIds;
    final uploadedCount = _uploadedCount;
    final needsReviewCount = _needsReviewCount;
    final matchedCount = _matchedCount;

    return PopScope(
      canPop: !_uploading,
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
                Icons.upload_file_outlined,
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
                    'Batch attach PDFs',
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
              onPressed: _uploading ? null : () => Navigator.of(context).pop(),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        content: SizedBox(
          width: 760,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 560),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    FilledButton.tonalIcon(
                      onPressed: (_picking || _uploading) ? null : _pickPdfs,
                      icon: _picking
                          ? const SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.folder_open_outlined, size: 18),
                      label: Text(
                        _rows.isEmpty ? 'Select PDFs...' : 'Add more PDFs',
                      ),
                    ),
                    StatusPill(
                      label: 'Matched: $matchedCount',
                      color: skimColors.include,
                      icon: Icons.check_circle_outline,
                      compact: true,
                      tabularFigures: true,
                    ),
                    StatusPill(
                      label: 'Needs review: $needsReviewCount',
                      color: needsReviewCount > 0
                          ? skimColors.defer
                          : skimColors.neutral,
                      icon: Icons.rate_review_outlined,
                      compact: true,
                      tabularFigures: true,
                    ),
                    StatusPill(
                      label: 'Uploaded: $uploadedCount',
                      color: uploadedCount > 0
                          ? skimColors.info
                          : skimColors.neutral,
                      icon: Icons.cloud_done_outlined,
                      compact: true,
                      tabularFigures: true,
                    ),
                  ],
                ),
                if (duplicateTargets.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: skimColors.defer.withValues(alpha: 0.12),
                      borderRadius: const BorderRadius.all(Radius.circular(10)),
                      border: Border.all(
                        color: skimColors.defer.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      children: <Widget>[
                        Icon(
                          Icons.warning_amber_rounded,
                          size: 16,
                          color: skimColors.defer,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Multiple selected PDFs point to the same paper. '
                            'Later uploads will overwrite earlier ones.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (_uploading) ...<Widget>[
                  const SizedBox(height: 12),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: LinearProgressIndicator(
                          value: _uploadTotal > 0
                              ? _uploadDone / _uploadTotal
                              : null,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        '$_uploadDone / $_uploadTotal',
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
                if (uploadedCount > 0 && !_uploading) ...<Widget>[
                  const SizedBox(height: 10),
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
                            '$uploadedCount full text${uploadedCount == 1 ? '' : 's'} uploaded and queued — ready to upgrade summaries from abstract-only to full text.',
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
                if (_statusNote != null) ...<Widget>[
                  const SizedBox(height: 10),
                  Text(
                    _statusNote!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: skimColors.subtleText,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Flexible(
                  child: _rows.isEmpty
                      ? Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(28),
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
                                Icons.picture_as_pdf_outlined,
                                size: 40,
                                color: skimColors.subtleText,
                              ),
                              const SizedBox(height: 10),
                              Text(
                                'Pick one or more downloaded PDFs',
                                style: theme.textTheme.titleSmall,
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'skim.sci inspects PDF metadata, DOIs, arXiv IDs, '
                                'and filenames locally in memory to match each file '
                                'to a paper in "${widget.area.name}".',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: skimColors.subtleText,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ),
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          itemCount: _rows.length,
                          separatorBuilder: (BuildContext context, int index) =>
                              const SizedBox(height: 8),
                          itemBuilder: (BuildContext ctx, int index) {
                            final row = _rows[index];
                            return _buildRowCard(
                              row: row,
                              theme: theme,
                              skimColors: skimColors,
                              isDuplicateTarget: row.selected &&
                                  row.selectedWorkId != null &&
                                  duplicateTargets.contains(row.selectedWorkId),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
        actions: <Widget>[
          if (_uploading)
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
          if (uploadedCount > 0 && !_uploading)
            FilledButton.tonalIcon(
              onPressed: _triggeringAnalysis ? null : _analyzeUploadedNow,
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
            onPressed:
                (_uploading || eligibleCount == 0) ? null : _uploadSelected,
            icon: _uploading
                ? const SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.cloud_upload_outlined, size: 18),
            label: Text(
              _uploading
                  ? 'Uploading $_uploadDone/$_uploadTotal...'
                  : 'Upload $eligibleCount matched PDF${eligibleCount == 1 ? '' : 's'}',
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRowCard({
    required _BatchPdfRow row,
    required ThemeData theme,
    required SkimColors skimColors,
    required bool isDuplicateTarget,
  }) {
    final (badgeLabel, badgeColor, badgeIcon) =
        _confidenceBadge(row.match.confidence, skimColors);
    final isInvalid = row.match.confidence == PdfMatchConfidence.invalidPdf;
    final isUploaded = row.uploadState == _BatchUploadState.uploaded;
    final isRowUploading = row.uploadState == _BatchUploadState.uploading;
    final canEdit = !isInvalid && !isUploaded && !_uploading;
    final targetWork = row.selectedWorkId != null
        ? _papersById[row.selectedWorkId!]?.work
        : null;
    final verification = _verificationForRow(row);
    final hasVerificationMismatch =
        verification != null && verification.isMismatch;

    final detectedChips = <Widget>[
      if (row.match.detectedDoi != null &&
          row.match.detectedDoi!.trim().isNotEmpty)
        _DetectedInfoChip(
          icon: Icons.tag_rounded,
          label: 'DOI: ${row.match.detectedDoi!.trim()}',
          skimColors: skimColors,
        ),
      if (row.match.detectedArxivId != null &&
          row.match.detectedArxivId!.trim().isNotEmpty)
        _DetectedInfoChip(
          icon: Icons.article_outlined,
          label: 'arXiv: ${row.match.detectedArxivId!.trim()}',
          skimColors: skimColors,
        ),
      if (row.match.detectedTitle != null &&
          row.match.detectedTitle!.trim().isNotEmpty)
        _DetectedInfoChip(
          icon: Icons.title_rounded,
          label: row.match.detectedTitle!.trim(),
          skimColors: skimColors,
          maxWidth: 320,
        ),
    ];

    final statusColor = switch (row.uploadState) {
      _BatchUploadState.uploaded => skimColors.include,
      _BatchUploadState.failed => skimColors.exclude,
      _BatchUploadState.uploading => skimColors.info,
      _BatchUploadState.idle =>
        isDuplicateTarget ? skimColors.defer : skimColors.subtleText,
    };

    final statusText = switch (row.uploadState) {
      _BatchUploadState.uploaded =>
        'Uploaded${row.storagePath != null ? ' · ${row.storagePath}' : ''} (queued for re-analysis)',
      _BatchUploadState.failed =>
        row.errorMessage ?? 'Upload failed. Check connection and retry.',
      _BatchUploadState.uploading => 'Uploading PDF to Storage...',
      _BatchUploadState.idle => isDuplicateTarget
          ? 'Duplicate target selected — another PDF also maps to this paper.'
          : row.match.reason,
    };

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isUploaded
            ? skimColors.include.withValues(alpha: 0.06)
            : skimColors.elevatedBg,
        borderRadius: const BorderRadius.all(Radius.circular(12)),
        border: Border.all(
          color: row.uploadState == _BatchUploadState.failed
              ? skimColors.exclude.withValues(alpha: 0.45)
              : isDuplicateTarget
                  ? skimColors.defer.withValues(alpha: 0.5)
                  : skimColors.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Checkbox(
                value: row.selected,
                visualDensity: VisualDensity.compact,
                onChanged: (canEdit && row.selectedWorkId != null)
                    ? (bool? value) {
                        setState(() => row.selected = value ?? false);
                      }
                    : null,
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      row.file.name,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      _formatFileSize(row.file.bytes.length),
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontFamily: SkimTheme.monoFontFamily,
                        color: skimColors.subtleText,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (isRowUploading)
                const Padding(
                  padding: EdgeInsets.only(right: 8),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else if (isUploaded) ...<Widget>[
                StatusPill(
                  label: 'Uploaded',
                  color: skimColors.include,
                  icon: Icons.cloud_done_outlined,
                  compact: true,
                ),
                const SizedBox(width: 4),
                TextButton.icon(
                  onPressed: (_uploading || _undoingRowIds.contains(row.rowId))
                      ? null
                      : () => _undoUploadedRow(row),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    foregroundColor: skimColors.exclude,
                  ),
                  icon: _undoingRowIds.contains(row.rowId)
                      ? const SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.undo_rounded, size: 15),
                  label: Text(
                    _undoingRowIds.contains(row.rowId) ? 'Undoing...' : 'Undo',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ]
              else
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    if (hasVerificationMismatch)
                      FulltextMismatchBadge(
                        work: targetWork,
                        match: verification,
                        compact: true,
                      ),
                    StatusPill(
                      label: badgeLabel,
                      color: badgeColor,
                      icon: badgeIcon,
                      compact: true,
                    ),
                  ],
                ),
            ],
          ),
          if (detectedChips.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 40),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: detectedChips,
              ),
            ),
          ],
          if (!isInvalid) ...<Widget>[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(left: 40),
              child: DropdownButtonFormField<String?>(
                key: ValueKey<String>(
                  'pdf_row_${row.rowId}_${row.selectedWorkId ?? 'none'}_$_matchGeneration',
                ),
                initialValue: (row.selectedWorkId != null &&
                        _validWorkIds.contains(row.selectedWorkId))
                    ? row.selectedWorkId
                    : null,
                isExpanded: true,
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: 'Target paper',
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                ),
                items: <DropdownMenuItem<String?>>[
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('— Do not attach —'),
                  ),
                  for (final paper in _sortedPapers)
                    DropdownMenuItem<String?>(
                      value: paper.workId,
                      child: Text(
                        _paperDropdownLabel(paper),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: canEdit
                    ? (String? value) {
                        setState(() {
                          row.userOverridden = true;
                          row.selectedWorkId = value;
                          row.selected = value != null;
                          row.verifiedForWorkId = null;
                          row.verificationMatch = null;
                          if (row.uploadState == _BatchUploadState.failed) {
                            row.uploadState = _BatchUploadState.idle;
                            row.errorMessage = null;
                          }
                        });
                      }
                    : null,
              ),
            ),
          ],
          if (statusText.trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 40),
              child: Text(
                statusText,
                style: theme.textTheme.bodySmall?.copyWith(color: statusColor),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _DetectedInfoChip extends StatelessWidget {
  const _DetectedInfoChip({
    required this.icon,
    required this.label,
    required this.skimColors,
    this.maxWidth = 260,
  });

  final IconData icon;
  final String label;
  final SkimColors skimColors;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      constraints: BoxConstraints(maxWidth: maxWidth),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: skimColors.cardBg,
        borderRadius: const BorderRadius.all(Radius.circular(6)),
        border: Border.all(color: skimColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 12, color: skimColors.subtleText),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                fontFamily: SkimTheme.monoFontFamily,
                color: skimColors.subtleText,
                fontSize: 10.5,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

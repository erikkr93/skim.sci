import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../models/skim_models.dart';

/// Escapes a single CSV field according to RFC 4180.
String escapeCsvField(String value) {
  final needsQuoting = value.contains(',') ||
      value.contains('"') ||
      value.contains('\n') ||
      value.contains('\r');
  if (!needsQuoting) {
    return value;
  }
  final escaped = value.replaceAll('"', '""');
  return '"$escaped"';
}

/// Builds an RFC 4180 CSV matrix of included papers x active extraction questions.
String buildExtractionMatrixCsv({
  required List<IncludedPaperItem> papers,
  required List<AreaExtractionQuestion> questions,
  required List<PaperQuestionAnswer> answers,
}) {
  final activeQuestions = questions
      .where((AreaExtractionQuestion q) => q.isActive)
      .toList()
    ..sort((AreaExtractionQuestion a, AreaExtractionQuestion b) {
      final orderCmp = a.displayOrder.compareTo(b.displayOrder);
      if (orderCmp != 0) return orderCmp;
      return a.label.compareTo(b.label);
    });

  final answerLookup = <String, PaperQuestionAnswer>{};
  for (final answer in answers) {
    answerLookup['${answer.workId}::${answer.questionId}'] = answer;
  }

  final headers = <String>[
    'Priority',
    'Title',
    'Authors',
    'Year',
    'Venue',
    'DOI',
    'arXiv',
    for (final q in activeQuestions) q.label,
  ];

  final lines = <String>[
    headers.map(escapeCsvField).join(','),
  ];

  for (final paper in papers) {
    final work = paper.work;
    final publishedAt = work?.publishedAt;
    final row = <String>[
      paper.isPriority1 ? 'Priority 1 (Seed)' : 'Priority 2',
      work?.title ?? 'Untitled paper',
      work?.formattedAuthors ?? '',
      publishedAt != null ? publishedAt.year.toString() : '',
      work?.venue ?? '',
      work?.doi ?? '',
      work?.arxivId ?? '',
      for (final q in activeQuestions)
        answerLookup['${paper.workId}::${q.id}']?.answerText ?? '',
    ];
    lines.add(row.map(escapeCsvField).join(','));
  }

  return lines.join('\r\n');
}

/// Prompts the user to save CSV content (works on Web, Windows, Android, iOS).
Future<String?> exportExtractionCsv({
  required String fileName,
  required String csvContent,
}) {
  return FilePicker.platform.saveFile(
    dialogTitle: 'Export extraction table as CSV',
    fileName: fileName,
    type: FileType.custom,
    allowedExtensions: const <String>['csv'],
    bytes: Uint8List.fromList(utf8.encode(csvContent)),
  );
}

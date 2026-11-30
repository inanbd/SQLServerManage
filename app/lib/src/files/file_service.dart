import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// A file type offered in open/save dialogs.
class FileTypeFilter {
  const FileTypeFilter(this.label, this.extensions);

  final String label;

  /// Without dots, e.g. `['sql']`.
  final List<String> extensions;

  static const sql = FileTypeFilter('SQL Server files', ['sql']);
  static const plan = FileTypeFilter('Execution plan files', ['sqlplan']);
  static const rpt = FileTypeFilter('Report files', ['rpt', 'txt']);
  static const csv = FileTypeFilter('CSV (comma separated)', ['csv']);
  static const tsv = FileTypeFilter('Tab separated', ['tsv', 'txt']);
  static const json = FileTypeFilter('JSON', ['json']);
  static const all = FileTypeFilter('All files', ['*']);
}

/// Incremental writer for streaming results to a file.
abstract class TextFileWriter {
  void write(String text);
  Future<void> close();
}

/// File access behind an interface so widget tests can use a fake.
abstract class FileService {
  /// Asks the user for a file to open; `null` when cancelled.
  Future<String?> pickOpenPath(List<FileTypeFilter> types);

  /// Asks the user where to save; `null` when cancelled.
  Future<String?> pickSavePath(
    String suggestedName,
    List<FileTypeFilter> types,
  );

  Future<String> readText(String path);
  Future<void> writeText(String path, String text);
  Future<TextFileWriter> openWriter(String path);

  /// Synchronous read for SQLCMD `:r` includes.
  String readTextSync(String path);
}

/// Native file dialogs (file_selector) and dart:io.
class NativeFileService implements FileService {
  const NativeFileService();

  List<XTypeGroup> _groups(List<FileTypeFilter> types) => [
    for (final t in types)
      XTypeGroup(
        label: t.label,
        extensions: t.extensions.contains('*') ? null : t.extensions,
      ),
  ];

  @override
  Future<String?> pickOpenPath(List<FileTypeFilter> types) async {
    final file = await openFile(acceptedTypeGroups: _groups(types));
    return file?.path;
  }

  @override
  Future<String?> pickSavePath(
    String suggestedName,
    List<FileTypeFilter> types,
  ) async {
    final location = await getSaveLocation(
      suggestedName: suggestedName,
      acceptedTypeGroups: _groups(types),
    );
    return location?.path;
  }

  @override
  Future<String> readText(String path) => File(path).readAsString();

  @override
  String readTextSync(String path) => File(path).readAsStringSync();

  @override
  Future<void> writeText(String path, String text) =>
      File(path).writeAsString(text, flush: true);

  @override
  Future<TextFileWriter> openWriter(String path) async =>
      _IoWriter(File(path).openWrite());
}

class _IoWriter implements TextFileWriter {
  _IoWriter(this._sink);
  final IOSink _sink;

  @override
  void write(String text) => _sink.write(text);

  @override
  Future<void> close() async {
    await _sink.flush();
    await _sink.close();
  }
}

/// File name without directories.
String baseName(String path) {
  final i = path.lastIndexOf(RegExp(r'[/\\]'));
  return i < 0 ? path : path.substring(i + 1);
}

/// Directory of [path] (empty when it has none).
String dirName(String path) {
  final i = path.lastIndexOf(RegExp(r'[/\\]'));
  return i < 0 ? '' : path.substring(0, i);
}

final fileServiceProvider = Provider<FileService>(
  (ref) => const NativeFileService(),
);

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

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

  /// Asks the user where to save; `null` when cancelled. On Android and
  /// iOS, which have no save dialog, returns a new file in the app's
  /// Exports folder instead.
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

  static bool get _isMobile => Platform.isAndroid || Platform.isIOS;

  @override
  Future<String?> pickOpenPath(List<FileTypeFilter> types) async {
    // Android filters by MIME type, and files like .sql are often stored
    // with a generic one, so the picker would grey them out.
    final file = await openFile(
      acceptedTypeGroups: Platform.isAndroid ? const [] : _groups(types),
    );
    return file?.path;
  }

  @override
  Future<String?> pickSavePath(
    String suggestedName,
    List<FileTypeFilter> types,
  ) async {
    if (_isMobile) {
      final dir = Directory('${(await _mobileBaseDirectory()).path}/Exports');
      await dir.create(recursive: true);
      return uniqueFilePath(
        dir.path,
        suggestedName,
        (p) => File(p).existsSync(),
      );
    }
    final location = await getSaveLocation(
      suggestedName: suggestedName,
      acceptedTypeGroups: _groups(types),
    );
    return location?.path;
  }

  /// Android: the app's folder on shared storage (`Android/data/<app>/files`),
  /// reachable over USB. iOS: Documents, shown in the Files app.
  static Future<Directory> _mobileBaseDirectory() async {
    if (Platform.isAndroid) {
      final external = await getExternalStorageDirectory();
      if (external != null) return external;
    }
    return getApplicationDocumentsDirectory();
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

/// `dir/name`, or `dir/name (2).ext`, `dir/name (3).ext`, ... when [exists]
/// says the name is taken.
String uniqueFilePath(
  String dir,
  String name,
  bool Function(String path) exists,
) {
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final ext = dot > 0 ? name.substring(dot) : '';
  var candidate = '$dir/$name';
  for (var n = 2; exists(candidate); n++) {
    candidate = '$dir/$stem ($n)$ext';
  }
  return candidate;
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

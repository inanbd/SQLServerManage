import 'package:sqlserver_manage/src/files/file_service.dart';

/// In-memory files with scripted answers to open/save dialogs.
class FakeFileService implements FileService {
  final Map<String, String> files = {};

  /// Answers for the next "open" dialogs (null = cancelled).
  final List<String?> openAnswers = [];

  /// Answers for the next "save" dialogs (null = cancelled).
  final List<String?> saveAnswers = [];

  /// Suggested names passed to save dialogs.
  final List<String> savePrompts = [];

  @override
  Future<String?> pickOpenPath(List<FileTypeFilter> types) async =>
      openAnswers.isEmpty ? null : openAnswers.removeAt(0);

  @override
  Future<String?> pickSavePath(
    String suggestedName,
    List<FileTypeFilter> types,
  ) async {
    savePrompts.add(suggestedName);
    return saveAnswers.isEmpty ? null : saveAnswers.removeAt(0);
  }

  @override
  Future<String> readText(String path) async => readTextSync(path);

  @override
  String readTextSync(String path) {
    final text = files[path];
    if (text == null) throw StateError('No such file: $path');
    return text;
  }

  @override
  Future<void> writeText(String path, String text) async => files[path] = text;

  @override
  Future<TextFileWriter> openWriter(String path) async =>
      _FakeWriter(this, path);
}

class _FakeWriter implements TextFileWriter {
  _FakeWriter(this.service, this.path);
  final FakeFileService service;
  final String path;
  final _buffer = StringBuffer();

  @override
  void write(String text) => _buffer.write(text);

  @override
  Future<void> close() async => service.files[path] = _buffer.toString();
}

import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';
import 'package:tsql_language/tsql_language.dart';

/// Syntax highlighting for the T-SQL editor, driven by [tokenizeTsql].
///
/// Plugged into re_editor as the controller's `spanBuilder`. The whole
/// document is tokenized once per edit (so block comments and strings that
/// span lines are coloured correctly) and the tokens are cut into per-line
/// segments; each visible line then just looks its segments up.
class TsqlHighlighter {
  CodeLines? _lines;
  List<List<HighlightSegment>> _segments = const [];

  /// Segments for [index] in [lines], tokenizing the document if [lines]
  /// changed since the last call.
  List<HighlightSegment> segmentsFor(CodeLines lines, int index) {
    if (!identical(lines, _lines)) {
      _lines = lines;
      _segments = segmentLines([
        for (var i = 0; i < lines.length; i++) lines[i].text,
      ]);
    }
    return index < _segments.length ? _segments[index] : const [];
  }

  /// re_editor `CodeLineSpanBuilder`.
  TextSpan build({
    required BuildContext context,
    required int index,
    required CodeLine codeLine,
    required TextSpan textSpan,
    required TextStyle style,
    required CodeLines lines,
  }) {
    final text = codeLine.text;
    final segments = segmentsFor(lines, index);
    if (segments.isEmpty || text.isEmpty) return textSpan;
    final palette = TsqlPalette.of(Theme.of(context).brightness);
    final children = <TextSpan>[];
    var pos = 0;
    for (final s in segments) {
      final start = s.start.clamp(0, text.length);
      final end = s.end.clamp(0, text.length);
      if (start > pos) children.add(TextSpan(text: text.substring(pos, start)));
      if (end > start) {
        children.add(
          TextSpan(text: text.substring(start, end), style: palette[s.kind]),
        );
      }
      pos = end;
    }
    if (pos < text.length) children.add(TextSpan(text: text.substring(pos)));
    return TextSpan(style: style, children: children);
  }

  /// Splits [lines] into coloured segments (one list per line). Exposed for
  /// tests.
  static List<List<HighlightSegment>> segmentLines(List<String> lines) {
    final text = lines.join('\n');
    final lineStarts = <int>[];
    var offset = 0;
    for (final l in lines) {
      lineStarts.add(offset);
      offset += l.length + 1;
    }
    final out = [for (var i = 0; i < lines.length; i++) <HighlightSegment>[]];
    var line = 0;
    for (final t in tokenizeTsql(text)) {
      if (t.kind == TsqlTokenKind.whitespace ||
          t.kind == TsqlTokenKind.identifier ||
          t.kind == TsqlTokenKind.punctuation ||
          t.kind == TsqlTokenKind.unknown) {
        continue;
      }
      while (line + 1 < lineStarts.length && lineStarts[line + 1] <= t.start) {
        line++;
      }
      // Cut multi-line tokens (block comments, strings) at line breaks.
      var start = t.start;
      var l = line;
      while (start < t.end && l < lines.length) {
        final lineEnd = lineStarts[l] + lines[l].length;
        final end = t.end < lineEnd ? t.end : lineEnd;
        if (end > start) {
          out[l].add(
            HighlightSegment(
              start - lineStarts[l],
              end - lineStarts[l],
              t.kind,
            ),
          );
        }
        l++;
        if (l < lineStarts.length) start = lineStarts[l];
      }
    }
    return out;
  }
}

/// A coloured run within one line.
@immutable
class HighlightSegment {
  const HighlightSegment(this.start, this.end, this.kind);

  final int start;
  final int end;
  final TsqlTokenKind kind;

  @override
  bool operator ==(Object other) =>
      other is HighlightSegment &&
      other.start == start &&
      other.end == end &&
      other.kind == kind;

  @override
  int get hashCode => Object.hash(start, end, kind);

  @override
  String toString() => '$kind[$start,$end)';
}

/// Token colours, modelled on SSMS's light and dark editor themes.
class TsqlPalette {
  const TsqlPalette._(this._styles);

  final Map<TsqlTokenKind, TextStyle> _styles;

  TextStyle? operator [](TsqlTokenKind kind) => _styles[kind];

  static TsqlPalette of(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  static const light = TsqlPalette._({
    TsqlTokenKind.keyword: TextStyle(color: Color(0xFF0000FF)),
    TsqlTokenKind.dataType: TextStyle(color: Color(0xFF0000FF)),
    TsqlTokenKind.function: TextStyle(color: Color(0xFFB000B0)),
    TsqlTokenKind.systemVariable: TextStyle(color: Color(0xFFB000B0)),
    TsqlTokenKind.variable: TextStyle(color: Color(0xFF1F377F)),
    TsqlTokenKind.string: TextStyle(color: Color(0xFFC00000)),
    TsqlTokenKind.lineComment: TextStyle(color: Color(0xFF008000)),
    TsqlTokenKind.blockComment: TextStyle(color: Color(0xFF008000)),
    TsqlTokenKind.number: TextStyle(color: Color(0xFF09885A)),
    TsqlTokenKind.operator: TextStyle(color: Color(0xFF6E6E6E)),
    TsqlTokenKind.quotedIdentifier: TextStyle(color: Color(0xFF267F99)),
  });

  static const dark = TsqlPalette._({
    TsqlTokenKind.keyword: TextStyle(color: Color(0xFF569CD6)),
    TsqlTokenKind.dataType: TextStyle(color: Color(0xFF4EC9B0)),
    TsqlTokenKind.function: TextStyle(color: Color(0xFFDCDCAA)),
    TsqlTokenKind.systemVariable: TextStyle(color: Color(0xFFC586C0)),
    TsqlTokenKind.variable: TextStyle(color: Color(0xFF9CDCFE)),
    TsqlTokenKind.string: TextStyle(color: Color(0xFFCE9178)),
    TsqlTokenKind.lineComment: TextStyle(color: Color(0xFF6A9955)),
    TsqlTokenKind.blockComment: TextStyle(color: Color(0xFF6A9955)),
    TsqlTokenKind.number: TextStyle(color: Color(0xFFB5CEA8)),
    TsqlTokenKind.operator: TextStyle(color: Color(0xFFB4B4B4)),
    TsqlTokenKind.quotedIdentifier: TextStyle(color: Color(0xFF4EC9B0)),
  });
}

/// Creates an editor controller whose lines are highlighted as T-SQL.
CodeLineEditingController createTsqlEditingController(String text) {
  final highlighter = TsqlHighlighter();
  late final CodeLineEditingController controller;
  controller = CodeLineEditingController(
    spanBuilder:
        ({
          required BuildContext context,
          required int index,
          required CodeLine codeLine,
          required TextSpan textSpan,
          required TextStyle style,
        }) => highlighter.build(
          context: context,
          index: index,
          codeLine: codeLine,
          textSpan: textSpan,
          style: style,
          lines: controller.codeLines,
        ),
  );
  if (text.isNotEmpty) controller.text = text;
  // Start without an undo entry for the initial text.
  controller.clearHistory();
  return controller;
}

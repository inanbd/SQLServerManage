import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';
import 'package:sqlserver_manage/src/editor/editor_commands.dart';
import 'package:sqlserver_manage/src/editor/tsql_highlighter.dart';
import 'package:tsql_language/tsql_language.dart';

/// Text of every coloured segment on [line], with its kind.
List<(String, TsqlTokenKind)> spans(List<String> lines, int line) {
  final segs = TsqlHighlighter.segmentLines(lines)[line];
  return [
    for (final s in segs) (lines[line].substring(s.start, s.end), s.kind),
  ];
}

void main() {
  group('T-SQL highlighting', () {
    test('colours keywords, functions, types, variables and literals', () {
      final lines = [
        "SELECT TOP (10) COUNT(*), @@ROWCOUNT, CAST(@x AS nvarchar(20)), "
            "N'it''s', 42, [Order Details] -- note",
      ];
      final s = spans(lines, 0);
      expect(s, contains(('SELECT', TsqlTokenKind.keyword)));
      expect(s, contains(('TOP', TsqlTokenKind.keyword)));
      expect(s, contains(('COUNT', TsqlTokenKind.function)));
      expect(s, contains(('@@ROWCOUNT', TsqlTokenKind.systemVariable)));
      expect(s, contains(('CAST', TsqlTokenKind.function)));
      expect(s, contains(('@x', TsqlTokenKind.variable)));
      expect(s, contains(('nvarchar', TsqlTokenKind.dataType)));
      expect(s, contains(("N'it''s'", TsqlTokenKind.string)));
      expect(s, contains(('42', TsqlTokenKind.number)));
      expect(s, contains(('[Order Details]', TsqlTokenKind.quotedIdentifier)));
      expect(s, contains(('-- note', TsqlTokenKind.lineComment)));
    });

    test('block comments and strings spanning lines are cut per line', () {
      final lines = [
        'SELECT 1 /* start',
        'middle',
        'end */ FROM t',
        "'a",
        "b'",
      ];
      expect(spans(lines, 0).last, ('/* start', TsqlTokenKind.blockComment));
      expect(spans(lines, 1), [('middle', TsqlTokenKind.blockComment)]);
      expect(spans(lines, 2).first, ('end */', TsqlTokenKind.blockComment));
      expect(spans(lines, 2), contains(('FROM', TsqlTokenKind.keyword)));
      expect(spans(lines, 3), [("'a", TsqlTokenKind.string)]);
      expect(spans(lines, 4), [("b'", TsqlTokenKind.string)]);
    });

    testWidgets('the editor controller renders coloured spans', (tester) async {
      final controller = createTsqlEditingController('SELECT 1');
      addTearDown(controller.dispose);
      late TextSpan span;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              span = controller.buildTextSpan(
                context: context,
                index: 0,
                textSpan: const TextSpan(text: 'SELECT 1'),
                style: const TextStyle(),
              );
              return const SizedBox();
            },
          ),
        ),
      );
      final children = span.children!.cast<TextSpan>();
      expect(children.first.text, 'SELECT');
      expect(children.first.style, TsqlPalette.light[TsqlTokenKind.keyword]);
      expect(children.last.text, '1');
    });
  });

  group('editor commands', () {
    late CodeLineEditingController c;
    setUp(() => c = createTsqlEditingController(''));
    tearDown(() => c.dispose());

    test('comment and uncomment the selected lines (undoable)', () {
      c.text = 'SELECT 1\n  FROM t\nWHERE x = 1';
      EditorCommands.select(c, 0, 12); // lines 1-2
      EditorCommands.toggleComment(c, comment: true);
      expect(c.text, '--SELECT 1\n--  FROM t\nWHERE x = 1');
      EditorCommands.toggleComment(c, comment: false);
      expect(c.text, 'SELECT 1\n  FROM t\nWHERE x = 1');
      c.undo();
      expect(c.text, '--SELECT 1\n--  FROM t\nWHERE x = 1');
    });

    test('format the whole document or only the selection', () {
      c.text = 'select a,b from t where a=1';
      EditorCommands.select(c, 0, 0);
      EditorCommands.format(c);
      expect(c.text, isNot('select a,b from t where a=1'));
      expect(c.text, contains('SELECT'));
      expect(c.text, contains('\nFROM'));
      // Only whitespace and keyword case changed.
      String squash(String s) => s.replaceAll(RegExp(r'\s'), '').toLowerCase();
      expect(squash(c.text), squash('select a,b from t where a=1'));

      c.text = 'select 1\nselect a from t';
      EditorCommands.select(c, 9, c.text.length);
      EditorCommands.format(c);
      expect(c.text.startsWith('select 1\n'), isTrue);
      expect(c.text, contains('FROM'));
    });

    test('upper/lower case the selection', () {
      c.text = 'select name from t';
      EditorCommands.select(c, 0, 6);
      EditorCommands.changeCase(c, upper: true);
      expect(c.text, 'SELECT name from t');
      EditorCommands.select(c, 0, c.text.length);
      EditorCommands.changeCase(c, upper: false);
      expect(c.text, 'select name from t');
    });

    test('offsets round-trip and go to line moves the caret', () {
      c.text = 'a\nbb\nccc';
      final pos = EditorCommands.positionOf(c.text, 5);
      expect((pos.index, pos.offset), (2, 0));
      expect(EditorCommands.offsetOf(c, pos), 5);
      EditorCommands.goToLine(c, 2);
      expect(c.selection.extentIndex, 1);
      expect(EditorCommands.caretOffset(c), 2);
    });
  });
}

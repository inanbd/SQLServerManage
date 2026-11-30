import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_manage/src/scripting/generate_scripts_wizard.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';

import 'edit_data_test.dart' show editResponder;
import 'support/fake_session.dart';
import 'support/test_app.dart';

/// Phase 4 screens and dialogs must lay out without overflow on a phone.
void main() {
  testWidgets('edit grid, designer and dialogs fit a phone screen', (
    tester,
  ) async {
    final factory = FakeSessionFactory(responder: editResponder);
    final container = await pumpApp(
      tester,
      factory: factory,
      size: const Size(400, 800),
    );
    final server = await connectDirectly(container, factory);
    final ws = container.read(workspaceProvider.notifier);

    ws.editTopRows(server, database: 'SalesDb', schema: 'dbo', name: 'Customers');
    await settle(tester);
    expect(find.text('Alice'), findsOneWidget);

    ws.designTable(server, database: 'SalesDb', schema: 'dbo', name: 'Customers');
    await settle(tester);
    await tester.tap(find.byKey(const Key('designer.indexes')));
    await settle(tester, frames: 4);
    expect(find.byKey(const Key('designer.keysDialog')), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await settle(tester, frames: 4);

    await tester.tap(find.byKey(const Key('designer.relationships')));
    await settle(tester, frames: 4);
    await tester.tap(find.byKey(const Key('dialog.add')));
    await settle(tester, frames: 4);
    await tester.tap(find.text('Cancel'));
    await settle(tester, frames: 4);

    await tester.tap(find.byKey(const Key('designer.script')));
    await settle(tester, frames: 4);
    await tester.tap(find.text('Close'));
    await settle(tester, frames: 4);

    final context = tester.element(find.byType(Scaffold).first);
    showDialog<void>(
      context: context,
      builder: (_) => GenerateScriptsWizard(server: server, database: 'SalesDb'),
    );
    await settle(tester);
    expect(find.byKey(const Key('gs.dialog')), findsOneWidget);
    await tester.tap(find.byKey(const Key('gs.next')));
    await settle(tester, frames: 4);
    expect(find.byKey(const Key('gs.content')), findsOneWidget);
  });
}

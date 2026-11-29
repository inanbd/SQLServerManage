import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';

import 'support/fake_session.dart';
import 'support/test_app.dart';

void main() {
  testWidgets('desktop layout shows Object Explorer beside the documents', (
    tester,
  ) async {
    await pumpApp(tester, factory: FakeSessionFactory());
    expect(find.text('Object Explorer'), findsOneWidget);
    expect(find.text('No servers connected.'), findsOneWidget);
    expect(find.byTooltip('Object Explorer'), findsNothing);
  });

  testWidgets('phone layout moves Object Explorer into a drawer and fits', (
    tester,
  ) async {
    final factory = FakeSessionFactory();
    final container = await pumpApp(
      tester,
      factory: factory,
      size: const Size(390, 844),
    );
    final server = await connectDirectly(container, factory);
    container.read(workspaceProvider.notifier).newQuery(server);
    await settle(tester);

    expect(find.text('Object Explorer'), findsNothing);
    await tester.tap(find.byTooltip('Object Explorer'));
    await settle(tester);
    expect(find.text('Object Explorer'), findsOneWidget);
    expect(find.text('Databases'), findsOneWidget);
  });
}

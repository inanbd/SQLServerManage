import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlserver_admin/sqlserver_admin.dart';
import 'package:sqlserver_manage/src/admin/activity_monitor.dart';
import 'package:sqlserver_manage/src/admin/agent_ui.dart';
import 'package:sqlserver_manage/src/admin/backup_dialog.dart';
import 'package:sqlserver_manage/src/admin/query_store_ui.dart';
import 'package:sqlserver_manage/src/admin/security_dialogs.dart';
import 'package:sqlserver_manage/src/admin/xevents_ui.dart';
import 'package:sqlserver_manage/src/shell/main_window.dart';
import 'package:sqlserver_manage/src/workspace/workspace.dart';

import 'support/fake_admin.dart';
import 'support/fake_session.dart';
import 'support/test_app.dart';

/// Phase 5 documents and dialogs must lay out without overflow on a phone.
void main() {
  testWidgets('admin documents and dialogs fit a phone screen', (tester) async {
    final factory = FakeSessionFactory();
    final admin = FakeAdminService()
      ..jobs = const [AgentJob(name: 'Nightly backup')]
      ..top = [
        QueryStoreQuery(
          queryId: 1,
          text: 'SELECT 1',
          objectName: null,
          executions: 1,
          value: 3,
          planCount: 1,
          lastExecution: DateTime.utc(2026, 11, 30),
        ),
      ];
    admin.sampler.processes = const [
      ProcessInfo(sessionId: 52, isUserProcess: true, login: 'sa'),
    ];
    final container = await pumpApp(
      tester,
      factory: factory,
      admin: admin,
      size: const Size(400, 800),
    );
    final server = await connectDirectly(container, factory);
    await settle(tester);
    final ref = _ref(tester);

    final am = openActivityMonitor(ref, server);
    await settle(tester);
    expect(find.byKey(const Key('am.chart.cpu')), findsOneWidget);
    openJobActivityMonitor(ref, server);
    await settle(tester);
    expect(find.text('Nightly backup'), findsOneWidget);
    openQueryStoreReport(ref, server, 'SalesDb', QueryStoreReportKind.top);
    await settle(tester);
    expect(find.byKey(const Key('bar.0')), findsOneWidget);
    final live = openXeLiveData(ref, server, 'system_health');
    await settle(tester);
    expect(find.byKey(const Key('xe.live.grid')), findsOneWidget);

    final context = tester.element(find.byType(Scaffold).first);
    Future<void> dialog(Future<void> Function() open, Key key) async {
      open();
      await settle(tester);
      expect(find.byKey(key), findsOneWidget);
      // Every page lays out.
      for (final page
          in find
              .byWidgetPredicate(
                (w) =>
                    w.key is ValueKey<String> &&
                    (w.key! as ValueKey<String>).value.startsWith(
                      'admin.page.',
                    ),
              )
              .evaluate()
              .toList()) {
        await tester.ensureVisible(find.byKey(page.widget.key!));
        await tester.pump();
        await tester.tap(find.byKey(page.widget.key!));
        await settle(tester, frames: 4);
      }
      await tester.tap(find.byKey(const Key('admin.cancel')));
      await settle(tester, frames: 4);
    }

    await dialog(
      () => showBackupDialog(context, ref, server, 'SalesDb'),
      const Key('backup.dialog'),
    );
    await dialog(
      () => showLoginDialog(context, ref, server, loginName: 'sa'),
      const Key('login.dialog'),
    );
    await dialog(
      () =>
          showUserDialog(context, ref, server, 'SalesDb', userName: 'app_user'),
      const Key('user.dialog'),
    );
    await dialog(
      () => showJobDialog(context, ref, server),
      const Key('job.dialog'),
    );
    await dialog(
      () => showNewXeSessionDialog(context, ref, server),
      const Key('xe.dialog'),
    );
    await dialog(
      () => showQueryStoreProperties(context, ref, server, 'SalesDb'),
      const Key('qs.properties'),
    );

    final ws = container.read(workspaceProvider.notifier);
    ws.closeTab(am.id);
    ws.closeTab(live.id);
    await settle(tester, frames: 4);
  });
}

/// The main window's element doubles as a [WidgetRef].
WidgetRef _ref(WidgetTester tester) =>
    tester.element(find.byType(MainWindow)) as WidgetRef;

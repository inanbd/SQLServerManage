import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/split_view.dart';
import 'commands.dart';
import 'document_tabs.dart';
import 'main_toolbar.dart';
import 'sidebar.dart';
import 'status_bar.dart';

/// The application window: toolbar, Object Explorer, documents, status bar.
///
/// At widths below [compactBreakpoint] the Object Explorer moves into a
/// drawer so the query window gets the whole screen (phones, small tablets).
class MainWindow extends ConsumerStatefulWidget {
  const MainWindow({super.key});

  static const double compactBreakpoint = 840;

  @override
  ConsumerState<MainWindow> createState() => _MainWindowState();
}

class _MainWindowState extends ConsumerState<MainWindow> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  Map<ShortcutActivator, VoidCallback> get _shortcuts => {
    const SingleActivator(LogicalKeyboardKey.f5): () => executeCommand(ref),
    const SingleActivator(LogicalKeyboardKey.enter, control: true): () =>
        executeCommand(ref),
    const SingleActivator(LogicalKeyboardKey.enter, meta: true): () =>
        executeCommand(ref),
    const SingleActivator(LogicalKeyboardKey.keyE, control: true): () =>
        executeCommand(ref),
    const SingleActivator(LogicalKeyboardKey.pause, alt: true): () =>
        cancelCommand(ref),
    const SingleActivator(LogicalKeyboardKey.keyN, control: true): () =>
        newQueryCommand(context, ref),
    const SingleActivator(LogicalKeyboardKey.keyN, meta: true): () =>
        newQueryCommand(context, ref),
  };

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < MainWindow.compactBreakpoint;
        final body = compact
            ? const DocumentArea()
            : const SplitView(
                axis: Axis.horizontal,
                initialFirstSize: 300,
                minFirst: 180,
                minSecond: 320,
                first: Sidebar(),
                second: DocumentArea(),
              );

        return CallbackShortcuts(
          bindings: _shortcuts,
          child: Focus(
            autofocus: true,
            child: Scaffold(
              key: _scaffoldKey,
              drawer: compact
                  ? Drawer(
                      width: (constraints.maxWidth * 0.85).clamp(260.0, 380.0),
                      child: SafeArea(
                        child: Sidebar(
                          onCommandRun: () =>
                              _scaffoldKey.currentState?.closeDrawer(),
                        ),
                      ),
                    )
                  : null,
              body: SafeArea(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    MainToolbar(
                      onOpenExplorer: compact
                          ? () => _scaffoldKey.currentState?.openDrawer()
                          : null,
                    ),
                    const Divider(),
                    Expanded(child: body),
                    const StatusBar(),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

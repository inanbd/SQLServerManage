import 'dart:ui' show AppExitResponse;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/split_view.dart';
import '../workspace/workspace.dart';
import 'app_commands.dart';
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
  late final AppLifecycleListener _lifecycle;

  /// Pending SSMS chord (Ctrl+K, ...) and when it was handled, so the
  /// chord's second key does not also fire its single-key shortcut.
  DateTime? _chordStarted;
  DateTime? _chordHandled;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    _lifecycle = AppLifecycleListener(onExitRequested: _onExitRequested);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _lifecycle.dispose();
    super.dispose();
  }

  Future<AppExitResponse> _onExitRequested() async {
    if (!mounted) return AppExitResponse.exit;
    final ok = await confirmExitCommand(context, ref);
    return ok ? AppExitResponse.exit : AppExitResponse.cancel;
  }

  bool get _editorFocused =>
      FocusManager.instance.primaryFocus?.debugLabel == 'SqlEditor';

  /// Ctrl+K chords: Ctrl+K,C comment, Ctrl+K,U uncomment, Ctrl+K,D format.
  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final keys = HardwareKeyboard.instance;
    final primary = keys.isControlPressed || keys.isMetaPressed;
    final key = event.logicalKey;
    final started = _chordStarted;
    if (started != null) {
      _chordStarted = null;
      if (DateTime.now().difference(started) < const Duration(seconds: 3) &&
          primary) {
        void Function()? action = switch (key) {
          LogicalKeyboardKey.keyC => () => commentCommand(ref, comment: true),
          LogicalKeyboardKey.keyU => () => commentCommand(ref, comment: false),
          LogicalKeyboardKey.keyD => () => formatCommand(ref),
          _ => null,
        };
        if (action != null) {
          _chordHandled = DateTime.now();
          action();
          return true;
        }
      }
    }
    if (primary &&
        !keys.isShiftPressed &&
        !keys.isAltPressed &&
        key == LogicalKeyboardKey.keyK &&
        _editorFocused &&
        ref.read(workspaceProvider).activeTab != null) {
      _chordStarted = DateTime.now();
      return true;
    }
    return false;
  }

  bool get _justHandledChord {
    final t = _chordHandled;
    return t != null &&
        DateTime.now().difference(t) < const Duration(milliseconds: 500);
  }

  Map<ShortcutActivator, VoidCallback> get _shortcuts {
    final bindings = <ShortcutActivator, VoidCallback>{};
    final seen = <String>{};
    void bind(SingleActivator a, AppCommand command) {
      final id =
          '${a.trigger.keyId}/${a.control}/${a.meta}/${a.shift}/${a.alt}';
      if (!seen.add(id)) return;
      bindings[a] = () {
        if (_justHandledChord) return;
        final active = ref.read(workspaceProvider).activeTab;
        if (commandEnabled(command, active)) command.run(context, ref);
      };
    }

    for (final command in allAppCommands) {
      for (final a in command.shortcuts) {
        bind(a, command);
        // Cmd on macOS for the Ctrl shortcuts.
        if (a.control && !a.meta) {
          bind(
            SingleActivator(a.trigger, meta: true, shift: a.shift, alt: a.alt),
            command,
          );
        }
      }
    }
    return bindings;
  }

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

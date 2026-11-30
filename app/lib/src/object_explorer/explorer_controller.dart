import 'package:flutter/foundation.dart';

import '../data/database_session.dart';
import '../workspace/connected_server.dart';
import 'explorer_loader.dart';
import 'explorer_node.dart';

/// Tree state for one server in the Object Explorer: expansion, lazy
/// loading, selection and refresh.
class ExplorerController extends ChangeNotifier {
  ExplorerController(this.server)
    : root = ExplorerNode(
        id: 'server:${server.id}',
        kind: ExplorerNodeKind.server,
        label: '',
      ) {
    root.expanded = true;
    _load(root);
  }

  final ConnectedServer server;
  final ExplorerNode root;
  ExplorerNode? selected;
  bool _disposed = false;

  late final ExplorerLoader _loader = ExplorerLoader(server.explorerSession);

  /// Server features the tree was built for.
  Future<ExplorerFeatures> get features => _loader.features;

  /// The detected features, or defaults (everything shown) until known.
  ExplorerFeatures get loadedFeatures =>
      _loader.loadedFeatures ?? const ExplorerFeatures();

  /// Nodes currently visible, depth-first, with their depth.
  List<(ExplorerNode, int)> get visibleNodes {
    final out = <(ExplorerNode, int)>[];
    void walk(ExplorerNode node, int depth) {
      out.add((node, depth));
      if (!node.expanded) return;
      for (final child in node.children ?? const <ExplorerNode>[]) {
        walk(child, depth + 1);
      }
    }

    walk(root, 0);
    return out;
  }

  void select(ExplorerNode node) {
    selected = node;
    _notify();
  }

  Future<void> toggle(ExplorerNode node) async {
    if (!node.kind.isExpandable) return;
    node.expanded = !node.expanded;
    _notify();
    if (node.expanded && node.children == null) await _load(node);
  }

  Future<void> expand(ExplorerNode node) async {
    if (!node.kind.isExpandable || node.expanded) return;
    await toggle(node);
  }

  /// Reloads [node]'s children (or the whole tree for the server node).
  Future<void> refresh([ExplorerNode? node]) async {
    final target = node ?? root;
    if (!target.kind.isExpandable) return;
    target.children = null;
    target.expanded = true;
    await _load(target);
  }

  /// Reloads every loaded node matching [test] (e.g. a database's Tables
  /// folder after a table was created or renamed).
  Future<void> refreshWhere(bool Function(ExplorerNode node) test) async {
    final matches = <ExplorerNode>[];
    void walk(ExplorerNode n) {
      if (test(n) && n.children != null) matches.add(n);
      for (final c in n.children ?? const <ExplorerNode>[]) {
        walk(c);
      }
    }

    walk(root);
    for (final m in matches) {
      await refresh(m);
    }
  }

  /// The node whose children include [node].
  ExplorerNode? parentOf(ExplorerNode node) {
    ExplorerNode? found;
    void walk(ExplorerNode n) {
      if (found != null) return;
      for (final c in n.children ?? const <ExplorerNode>[]) {
        if (identical(c, node)) {
          found = n;
          return;
        }
        walk(c);
      }
    }

    walk(root);
    return found;
  }

  Future<void> _load(ExplorerNode node) async {
    node.loading = true;
    _notify();
    try {
      node.children = await _loader.loadChildren(node);
    } catch (e) {
      node.children = [
        ExplorerNode(
          id: '${node.id}/error',
          kind: ExplorerNodeKind.message,
          label: 'Failed to retrieve data: ${describeError(e)}',
          isError: true,
        ),
      ];
    } finally {
      node.loading = false;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

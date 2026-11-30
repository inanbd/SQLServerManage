import 'dart:math' as math;
import 'dart:ui';

import 'package:tsql_language/tsql_language.dart';

/// Positions of a statement's operators, SSMS-style: the root on the left,
/// data flowing right-to-left, each parent on the same row as its first
/// child and further children below.
class PlanLayout {
  PlanLayout._(this.boxes, this.edges, this.size);

  static const nodeWidth = 168.0;
  static const nodeHeight = 104.0;
  static const gapX = 64.0;
  static const gapY = 22.0;

  /// Node id → box. The statement node (if any) uses id -1.
  final Map<int, Rect> boxes;
  final List<PlanEdge> edges;
  final Size size;

  /// Lays out [root] after a statement node (the SELECT/INSERT box SSMS
  /// shows at the far left).
  factory PlanLayout.of(PlanNode root, {bool statementNode = true}) {
    final boxes = <int, Rect>{};
    final edges = <PlanEdge>[];
    var nextRow = 0;
    var maxDepth = 0;

    double place(PlanNode node, int depth) {
      maxDepth = math.max(maxDepth, depth);
      double y;
      if (node.children.isEmpty) {
        y = nextRow++ * (nodeHeight + gapY);
      } else {
        y = place(node.children.first, depth + 1);
        for (final c in node.children.skip(1)) {
          place(c, depth + 1);
        }
      }
      boxes[node.id] = Rect.fromLTWH(
        depth * (nodeWidth + gapX),
        y,
        nodeWidth,
        nodeHeight,
      );
      for (final c in node.children) {
        edges.add(PlanEdge(node.id, c.id, c.flowRows));
      }
      return y;
    }

    final firstDepth = statementNode ? 1 : 0;
    place(root, firstDepth);
    if (statementNode) {
      boxes[-1] = Rect.fromLTWH(0, 0, nodeWidth, nodeHeight);
      edges.add(PlanEdge(-1, root.id, root.flowRows));
    }
    final width = (maxDepth + 1) * (nodeWidth + gapX) - gapX;
    final height = math.max(1, nextRow) * (nodeHeight + gapY) - gapY;
    return PlanLayout._(boxes, edges, Size(width, height));
  }
}

/// Data flowing from [child] into [parent].
class PlanEdge {
  const PlanEdge(this.parent, this.child, this.rows);

  final int parent;
  final int child;
  final double rows;

  /// Line thickness: logarithmic in the number of rows, 1-12 px.
  double get thickness =>
      (1 + math.log(rows.clamp(1, double.infinity)) / math.ln10 * 1.6).clamp(
        1.0,
        12.0,
      );
}

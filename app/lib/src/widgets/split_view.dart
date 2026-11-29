import 'package:material_ui/material_ui.dart';

/// Two panes separated by a draggable divider.
///
/// The first pane's size is kept in pixels (like SSMS's Object Explorer
/// width) when [firstFraction] is null, otherwise as a fraction of the
/// available space (like the editor/results split).
class SplitView extends StatefulWidget {
  const SplitView({
    super.key,
    required this.axis,
    required this.first,
    required this.second,
    this.initialFirstSize = 280,
    this.firstFraction,
    this.minFirst = 120,
    this.minSecond = 120,
  });

  final Axis axis;
  final Widget first;
  final Widget second;
  final double initialFirstSize;

  /// When set, the split is proportional (0-1).
  final double? firstFraction;
  final double minFirst;
  final double minSecond;

  @override
  State<SplitView> createState() => _SplitViewState();
}

class _SplitViewState extends State<SplitView> {
  static const double _handle = 6;
  late double _firstSize = widget.initialFirstSize;
  late double? _fraction = widget.firstFraction;

  @override
  Widget build(BuildContext context) {
    final horizontal = widget.axis == Axis.horizontal;
    return LayoutBuilder(
      builder: (context, constraints) {
        final total = horizontal ? constraints.maxWidth : constraints.maxHeight;
        final available = (total - _handle).clamp(0.0, double.infinity);
        final maxFirst = (available - widget.minSecond).clamp(0.0, available);
        final minFirst = widget.minFirst.clamp(0.0, maxFirst);
        final desired = _fraction != null ? available * _fraction! : _firstSize;
        final first = desired.clamp(minFirst, maxFirst);

        void onDrag(double delta) {
          setState(() {
            final next = (first + delta).clamp(minFirst, maxFirst);
            if (_fraction != null && available > 0) {
              _fraction = next / available;
            } else {
              _firstSize = next;
            }
          });
        }

        final scheme = Theme.of(context).colorScheme;
        final handle = MouseRegion(
          cursor: horizontal
              ? SystemMouseCursors.resizeColumn
              : SystemMouseCursors.resizeRow,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragUpdate: horizontal
                ? (d) => onDrag(d.delta.dx)
                : null,
            onVerticalDragUpdate: horizontal ? null : (d) => onDrag(d.delta.dy),
            child: SizedBox(
              width: horizontal ? _handle : null,
              height: horizontal ? null : _handle,
              child: Center(
                child: Container(
                  width: horizontal ? 1 : null,
                  height: horizontal ? null : 1,
                  color: scheme.outlineVariant,
                ),
              ),
            ),
          ),
        );

        final children = <Widget>[
          SizedBox(
            width: horizontal ? first : null,
            height: horizontal ? null : first,
            child: widget.first,
          ),
          handle,
          Expanded(child: widget.second),
        ];
        return horizontal
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              );
      },
    );
  }
}

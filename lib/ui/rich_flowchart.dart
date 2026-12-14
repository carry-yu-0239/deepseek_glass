import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../content/rich_flowchart.dart';
export '../content/rich_flowchart.dart';

/// The canvas has no scripts, images or interactive links. Panning and zooming
/// are native gestures and only affect this preview.
class MermaidFlowchart extends StatefulWidget {
  const MermaidFlowchart({
    super.key,
    required this.source,
    required this.scheme,
    required this.fallback,
    this.maxHeight = 350,
  });

  final String source;
  final prism.ColorScheme scheme;
  final Widget fallback;
  final double maxHeight;

  @override
  State<MermaidFlowchart> createState() => _MermaidFlowchartState();
}

class _MermaidFlowchartState extends State<MermaidFlowchart> {
  Flowchart? _graph;
  FlowchartLayout? _positions;

  void _parse() {
    _graph = parseMermaidFlowchart(widget.source);
    _positions = _graph == null ? null : layoutFlowchart(_graph!);
  }

  @override
  void initState() {
    super.initState();
    _parse();
  }

  @override
  void didUpdateWidget(MermaidFlowchart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.source != oldWidget.source) _parse();
  }

  @override
  Widget build(BuildContext context) {
    final graph = _graph;
    final positions = _positions;
    if (graph == null || positions == null) return widget.fallback;
    final scheme = widget.scheme;
    final caption = prism.AppTextStyle.caption1
        .of(context, emphasized: true)
        .copyWith(color: scheme.onSurface);
    return SizedBox(
      height: positions.size.height.clamp(110.0, widget.maxHeight),
      child: InteractiveViewer(
        key: const ValueKey('mermaid-flowchart'),
        minScale: 0.75,
        maxScale: 6.0,
        child: FittedBox(
          fit: BoxFit.contain,
          child: SizedBox.fromSize(
            size: positions.size,
            child: CustomPaint(
              painter: _Painter(
                graph,
                positions,
                scheme,
                Directionality.of(context),
              ),
              child: Stack(
                children: [
                  for (final node in graph.nodes)
                    Positioned.fromRect(
                      rect: positions.boxes[node.id]!,
                      child: Semantics(
                        label: node.label,
                        excludeSemantics: true,
                        child: Center(
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: node.shape == FlowNodeShape.decision
                                  ? 21
                                  : 11,
                            ),
                            child: Text(
                              node.label,
                              textAlign: TextAlign.center,
                              style: caption,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Painter extends CustomPainter {
  const _Painter(this.graph, this.layout, this.scheme, this.direction);
  final Flowchart graph;
  final FlowchartLayout layout;
  final prism.ColorScheme scheme;
  final TextDirection direction;

  void _arrow(Canvas canvas, Offset tip, Offset start, Paint paint) {
    final v = tip - start;
    if (v.distance < 0.001) return;
    final u = v / v.distance;
    final normal = Offset(-u.dy, u.dx);
    final base = tip - u * 8;
    final path = Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo((base + normal * 4).dx, (base + normal * 4).dy)
      ..lineTo((base - normal * 4).dx, (base - normal * 4).dy)
      ..close();
    canvas.drawPath(path, Paint()..color = paint.color);
  }

  @override
  void paint(Canvas canvas, Size size) {
    for (final edge in graph.edges) {
      final paint = Paint()
        ..color = scheme.primary.withValues(alpha: .72)
        ..strokeWidth = edge.bold ? 2.5 : 1.45
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;
      final (start, first, tangent, end) = flowchartCurve(layout, edge);
      final path = Path()
        ..moveTo(start.dx, start.dy)
        ..cubicTo(first.dx, first.dy, tangent.dx, tangent.dy, end.dx, end.dy);
      if (edge.dotted) {
        for (final metric in path.computeMetrics()) {
          for (double pos = 0; pos < metric.length; pos += 7) {
            canvas.drawPath(
              metric.extractPath(pos, math.min(pos + 3, metric.length)),
              paint,
            );
          }
        }
      } else {
        canvas.drawPath(path, paint);
      }
      if (edge.arrow) _arrow(canvas, end, tangent, paint);
      if (edge.reverseArrow) {
        final metric = path.computeMetrics().firstOrNull;
        final next = metric
            ?.getTangentForOffset(math.min(5, metric.length))
            ?.position;
        if (next != null) _arrow(canvas, start, next, paint);
      }
      if (edge.label.isNotEmpty) {
        final center = Offset.lerp(start, end, .5)!;
        final label = TextPainter(
          text: TextSpan(
            text: edge.label,
            style: TextStyle(color: scheme.onSurface, fontSize: 9),
          ),
          textDirection: direction,
          maxLines: 1,
          ellipsis: '…',
        )..layout(maxWidth: 82);
        final topLeft = center - Offset(label.width / 2, label.height / 2);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            (topLeft & label.size).inflate(2),
            const Radius.circular(4),
          ),
          Paint()..color = scheme.surfaceContainerHigh,
        );
        label.paint(canvas, topLeft);
        label.dispose();
      }
    }
    for (final node in graph.nodes) {
      final rect = layout.boxes[node.id]!;
      final shape = node.shape;
      final path = Path();
      if (shape == FlowNodeShape.decision) {
        path
          ..moveTo(rect.center.dx, rect.top)
          ..lineTo(rect.right, rect.center.dy)
          ..lineTo(rect.center.dx, rect.bottom)
          ..lineTo(rect.left, rect.center.dy)
          ..close();
      } else if (shape == FlowNodeShape.circle) {
        path.addOval(rect);
      } else {
        final radius = switch (shape) {
          FlowNodeShape.stadium => 30.0,
          FlowNodeShape.round => 17.0,
          FlowNodeShape.database => 13.0,
          _ => 8.0,
        };
        path.addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
      }
      canvas.drawPath(path, Paint()..color = scheme.surfaceContainerHigh);
      canvas.drawPath(
        path,
        Paint()..color = scheme.primary.withValues(alpha: .10),
      );
      final stroke = Paint()
        ..color = scheme.primary.withValues(alpha: .62)
        ..strokeWidth = 1.1
        ..style = PaintingStyle.stroke;
      canvas.drawPath(path, stroke);
      if (shape == FlowNodeShape.process) {
        canvas.drawLine(
          rect.topLeft.translate(8, 1),
          rect.bottomLeft.translate(8, -1),
          stroke,
        );
        canvas.drawLine(
          rect.topRight.translate(-8, 1),
          rect.bottomRight.translate(-8, -1),
          stroke,
        );
      } else if (shape == FlowNodeShape.database) {
        final top = Rect.fromLTWH(rect.left, rect.top, rect.width, 15);
        canvas.drawArc(top, 0, math.pi, false, stroke);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _Painter oldDelegate) =>
      oldDelegate.graph != graph ||
      oldDelegate.layout != layout ||
      oldDelegate.scheme != scheme ||
      oldDelegate.direction != direction;
}

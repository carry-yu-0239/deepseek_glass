import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Rect, Size, Offset;

enum FlowNodeShape { box, round, stadium, decision, circle, database, process }

class FlowNode {
  const FlowNode(this.id, this.label, this.shape);
  final String id, label;
  final FlowNodeShape shape;
}

class FlowEdge {
  const FlowEdge(
    this.from,
    this.to,
    this.label, {
    required this.arrow,
    required this.reverseArrow,
    required this.dotted,
    required this.bold,
  });

  final String from, to, label;
  final bool arrow, reverseArrow, dotted, bold;
}

class Flowchart {
  const Flowchart(this.direction, this.nodes, this.edges);
  final String direction;
  final List<FlowNode> nodes;
  final List<FlowEdge> edges;
}

String _text(String raw) {
  var value = raw.trim().replaceAll(
    RegExp(r'<br\s*/?>', caseSensitive: false),
    '\n',
  );
  if (value.length > 1 && value.startsWith('"') && value.endsWith('"')) {
    value = value.substring(1, value.length - 1);
  }
  return value
      .replaceAll('&quot;', '"')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&');
}

final _idPattern = RegExp(
  r'[A-Za-z0-9_\u00C0-\uFFEF]+(?:-[A-Za-z0-9_\u00C0-\uFFEF]+)*',
);
final _headingPattern = RegExp(
  r'^(?:flowchart|graph)\s*(TD|TB|BT|LR|RL)?(?:\s|$)',
  caseSensitive: false,
);
final _edgePattern = RegExp(r'^<?(?:-{2,}|={2,}|-\.+-)(?:>|o|x)?');
final _labeledEdgePattern = RegExp(r'^--\s+(.+?)\s+(--+>)');
final _labelStylePattern = RegExp(r'^:::[A-Za-z0-9_-]+');
final _ignoredStatement = RegExp(
  r'^(?:classDef|class|style|linkStyle|click|direction)(?:\s|$)',
);

const _shapes = <(String, String, FlowNodeShape)>[
  ('((', '))', FlowNodeShape.circle),
  ('([', '])', FlowNodeShape.stadium),
  ('[(', ')]', FlowNodeShape.database),
  ('[[', ']]', FlowNodeShape.process),
  ('{{', '}}', FlowNodeShape.decision),
  ('{', '}', FlowNodeShape.decision),
  ('[', ']', FlowNodeShape.box),
  ('(', ')', FlowNodeShape.round),
];

/// Parse bounded, standard Mermaid flowchart directives and connections. All
/// labels are inert text; directives that could execute actions are ignored.
Flowchart? parseMermaidFlowchart(String source) {
  if (source.length > 24000) return null;
  final lines = <String>[];
  final line = StringBuffer();
  final nesting = <String>[];
  bool quoted = false;
  const closers = {'[': ']', '(': ')', '{': '}'};
  for (int i = 0; i < source.length; i++) {
    final char = source[i];
    if (char == '\\' && quoted && i + 1 < source.length) {
      line.write(source[++i]);
      continue;
    }
    if (char == '"') {
      quoted = !quoted;
    } else if (!quoted) {
      if (char == '%' &&
          i + 1 < source.length &&
          source[i + 1] == '%' &&
          nesting.isEmpty) {
        while (i < source.length && source[i] != '\n') {
          i++;
        }
        lines.add(line.toString());
        line.clear();
        continue;
      }
      if (closers.containsKey(char)) {
        nesting.add(closers[char]!);
      } else if (nesting.isNotEmpty && nesting.last == char) {
        nesting.removeLast();
      }
      if ((char == ';' || char == '\n' || char == '\r') && nesting.isEmpty) {
        lines.add(line.toString());
        line.clear();
        continue;
      }
    }
    line.write(char);
  }
  if (line.isNotEmpty) lines.add(line.toString());

  final statements = lines
      .map((value) => value.trim())
      .where((value) => value.isNotEmpty)
      .toList();
  if (statements.isEmpty) return null;
  final header = _headingPattern.firstMatch(statements.first);
  if (header == null) return null;
  final direction = (header[1] ?? 'TD').toUpperCase();
  statements.first = statements.first.substring(header.end).trim();
  final nodes = <String, FlowNode>{};
  final edges = <FlowEdge>[];

  for (final statement in statements) {
    if (statement.isEmpty || _ignoredStatement.hasMatch(statement)) continue;
    if (statement.startsWith('subgraph ') || statement == 'end') continue;
    int position = 0;
    void whitespace() {
      while (position < statement.length &&
          statement[position].trim().isEmpty) {
        position++;
      }
    }

    FlowNode? node() {
      whitespace();
      final id = _idPattern.matchAsPrefix(statement, position)?.group(0);
      if (id == null) return null;
      position += id.length;
      whitespace();
      String? label;
      var nodeShape = FlowNodeShape.box;
      for (final (open, close, shape) in _shapes) {
        if (!statement.startsWith(open, position)) continue;
        final start = position + open.length;
        var ending = start;
        var insideQuotes = false;
        var nested = 0;
        for (; ending < statement.length; ending++) {
          final char = statement[ending];
          if (char == '\\' && insideQuotes && ending + 1 < statement.length) {
            ending++;
          } else if (char == '"') {
            insideQuotes = !insideQuotes;
          } else if (!insideQuotes) {
            if (nested == 0 && statement.startsWith(close, ending)) break;
            if (statement.startsWith(open, ending)) nested++;
            if (nested > 0 && statement.startsWith(close, ending)) nested--;
          }
        }
        if (ending == statement.length) return null;
        label = _text(statement.substring(start, ending));
        nodeShape = shape;
        position = ending + close.length;
        break;
      }
      whitespace();
      final style = _labelStylePattern.matchAsPrefix(statement, position);
      if (style != null) position = style.end;
      if (!nodes.containsKey(id) || label != null) {
        nodes[id] = FlowNode(id, label ?? id, nodeShape);
      }
      return nodes[id];
    }

    final first = node();
    if (first == null) continue;
    var left = <FlowNode>[first];
    while (position < statement.length) {
      whitespace();
      if (position >= statement.length) break;
      if (statement[position] == '&') {
        position++;
        final parallel = node();
        if (parallel == null) break;
        left.add(parallel);
        continue;
      }

      final tail = statement.substring(position);
      final tagged = _labeledEdgePattern.firstMatch(tail);
      final ordinary = _edgePattern.firstMatch(tail);
      if (tagged == null && ordinary == null) break;
      final marker = tagged?[2] ?? ordinary![0]!;
      var label = tagged?[1] ?? '';
      position += tagged?.end ?? ordinary!.end;
      whitespace();
      if (position < statement.length && statement[position] == '|') {
        final close = statement.indexOf('|', position + 1);
        if (close < 0) break;
        label = statement.substring(position + 1, close);
        position = close + 1;
      }
      final firstRight = node();
      if (firstRight == null) break;
      final right = <FlowNode>[firstRight];
      whitespace();
      while (position < statement.length && statement[position] == '&') {
        position++;
        final parallel = node();
        if (parallel == null) break;
        right.add(parallel);
        whitespace();
      }
      for (final start in left) {
        for (final end in right) {
          if (edges.length >= 140) return null;
          edges.add(
            FlowEdge(
              start.id,
              end.id,
              _text(label),
              arrow: marker.endsWith('>'),
              reverseArrow: marker.startsWith('<'),
              dotted: marker.contains('.'),
              bold: marker.contains('='),
            ),
          );
        }
      }
      left = right;
    }
    if (nodes.length > 64) return null;
  }

  if (nodes.isEmpty) return null;
  return Flowchart(direction, nodes.values.toList(), edges);
}

class FlowchartLayout {
  const FlowchartLayout(this.boxes, this.size, this.horizontal);
  final Map<String, Rect> boxes;
  final Size size;
  final bool horizontal;
}

FlowchartLayout layoutFlowchart(Flowchart graph) {
  final nodes = graph.nodes;
  final outgoing = <String, List<String>>{
    for (final node in nodes) node.id: [],
  };
  final incoming = <String, int>{for (final node in nodes) node.id: 0};
  for (final edge in graph.edges) {
    outgoing[edge.from]!.add(edge.to);
    incoming[edge.to] = incoming[edge.to]! + 1;
  }
  final ranks = <String, int>{};
  final visited = <String>{};
  // Start components with zero indegree and then break residual cycles in
  // original declaration order for predictable, finite placement.
  final queue = <String>[
    for (final node in nodes)
      if (incoming[node.id] == 0) node.id,
  ];
  var next = 0;
  while (visited.length < nodes.length) {
    if (next >= queue.length) {
      queue.add(nodes.firstWhere((node) => !visited.contains(node.id)).id);
    }
    final id = queue[next++];
    if (!visited.add(id)) continue;
    final rank = ranks[id] ?? 0;
    ranks[id] = rank;
    for (final target in outgoing[id]!) {
      if (visited.contains(target)) continue;
      ranks[target] = math.max(rank + 1, ranks[target] ?? 0);
      incoming[target] = incoming[target]! - 1;
      if (incoming[target] == 0) queue.add(target);
    }
  }
  final groups = <int, List<String>>{};
  for (final node in nodes) {
    (groups[ranks[node.id]!] ??= []).add(node.id);
  }
  final maxRank = groups.keys.reduce(math.max);
  final widest = groups.values.map((ids) => ids.length).reduce(math.max);
  final horizontal = graph.direction == 'LR' || graph.direction == 'RL';
  final reverse = graph.direction == 'RL' || graph.direction == 'BT';
  const width = 116.0, height = 60.0, inset = 22.0;
  final mainStep = horizontal ? 162.0 : 110.0;
  final laneStep = horizontal ? 86.0 : 146.0;
  final length = mainStep * maxRank + (horizontal ? width : height) + 2 * inset;
  final breadth =
      laneStep * (widest - 1) + (horizontal ? height : width) + 2 * inset;
  final boxes = <String, Rect>{};
  for (final entry in groups.entries) {
    final rank = reverse ? maxRank - entry.key : entry.key;
    final main = inset + rank * mainStep;
    final balanced = (widest - entry.value.length) * laneStep / 2;
    for (final (lane, id) in entry.value.indexed) {
      final cross = inset + balanced + lane * laneStep;
      boxes[id] = Rect.fromLTWH(
        horizontal ? main : cross,
        horizontal ? cross : main,
        width,
        height,
      );
    }
  }
  return FlowchartLayout(
    boxes,
    horizontal ? Size(length, breadth) : Size(breadth, length),
    horizontal,
  );
}

(Offset start, Offset first, Offset second, Offset end) flowchartCurve(
  FlowchartLayout layout,
  FlowEdge edge,
) {
  final a = layout.boxes[edge.from]!, b = layout.boxes[edge.to]!;
  if (edge.from == edge.to) {
    final start = a.centerRight.translate(0, -10);
    final end = a.centerRight.translate(0, 10);
    return (start, start.translate(28, -20), end.translate(28, 20), end);
  }
  if (layout.horizontal) {
    final advances = (b.center.dx - a.center.dx).abs() > 1
        ? b.center.dx > a.center.dx
        : b.center.dy > a.center.dy;
    final same = (a.center.dx - b.center.dx).abs() < 1;
    final start = same || advances ? a.centerRight : a.centerLeft;
    final end = !same && advances ? b.centerLeft : b.centerRight;
    final middle = same ? a.right + 24 : (start.dx + end.dx) / 2;
    return (start, Offset(middle, start.dy), Offset(middle, end.dy), end);
  }
  final advances = (b.center.dy - a.center.dy).abs() > 1
      ? b.center.dy > a.center.dy
      : b.center.dx > a.center.dx;
  final same = (a.center.dy - b.center.dy).abs() < 1;
  final start = same || advances ? a.bottomCenter : a.topCenter;
  final end = !same && advances ? b.topCenter : b.bottomCenter;
  final middle = same ? a.bottom + 23 : (start.dy + end.dy) / 2;
  return (start, Offset(start.dx, middle), Offset(end.dx, middle), end);
}

String? mermaidFlowchartSvg(String input) {
  final graph = parseMermaidFlowchart(input);
  if (graph == null) return null;
  final layout = layoutFlowchart(graph);
  String xy(Offset p) => '${p.dx} ${p.dy}';
  String safe(String value) => const HtmlEscape().convert(
    String.fromCharCodes(
      value.runes
          .where(
            (c) => c == 10 || c == 9 || c >= 32 && c != 0xfffe && c != 0xffff,
          )
          .take(512),
    ),
  );
  final out = StringBuffer()
    ..write(
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="-12 -12 ${layout.size.width + 24} ${layout.size.height + 24}" role="img">',
    )
    ..write(
      '<title>Flowchart</title><defs><marker id="arrow" markerWidth="8" markerHeight="7" refX="7" refY="3.5" orient="auto-start-reverse"><path d="M0 0 L7 3.5 L0 7 Z" fill="#52647a"/></marker></defs>',
    )
    ..write(
      '<rect x="-12" y="-12" width="${layout.size.width + 24}" height="${layout.size.height + 24}" fill="#ffffff"/>',
    );
  for (final edge in graph.edges) {
    final (start, first, second, end) = flowchartCurve(layout, edge);
    out.write(
      '<path d="M${xy(start)} C${xy(first)} ${xy(second)} ${xy(end)}" fill="none" stroke="#52647a" stroke-width="${edge.bold ? 2.5 : 1.45}"',
    );
    if (edge.dotted) out.write(' stroke-dasharray="3 4"');
    if (edge.arrow) out.write(' marker-end="url(#arrow)"');
    if (edge.reverseArrow) out.write(' marker-start="url(#arrow)"');
    out.write('/>');
    if (edge.label.isNotEmpty) {
      final center = Offset.lerp(start, end, .5)!;
      out.write(
        '<text x="${center.dx}" y="${center.dy}" text-anchor="middle" font-family="sans-serif" font-size="9" fill="#192839" stroke="#ffffff" stroke-width="3" paint-order="stroke">${safe(edge.label)}</text>',
      );
    }
  }
  for (final node in graph.nodes) {
    final box = layout.boxes[node.id]!;
    final center = box.center;
    const appearance = ' fill="#eef3fa" stroke="#52647a" stroke-width="1.1"';
    if (node.shape == FlowNodeShape.decision) {
      out.write(
        '<polygon points="${center.dx},${box.top} ${box.right},${center.dy} ${center.dx},${box.bottom} ${box.left},${center.dy}"$appearance/>',
      );
    } else if (node.shape == FlowNodeShape.circle) {
      out.write(
        '<ellipse cx="${center.dx}" cy="${center.dy}" rx="${box.width / 2}" ry="${box.height / 2}"$appearance/>',
      );
    } else {
      final radius = switch (node.shape) {
        FlowNodeShape.stadium => 30,
        FlowNodeShape.round => 17,
        FlowNodeShape.database => 13,
        _ => 8,
      };
      out.write(
        '<rect x="${box.left}" y="${box.top}" width="${box.width}" height="${box.height}" rx="$radius"$appearance/>',
      );
      if (node.shape == FlowNodeShape.process) {
        out.write(
          '<path d="M${box.left + 8} ${box.top + 1} V${box.bottom - 1} M${box.right - 8} ${box.top + 1} V${box.bottom - 1}" stroke="#52647a" fill="none"/>',
        );
      } else if (node.shape == FlowNodeShape.database) {
        out.write(
          '<path d="M${box.left} ${box.top + 7.5} A${box.width / 2} 7.5 0 0 0 ${box.right} ${box.top + 7.5}" stroke="#52647a" fill="none"/>',
        );
      }
    }
    final lines = node.label.split('\n');
    final dx = center.dx, dy = center.dy - (lines.take(2).length - 1) * 7 + 4;
    out.write(
      '<text x="$dx" y="$dy" text-anchor="middle" font-family="sans-serif" font-size="11" fill="#192839">',
    );
    for (final (index, line) in lines.take(2).indexed) {
      final units = line.runes.toList();
      final label = units.length <= 15
          ? line
          : '${String.fromCharCodes(units.take(14))}…';
      out.write(
        '<tspan x="$dx" dy="${index == 0 ? 0 : 14}">${safe(label)}</tspan>',
      );
    }
    out.write('</text>');
  }
  out.write('</svg>');
  return out.toString();
}

/// The workflow's canvas: blocks and connections that are dragged, connected,
/// panned and zoomed with a pointer, a trackpad or fingers. The page gives it
/// the document and says what a block shows; it keeps only where one looks.
library;

import 'dart:math' as math;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../i18n.dart';
import '../icons.dart';
import '../screens/agent_parts.dart';
import '../theme.dart';
import 'workflows_model.dart';

const workflowIcons = <String, AppIcon>{
  'trigger': AppIcons.bolt,
  'agent': AppIcons.person,
  'ai': AppIcons.summary,
  'condition': AppIcons.flow,
  'action': AppIcons.sliders,
  'approval': AppIcons.picked,
  'wait': AppIcons.clock,
  'notify': AppIcons.inbox,
  'end': AppIcons.flag,
};

const _zoomOut = AppIcon(Icons.remove_rounded, CupertinoIcons.minus);
const _fit = AppIcon(Icons.fit_screen_rounded, CupertinoIcons.viewfinder);

const _minScale = 0.25;
const _maxScale = 2.0;

/// The words and marks a block carries on the canvas.
class NodeLook {
  const NodeLook({
    required this.kind,
    required this.title,
    required this.summary,
    this.badges = const [],
    this.selected = false,
    this.dimmed = false,
    this.dashed = false,
    this.tone,
  });

  final String kind, title, summary;
  final List<(String, Color?)> badges;
  final bool selected, dimmed, dashed;

  /// The edge's colour where something needs attention.
  final Color? tone;
}

enum _Mode { none, pan, node, connect }

class WorkflowCanvas extends StatefulWidget {
  const WorkflowCanvas({
    super.key,
    required this.doc,
    required this.look,
    required this.exitLabel,
    required this.editable,
    required this.fitKey,
    required this.onNode,
    required this.onLink,
    required this.onBackground,
    required this.onMoved,
    required this.onConnect,
    this.linkSelected,
    this.linkOn,
    this.leftInset = 12,
  });

  final WfDoc doc;
  final NodeLook Function(WfBlock) look;
  final String Function(String key) exitLabel;

  /// Whether blocks may be moved and connected.
  final bool editable;

  /// A change of it brings the whole flow into view again.
  final Object fitKey;
  final ValueChanged<String> onNode;
  final ValueChanged<int> onLink;
  final VoidCallback onBackground;
  final void Function(String id, Offset position) onMoved;
  final void Function(String from, String port, String to) onConnect;
  final int? linkSelected;

  /// In a run: whether a link was walked; null shows all of them alike.
  final bool Function(WfLink)? linkOn;

  /// What a rail at the left covers, so that fitting keeps clear of it.
  final double leftInset;

  @override
  State<WorkflowCanvas> createState() => WorkflowCanvasState();
}

class WorkflowCanvasState extends State<WorkflowCanvas> {
  Offset offset = Offset.zero;
  double scale = 1;
  Size _size = Size.zero;
  Object? _fitted;

  final _pointers = <int, Offset>{};
  _Mode _mode = _Mode.none;
  Offset _down = Offset.zero;
  bool _moved = false;
  String? _node;
  Offset _nodeStart = Offset.zero;
  (String, String)? _port;
  Offset _end = Offset.zero;
  double _panZoomScale = 1;

  Offset toWorld(Offset local) => (local - offset) / scale;
  Offset toLocal(Offset world) => world * scale + offset;

  /// The middle of what is looked at, where a new block is put.
  Offset get centre => toWorld(Offset(_size.width / 2, _size.height / 2));

  Rect _rectOf(WfBlock b) => (widget.doc.positions[b.id] ?? Offset.zero) & Size(nodeWidth, heightOf(b));

  void fit() {
    if (_size.isEmpty || widget.doc.blocks.isEmpty) return;
    var all = widget.doc.blocks.values.map(_rectOf).reduce((a, b) => a.expandToInclude(b));
    all = all.inflate(16);
    final room = Size(math.max(1, _size.width - widget.leftInset - 12), math.max(1, _size.height - 64));
    final k = math.min(1.0, math.min(room.width / all.width, room.height / all.height));
    // Never so small that the titles are texture: a large flow is panned.
    scale = k.clamp(0.45, 1.0);
    final spare = Offset(
      math.max(0, room.width - all.width * scale) / 2,
      math.max(0, room.height - all.height * scale) / 2,
    );
    offset = Offset(widget.leftInset, 40) + spare - all.topLeft * scale;
  }

  void zoomBy(double factor, [Offset? at]) {
    final focus = at ?? Offset(_size.width / 2, _size.height / 2);
    final k = (scale * factor).clamp(_minScale, _maxScale);
    setState(() {
      offset = focus - (focus - offset) * (k / scale);
      scale = k;
    });
  }

  /* ---- hit tests, in world coordinates ---- */

  Offset _portAt(WfBlock b, String key) =>
      (widget.doc.positions[b.id] ?? Offset.zero) + Offset(nodeWidth, outY(b, key));

  (String, String)? _hitPort(Offset world) {
    // 44 pt to hit on the screen, whatever the zoom.
    var best = math.max(12.0, 22 / scale);
    (String, String)? hit;
    for (final b in widget.doc.blocks.values) {
      for (final k in outsOf(b)) {
        final d = (_portAt(b, k) - world).distance;
        if (d < best) {
          best = d;
          hit = (b.id, k);
        }
      }
    }
    return hit;
  }

  String? _hitNode(Offset world, {double slack = 0}) {
    for (final id in widget.doc.ids.reversed) {
      if (_rectOf(widget.doc.blocks[id]!).inflate(slack).contains(world)) return id;
    }
    return null;
  }

  Path? _pathOf(WfLink l) {
    final a = widget.doc.blocks[l.from];
    final b = widget.doc.blocks[l.to];
    final pa = widget.doc.positions[l.from];
    final pb = widget.doc.positions[l.to];
    if (a == null || b == null || pa == null || pb == null) return null;
    if (!outsOf(a).contains(l.port)) return null;
    final from = _portAt(a, l.port);
    final to = pb + const Offset(0, headHeight / 2);
    final path = Path()..moveTo(from.dx, from.dy);
    if (pb.dx < pa.dx + nodeWidth + 20) {
      // The way back of a loop goes under both blocks, not through them.
      final low = math.max(pa.dy + heightOf(a), pb.dy + heightOf(b)) + (a.type == 'approval' ? 40 : 70);
      path
        ..cubicTo(from.dx + 70, from.dy, from.dx + 70, low, from.dx, low)
        ..lineTo(to.dx, low)
        ..cubicTo(to.dx - 70, low, to.dx - 70, to.dy, to.dx, to.dy);
    } else {
      final bend = math.max(40.0, (to.dx - from.dx) / 2);
      path.cubicTo(from.dx + bend, from.dy, to.dx - bend, to.dy, to.dx, to.dy);
    }
    return path;
  }

  int? _hitLink(Offset world) {
    final near = math.max(8.0, 14 / scale);
    for (var i = 0; i < widget.doc.links.length; i++) {
      final path = _pathOf(widget.doc.links[i]);
      if (path == null) continue;
      for (final m in path.computeMetrics()) {
        for (var d = 0.0; d <= m.length; d += 6) {
          final t = m.getTangentForOffset(d);
          if (t != null && (t.position - world).distance < near) return i;
        }
      }
    }
    return null;
  }

  /* ---- pointers ---- */

  void _onDown(PointerDownEvent e) {
    if (e.kind == PointerDeviceKind.mouse && e.buttons != kPrimaryButton && e.buttons != kMiddleMouseButton) return;
    _pointers[e.pointer] = e.localPosition;
    if (_pointers.length > 1) {
      // A second finger: what was begun is given up for a pinch.
      _mode = _Mode.none;
      _moved = true;
      _port = null;
      setState(() {});
      return;
    }
    final world = toWorld(e.localPosition);
    _down = e.localPosition;
    _end = e.localPosition;
    _moved = false;
    final port = _hitPort(world);
    final node = _hitNode(world);
    if (port != null && widget.editable) {
      _mode = _Mode.connect;
      _port = port;
      _node = port.$1;
    } else if (node != null) {
      _mode = widget.editable ? _Mode.node : _Mode.pan;
      _node = node;
      _nodeStart = widget.doc.positions[node] ?? Offset.zero;
    } else {
      _mode = _Mode.pan;
      _node = null;
    }
  }

  void _onMove(PointerMoveEvent e) {
    final before = _pointers[e.pointer];
    if (before == null) return;
    if (_pointers.length > 1) {
      final others = _pointers.entries.firstWhere((p) => p.key != e.pointer).value;
      final was = (before + others) / 2;
      final now = (e.localPosition + others) / 2;
      final ratio = (e.localPosition - others).distance / math.max(1, (before - others).distance);
      _pointers[e.pointer] = e.localPosition;
      final k = (scale * ratio).clamp(_minScale, _maxScale);
      setState(() {
        offset = now - (was - offset) * (k / scale);
        scale = k;
      });
      return;
    }
    _pointers[e.pointer] = e.localPosition;
    final slop = e.kind == PointerDeviceKind.mouse ? 3.0 : kTouchSlop / 2;
    if (!_moved && (e.localPosition - _down).distance < slop) return;
    _moved = true;
    setState(() {
      switch (_mode) {
        case _Mode.pan:
          offset += e.localPosition - before;
        case _Mode.node:
          widget.doc.positions[_node!] = _nodeStart + (e.localPosition - _down) / scale;
        case _Mode.connect:
          _end = e.localPosition;
        case _Mode.none:
          break;
      }
    });
  }

  void _onUp(PointerEvent e) {
    if (_pointers.remove(e.pointer) == null) return;
    if (_pointers.isNotEmpty) return;
    final mode = _mode;
    _mode = _Mode.none;
    final world = toWorld(e.localPosition);
    if (mode == _Mode.connect) {
      final (from, port) = _port!;
      setState(() => _port = null);
      if (!_moved) {
        widget.onNode(from);
        return;
      }
      final to = _hitNode(world, slack: 12 / scale);
      if (e is PointerUpEvent && to != null && to != from && widget.doc.blocks[to]?.type != 'trigger') {
        widget.onConnect(from, port, to);
      }
      return;
    }
    if (_moved) {
      if (mode == _Mode.node) {
        final p = widget.doc.positions[_node!]!;
        widget.onMoved(_node!, Offset((p.dx / 10).round() * 10, (p.dy / 10).round() * 10));
      }
      return;
    }
    if (e is! PointerUpEvent || mode == _Mode.none) return;
    final node = _hitNode(world);
    if (node != null) {
      widget.onNode(node);
      return;
    }
    final link = _hitLink(world);
    if (link != null) {
      widget.onLink(link);
    } else {
      widget.onBackground();
    }
  }

  void _onSignal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent && e is! PointerScaleEvent) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (e) {
      if (e is PointerScaleEvent) {
        zoomBy(e.scale, e.localPosition);
      } else if (e is PointerScrollEvent) {
        final keys = HardwareKeyboard.instance;
        if (keys.isControlPressed || keys.isMetaPressed) {
          zoomBy(math.exp(-e.scrollDelta.dy * 0.0025), e.localPosition);
        } else {
          setState(() => offset -= e.scrollDelta);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return LayoutBuilder(
      builder: (context, box) {
        _size = box.biggest;
        if (_fitted != widget.fitKey && !_size.isEmpty) {
          _fitted = widget.fitKey;
          fit();
        }
        final doc = widget.doc;
        final edges = <({Path path, bool selected, bool dashed, bool dim, bool on})>[];
        final labels = <(Offset, String)>[];
        final looks = {for (final id in doc.ids) id: widget.look(doc.blocks[id]!)};
        for (var i = 0; i < doc.links.length; i++) {
          final l = doc.links[i];
          final path = _pathOf(l);
          if (path == null) continue;
          final on = widget.linkOn?.call(l);
          edges.add((
            path: path,
            selected: widget.linkSelected == i,
            dashed: looks[l.from]!.dashed || looks[l.to]!.dashed,
            dim: on == false,
            on: on == true,
          ));
          final label = widget.exitLabel(l.port);
          final pa = doc.positions[l.from]!, pb = doc.positions[l.to]!;
          if (label.isNotEmpty && pb.dx < pa.dx + nodeWidth + 20) {
            final bounds = path.getBounds();
            labels.add((Offset((bounds.left + bounds.right) / 2, bounds.bottom - 4), label));
          }
        }
        return Stack(
          children: [
            Positioned.fill(
              child: MouseRegion(
                cursor: SystemMouseCursors.grab,
                child: Listener(
                  key: const ValueKey('workflow-canvas'),
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: _onDown,
                  onPointerMove: _onMove,
                  onPointerUp: _onUp,
                  onPointerCancel: _onUp,
                  onPointerSignal: _onSignal,
                  onPointerPanZoomStart: (_) => _panZoomScale = 1,
                  onPointerPanZoomUpdate: (e) {
                    setState(() => offset += e.panDelta);
                    final ratio = e.scale / _panZoomScale;
                    _panZoomScale = e.scale;
                    if (ratio != 1) zoomBy(ratio, e.localPosition);
                  },
                  child: ClipRect(
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned.fill(
                          child: CustomPaint(
                            painter: _EdgePainter(
                              offset: offset,
                              scale: scale,
                              edges: edges,
                              line: c.borderStrong,
                              strong: c.textPrimary,
                              faint: c.hairline,
                              pending: _mode == _Mode.connect && _moved && _port != null
                                  ? (_portAt(doc.blocks[_port!.$1]!, _port!.$2), toWorld(_end))
                                  : null,
                            ),
                          ),
                        ),
                        for (final id in doc.ids) _place(context, doc.blocks[id]!, looks[id]!),
                        for (final (at, text) in labels)
                          Positioned(
                            left: toLocal(at).dx - 60,
                            top: toLocal(at).dy - 18,
                            width: 120,
                            child: Center(
                              child: Text(
                                text,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textScaler: TextScaler.linear(scale.clamp(0.7, 1.0)),
                                style: context.type.labelSmall?.copyWith(color: c.textSecondary),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            PositionedDirectional(
              end: 8,
              bottom: 8 + MediaQuery.paddingOf(context).bottom,
              child: Material(
                color: c.surface2,
                borderRadius: BorderRadius.circular(999),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SheetIcon(icon: _zoomOut, label: context.t('org.chart.zoomOut'), onTap: () => zoomBy(1 / 1.2)),
                    SheetIcon(icon: AppIcons.add, label: context.t('org.chart.zoomIn'), onTap: () => zoomBy(1.2)),
                    SheetIcon(icon: _fit, label: context.t('org.chart.zoomFit'), onTap: () => setState(fit)),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _place(BuildContext context, WfBlock b, NodeLook look) {
    final at = toLocal(widget.doc.positions[b.id] ?? Offset.zero);
    return Positioned(
      key: ValueKey('node:${b.id}'),
      left: at.dx,
      top: at.dy,
      width: nodeWidth,
      height: heightOf(b),
      child: Semantics(
        button: true,
        label: '${look.kind} ${look.title} ${look.summary}',
        onTap: () => widget.onNode(b.id),
        child: ExcludeSemantics(
          child: Transform.scale(
            scale: scale,
            alignment: Alignment.topLeft,
            child: _Node(block: b, look: look, editable: widget.editable, exitLabel: widget.exitLabel),
          ),
        ),
      ),
    );
  }
}

class _Node extends StatelessWidget {
  const _Node({required this.block, required this.look, required this.editable, required this.exitLabel});

  final WfBlock block;
  final NodeLook look;
  final bool editable;
  final String Function(String) exitLabel;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final outs = outsOf(block);
    final small = context.type.labelSmall?.copyWith(color: c.textSecondary, fontSize: 11, height: 1.25);
    Widget handle(double y, {required bool left}) => Positioned(
      left: left ? -6 : null,
      right: left ? null : -6,
      top: y - 6,
      child: Container(
        width: 12,
        height: 12,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: c.surface0,
          border: Border.all(color: editable ? c.textSecondary : c.borderStrong, width: 1.5),
        ),
      ),
    );
    // The canvas zooms; the system's text size would break the fixed heights
    // the connections are drawn against.
    return MediaQuery.withNoTextScaling(
      child: Opacity(
        opacity: look.dimmed ? 0.4 : 1,
        child: SizedBox(
          width: nodeWidth,
          height: heightOf(block),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: c.surface2,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: look.selected ? c.textPrimary : look.tone ?? c.hairline,
                      width: look.selected || look.tone != null ? 1.8 : 0.8,
                    ),
                  ),
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: headHeight,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Row(
                        children: [
                          Icon((workflowIcons[block.type] ?? AppIcons.info).of(context), size: 18, color: c.textMuted),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(look.kind, maxLines: 1, overflow: TextOverflow.ellipsis, style: small),
                                Text(
                                  look.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: context.type.labelLarge?.copyWith(color: c.textPrimary, height: 1.25),
                                ),
                                Text(look.summary, maxLines: 1, overflow: TextOverflow.ellipsis, style: small),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (outs.length > 1)
                    for (final o in outs)
                      SizedBox(
                        height: rowHeight,
                        child: Padding(
                          padding: const EdgeInsets.only(right: 12, left: 12),
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: Text(
                              o == exitOut ? context.t('workflows.exit.out') : exitLabel(o),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: small,
                            ),
                          ),
                        ),
                      ),
                ],
              ),
              if (look.badges.isNotEmpty)
                Positioned(
                  left: 4,
                  bottom: heightOf(block) + 3,
                  width: nodeWidth + 40,
                  child: Wrap(spacing: 4, children: [for (final (t, tone) in look.badges) SheetBadge(t, tone: tone)]),
                ),
              if (block.type != 'trigger') handle(headHeight / 2, left: true),
              for (final o in outs) handle(outY(block, o), left: false),
            ],
          ),
        ),
      ),
    );
  }
}

class _EdgePainter extends CustomPainter {
  _EdgePainter({
    required this.offset,
    required this.scale,
    required this.edges,
    required this.line,
    required this.strong,
    required this.faint,
    this.pending,
  });

  final Offset offset;
  final double scale;
  final List<({Path path, bool selected, bool dashed, bool dim, bool on})> edges;
  final Color line, strong, faint;
  final (Offset, Offset)? pending;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..translate(offset.dx, offset.dy)
      ..scale(scale);
    for (final e in edges) {
      final colour = e.selected || e.on ? strong : (e.dim ? faint : line);
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = e.selected || e.on ? 2.4 : 1.6
        ..color = colour;
      var path = e.path;
      if (e.dashed) {
        final dashes = Path();
        for (final m in path.computeMetrics()) {
          for (var d = 0.0; d < m.length; d += 9) {
            dashes.addPath(m.extractPath(d, math.min(d + 5, m.length)), Offset.zero);
          }
        }
        path = dashes;
      }
      canvas.drawPath(path, paint);
      final metrics = e.path.computeMetrics().toList();
      if (metrics.isEmpty) continue;
      final end = metrics.last.getTangentForOffset(metrics.last.length);
      if (end == null) continue;
      // The arrow arrives from the left, into the block's handle.
      final tip = end.position - const Offset(6, 0);
      canvas.drawPath(
        Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(tip.dx - 8, tip.dy - 5)
          ..lineTo(tip.dx - 8, tip.dy + 5)
          ..close(),
        Paint()..color = colour,
      );
    }
    if (pending != null) {
      final (from, to) = pending!;
      canvas.drawLine(
        from,
        to,
        Paint()
          ..strokeWidth = 2
          ..color = strong,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_EdgePainter old) => true;
}

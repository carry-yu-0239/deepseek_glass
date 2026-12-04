import 'dart:async';

import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

/// A fixed set of tabs which stay mounted while the exposed panels move.
/// Only the selected panel owns focus, semantics and pointer interaction.
class PhoneWorkspacePager extends StatefulWidget {
  const PhoneWorkspacePager({
    super.key,
    required this.index,
    required this.phone,
    required this.canSwipe,
    required this.canSelect,
    required this.onSelected,
    required this.history,
    required this.chat,
    required this.settings,
  });

  final int index;
  final bool phone;
  final bool canSwipe;
  final bool Function(int) canSelect;
  final ValueChanged<int> onSelected;
  final Widget history;
  final Widget chat;
  final Widget settings;

  @override
  State<PhoneWorkspacePager> createState() => _PhoneWorkspacePagerState();
}

class _PhoneWorkspacePagerState extends State<PhoneWorkspacePager>
    with SingleTickerProviderStateMixin {
  // The same critically damped 300ms spring shape as Prism's page push.
  static final _spring = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 300),
  );
  static const _tolerance = Tolerance(distance: .001, velocity: .01);
  late final _position = AnimationController.unbounded(
    value: widget.index.toDouble(),
    vsync: this,
  );
  bool _reduced = false;
  bool _dragging = false;
  double _dragDelta = 0;
  double _start = 1;
  double _releaseVelocity = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced && !_reduced) {
      _dragging = false;
      _position.value = widget.index.toDouble();
    }
    _reduced = reduced;
  }

  @override
  void didUpdateWidget(PhoneWorkspacePager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.phone != oldWidget.phone) {
      _dragging = false;
      _position.value = widget.index.toDouble();
    } else if (widget.index != oldWidget.index ||
        (oldWidget.canSwipe && !widget.canSwipe && _dragging)) {
      _dragging = false;
      _settle(widget.index, _releaseVelocity);
    }
    _releaseVelocity = 0;
  }

  void _settle(int target, [double velocity = 0]) {
    final end = target.toDouble();
    final start = _position.value;
    if (_reduced || !widget.phone || (start - end).abs() < .001) {
      _position.value = end;
      return;
    }
    // Match the spring's direction to the chosen destination, so a reversed
    // or canceled drag cannot overshoot into an unrelated tab.
    final speed = velocity * (end - start) > 0
        ? velocity.clamp(-5.0, 5.0).toDouble()
        : 0.0;
    final simulation = SpringSimulation(
      _spring,
      start,
      end,
      speed,
      tolerance: _tolerance,
    );
    unawaited(
      _position
          .animateWith(prism.ArrivingSimulation(simulation, end: end))
          .then<void>((_) {
            if (mounted && !_dragging && widget.index == target) {
              _position.value = end;
            }
          }),
    );
  }

  void _begin() {
    _position.stop();
    _dragging = true;
    _dragDelta = 0;
    _start = _position.value;
  }

  void _move(double delta) {
    if (!_dragging) return;
    _dragDelta += delta;
    if (_reduced) return;
    final origin = widget.index;
    final min = origin > 0 && widget.canSelect(origin - 1)
        ? origin - 1.0
        : origin.toDouble();
    final max = origin < 2 && widget.canSelect(origin + 1)
        ? origin + 1.0
        : origin.toDouble();
    final next = _start + _dragDelta;
    if (next < min) {
      _position.value = min - ((min - next) * .20).clamp(0.0, .08);
    } else if (next > max) {
      _position.value = max + ((next - max) * .20).clamp(0.0, .08);
    } else {
      _position.value = next;
    }
  }

  void _end(double velocity) {
    if (!_dragging) return;
    _dragging = false;
    final origin = widget.index;
    final fast =
        _dragDelta.abs() > .06 &&
        velocity.abs() > .85 &&
        velocity * _dragDelta > 0;
    final direction = _dragDelta.abs() > .24 || fast
        ? _dragDelta.sign.toInt()
        : 0;
    final target = origin + direction;
    if (target != origin &&
        target >= 0 &&
        target < 3 &&
        widget.canSelect(target)) {
      _releaseVelocity = velocity;
      widget.onSelected(target);
    } else {
      _settle(origin);
    }
  }

  @override
  void dispose() {
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl ? -1.0 : 1.0;
    return LayoutBuilder(
      builder: (context, bounds) {
        final width = bounds.maxWidth;
        final accepts = widget.phone && widget.canSwipe && width > 0;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onHorizontalDragStart: accepts ? (_) => _begin() : null,
          onHorizontalDragUpdate: accepts
              ? (details) => _move(-rtl * (details.primaryDelta ?? 0) / width)
              : null,
          onHorizontalDragEnd: accepts
              ? (details) => _end(-rtl * (details.primaryVelocity ?? 0) / width)
              : null,
          onHorizontalDragCancel: accepts
              ? () {
                  _dragging = false;
                  _settle(widget.index);
                }
              : null,
          // Preserve the shared backdrop and natural vertical shadows at the
          // Dock edge. Each horizontal page retains its own scroll clipping.
          child: ClipRect(
            clipper: const _WorkspaceHorizontalClip(),
            child: Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.none,
              children: [
                _page(0, width * rtl, widget.history),
                _page(1, width * rtl, widget.chat),
                _page(2, width * rtl, widget.settings),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _page(int index, double width, Widget page) {
    final active = widget.phone ? widget.index == index : index == 1;
    return AnimatedBuilder(
      animation: _position,
      child: ExcludeSemantics(
        excluding: !active,
        child: ExcludeFocus(
          excluding: !active,
          child: IgnorePointer(
            ignoring: !active,
            child: TickerMode(enabled: active, child: page),
          ),
        ),
      ),
      builder: (context, child) {
        final offset = widget.phone ? index - _position.value : 0.0;
        return Offstage(
          offstage: widget.phone ? offset.abs() >= .999 : !active,
          child: Transform.translate(
            offset: Offset(width * offset, 0),
            child: KeyedSubtree(
              key: ValueKey('phone-workspace-page-$index'),
              child: child!,
            ),
          ),
        );
      },
    );
  }
}

class _WorkspaceHorizontalClip extends CustomClipper<Rect> {
  const _WorkspaceHorizontalClip();

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(0, -44, size.width, size.height + 44);

  @override
  bool shouldReclip(covariant _WorkspaceHorizontalClip oldClipper) => false;
}

import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'prism_motion.dart';

class PromptSuggestion {
  const PromptSuggestion({
    required this.title,
    required this.prompt,
    this.subtitle,
    this.actionLabel = '试一下',
  });

  final String title;
  final String prompt;
  final String? subtitle;
  final String actionLabel;

  String get summary =>
      subtitle?.trim().isNotEmpty == true ? subtitle! : prompt;
}

/// A compact home card with a stack that opens upward on touch, and fits its
/// expanded cards in a bounded, scrollable area. Choosing a suggestion only
/// invokes [onSelected]; sending or editing the draft stays with the caller.
class PromptSuggestionStack extends StatefulWidget {
  const PromptSuggestionStack({
    super.key,
    required this.suggestions,
    required this.onSelected,
    this.maxHeight = 308,
    this.initiallyExpanded = false,
  }) : assert(maxHeight > 0 && maxHeight < double.infinity);

  final List<PromptSuggestion> suggestions;
  final ValueChanged<PromptSuggestion> onSelected;
  final double maxHeight;
  final bool initiallyExpanded;

  @override
  State<PromptSuggestionStack> createState() => _PromptSuggestionStackState();
}

class _PromptSuggestionStackState extends State<PromptSuggestionStack>
    with SingleTickerProviderStateMixin {
  static const _duration = Duration(milliseconds: 320);
  static const _controlsHeight = 44.0;
  static const _layerDepth = 6.5;
  static const _gap = 9.0;
  static const _gestureThreshold = 28.0;

  late bool _expanded =
      widget.initiallyExpanded && widget.suggestions.length > 1;
  late final _motion = AnimationController(
    vsync: this,
    value: _expanded ? 1 : 0,
    duration: _duration,
  );
  final _scroll = ScrollController();
  double? _touchTravel;
  double _overscroll = 0;
  bool _collapseQueued = false;

  bool get _canExpand => widget.suggestions.length > 1;
  bool get _reduceMotion => MediaQuery.disableAnimationsOf(context);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_reduceMotion) {
      _motion.stop();
      _motion.value = _expanded ? 1 : 0;
    }
  }

  @override
  void didUpdateWidget(covariant PromptSuggestionStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_canExpand && _expanded) {
      _expanded = false;
      _motion.value = 0;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    _motion.dispose();
    super.dispose();
  }

  void _setExpanded(bool value) {
    final expand = _canExpand && value;
    _touchTravel = null;
    _overscroll = 0;
    if (_expanded != expand) setState(() => _expanded = expand);
    if (!expand && _scroll.hasClients) _scroll.jumpTo(0);
    _animate();
  }

  void _animate() {
    final end = _expanded ? 1.0 : 0.0;
    if (_reduceMotion) {
      _motion.value = end;
    } else {
      _motion.animateTo(end, curve: Curves.easeOutCubic);
    }
  }

  void _startDrag(DragStartDetails details) {
    _touchTravel = 0;
    if (!_reduceMotion) _motion.stop();
  }

  void _trackDrag(DragUpdateDetails details) {
    final travel = _touchTravel;
    if (travel == null) return;
    final next = travel + details.delta.dy;
    _touchTravel = next;
    if (_reduceMotion) return;
    // Drag previews only part of the transition; the cards settle on release.
    final preview = ((next.abs() - 3) / 96).clamp(0.0, .62);
    _motion.value = _expanded
        ? (next > 0 ? 1 - preview : 1)
        : (next < 0 ? preview : 0);
  }

  void _endDrag(DragEndDetails details) {
    final travel = _touchTravel ?? 0;
    final velocity = details.primaryVelocity ?? 0;
    final advance =
        !_expanded &&
        (travel <= -_gestureThreshold || (travel < -7 && velocity < -400));
    final retreat =
        _expanded &&
        (travel >= _gestureThreshold || (travel > 7 && velocity > 400));
    _setExpanded(advance || (_expanded && !retreat));
  }

  void _cancelDrag() {
    _touchTravel = null;
    _animate();
  }

  bool _observeList(ScrollNotification notice) {
    if (notice.depth != 0 || !_expanded) return false;
    if (notice is ScrollStartNotification && notice.dragDetails != null ||
        notice is ScrollEndNotification) {
      _overscroll = 0;
    } else if (notice is OverscrollNotification &&
        notice.dragDetails != null &&
        notice.overscroll < 0 &&
        notice.metrics.pixels <= notice.metrics.minScrollExtent + .1) {
      _overscroll -= notice.overscroll;
      if (_overscroll >= _gestureThreshold && !_collapseQueued) {
        _collapseQueued = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _collapseQueued = false;
          if (mounted && _expanded) _setExpanded(false);
        });
      }
    } else if (notice is ScrollUpdateNotification &&
        (notice.scrollDelta ?? 0) > 0) {
      _overscroll = 0;
    }
    return false;
  }

  Widget _dragRegion({required Widget child, required bool enabled}) {
    if (!enabled) return child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      excludeFromSemantics: true,
      onVerticalDragStart: _startDrag,
      onVerticalDragUpdate: _trackDrag,
      onVerticalDragEnd: _endDrag,
      onVerticalDragCancel: _cancelDrag,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.suggestions.isEmpty) return const SizedBox.shrink();
    final scheme = prism.Theme.of(context).colorScheme;
    final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final compact = math.max(63.0, 43 * textScale + 15);
    final roomy = math.max(126.0, 78 * textScale + 48);
    final dark = scheme.brightness == Brightness.dark;
    final glass = prism.LiquidGlassStyle(
      tint: dark ? const Color(0xC629292B) : const Color(0xDCEFEFF1),
      blur: 5,
      saturation: 1.05,
      rim: .31,
      rimWidth: 1,
      refraction: 42,
      bevel: 15,
      hairline: .16,
    );
    return Center(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 424, maxHeight: widget.maxHeight),
        child: LayoutBuilder(
          builder: (context, bounds) => AnimatedBuilder(
            animation: _motion,
            builder: (context, _) {
              final p = _motion.value;
              final count = widget.suggestions.length;
              final backing = math.min(2, count - 1);
              final panelHeight = lerpDouble(compact, roomy, p)!;
              final controls = _canExpand ? _controlsHeight * p : 0.0;
              final cardsExtent = lerpDouble(
                compact + _layerDepth * backing,
                roomy * count + _gap * (count - 1),
                p,
              )!;
              final visibleHeight = math.max(
                0.0,
                math.min(cardsExtent, bounds.maxHeight - controls),
              );
              final showRoomy = p >= .55;
              final canScroll = _expanded && p >= .9999;
              final width = bounds.hasBoundedWidth ? bounds.maxWidth : 424.0;
              final deck = NotificationListener<ScrollNotification>(
                onNotification: _observeList,
                child: SingleChildScrollView(
                  primary: false,
                  controller: _scroll,
                  clipBehavior: Clip.hardEdge,
                  physics: canScroll
                      ? const ClampingScrollPhysics(
                          parent: AlwaysScrollableScrollPhysics(),
                        )
                      : const NeverScrollableScrollPhysics(),
                  child: SizedBox(
                    width: width,
                    height: cardsExtent,
                    child: Stack(
                      // Paint the front card over the backing layers.
                      children: [
                        for (var index = count - 1; index >= 0; index--)
                          if (index <= backing || p > 0.9)
                            Positioned(
                              top: lerpDouble(
                                _layerDepth * math.min(index, backing),
                                (roomy + _gap) * index,
                                p,
                              )!,
                              left: lerpDouble(
                                9.0 * math.min(index, backing),
                                0,
                                p,
                              )!,
                              right: lerpDouble(
                                9.0 * math.min(index, backing),
                                0,
                                p,
                              )!,
                              height: panelHeight,
                              child: index != 0 && !showRoomy
                                  ? ExcludeSemantics(
                                      child: IgnorePointer(
                                        child: DecoratedBox(
                                          decoration: ShapeDecoration(
                                            shape: prism.AppShape.xl.copyWith(
                                              side: BorderSide(
                                                color: scheme.onSurface
                                                    .withValues(
                                                      alpha: dark ? .15 : .09,
                                                    ),
                                              ),
                                            ),
                                            color: dark
                                                ? const Color(0xFF303033)
                                                : const Color(0xFFE5E5E8),
                                          ),
                                        ),
                                      ),
                                    )
                                  : ExcludeSemantics(
                                      excluding: showRoomy && !_expanded,
                                      child: IgnorePointer(
                                        ignoring: showRoomy && !_expanded,
                                        child: prism.LiquidGlass(
                                          style: glass,
                                          borderRadius: prism.AppRadius.xl,
                                          child: showRoomy
                                              ? _roomyCard(
                                                  context,
                                                  scheme,
                                                  widget.suggestions[index],
                                                  roomy,
                                                )
                                              : _compactCard(
                                                  context,
                                                  scheme,
                                                  widget.suggestions[index],
                                                  reserveToggle: _canExpand,
                                                ),
                                        ),
                                      ),
                                    ),
                            ),
                      ],
                    ),
                  ),
                ),
              );

              return SizedBox(
                width: width,
                height: math.min(bounds.maxHeight, controls + visibleHeight),
                child: Stack(
                  children: [
                    if (controls > 0)
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 52,
                        height: controls,
                        child: _dragRegion(
                          enabled: _expanded,
                          child: const SizedBox.expand(),
                        ),
                      ),
                    Positioned(
                      top: controls,
                      left: 0,
                      right: 0,
                      height: visibleHeight,
                      child: _dragRegion(
                        enabled: _canExpand && !_expanded,
                        child: deck,
                      ),
                    ),
                    if (_canExpand)
                      Positioned(
                        right: 5,
                        top: lerpDouble((compact - _controlsHeight) / 2, 0, p)!,
                        height: _controlsHeight,
                        width: _controlsHeight,
                        child: _dragRegion(
                          enabled: true,
                          child: Semantics(
                            expanded: _expanded,
                            child: ElasticControl(
                              child: prism.IconButton(
                                key: const ValueKey(
                                  'prompt-suggestions-toggle',
                                ),
                                tooltip: _expanded ? '收起推荐' : '展开推荐',
                                icon: Transform.rotate(
                                  angle: math.pi * (1 - p),
                                  child: GlyphIcon(
                                    Glyphs.chevronDown,
                                    size: 19,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                                onPressed: () => _setExpanded(!_expanded),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _compactCard(
    BuildContext context,
    prism.ColorScheme scheme,
    PromptSuggestion suggestion, {
    required bool reserveToggle,
  }) {
    return prism.PressSurface(
      fill: const Color(0x00000000),
      shape: prism.AppShape.xl,
      foreground: scheme.onSurface,
      onPressed: () => widget.onSelected(suggestion),
      padding: EdgeInsetsDirectional.fromSTEB(
        12,
        8,
        reserveToggle ? 47 : 12,
        8,
      ).resolve(Directionality.of(context)),
      child: Row(
        children: [
          _icon(scheme),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  suggestion.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: prism.AppTextStyle.body.of(context, emphasized: true),
                ),
                Text(
                  suggestion.summary,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: prism.AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _roomyCard(
    BuildContext context,
    prism.ColorScheme scheme,
    PromptSuggestion suggestion,
    double fixedHeight,
  ) {
    return ClipRect(
      child: OverflowBox(
        alignment: Alignment.topCenter,
        minHeight: fixedHeight,
        maxHeight: fixedHeight,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 9, 12, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _icon(scheme, side: 28),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      suggestion.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: prism.AppTextStyle.subheadline.of(
                        context,
                        emphasized: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Expanded(
                child: Text(
                  suggestion.summary,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: prism.AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: ElasticControl(
                  child: prism.OutlinedButton(
                    style: prism.ButtonStyle(
                      shape: prism.AppShape.full,
                      foregroundColor: WidgetStatePropertyAll(scheme.onSurface),
                      side: WidgetStatePropertyAll(
                        BorderSide(
                          color: scheme.onSurfaceVariant.withValues(alpha: .4),
                        ),
                      ),
                    ),
                    onPressed: () => widget.onSelected(suggestion),
                    child: Text(
                      suggestion.actionLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _icon(prism.ColorScheme scheme, {double side = 32}) {
    return SizedBox.square(
      dimension: side,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          shape: prism.AppShape.sm,
          color: scheme.onSurface.withValues(alpha: .08),
        ),
        child: Center(
          child: GlyphIcon(
            ChatGlyphs.sparkle,
            size: 15,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

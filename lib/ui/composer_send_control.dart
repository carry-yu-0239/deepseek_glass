import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'prism_motion.dart';

enum ComposerSendMode { standard, reasoningOnly, webOnly, economy }

/// The only primary action on the composer. A normal tap sends the default
/// mode, whereas a held drag works like a marking menu and commits on release.
class ComposerSendControl extends StatefulWidget {
  const ComposerSendControl({
    super.key,
    required this.hasContent,
    required this.enabled,
    required this.onSend,
    required this.onVoice,
    this.recording = false,
    this.onStop,
    this.stopLabel = '停止生成',
    this.showModeShortcut = false,
    this.onModesOpened,
  });

  final bool hasContent;
  final bool enabled;
  final bool recording;
  final ValueChanged<ComposerSendMode> onSend;
  final VoidCallback onVoice;
  final VoidCallback? onStop;
  final String stopLabel;
  final bool showModeShortcut;
  final VoidCallback? onModesOpened;

  @override
  State<ComposerSendControl> createState() => _ComposerSendControlState();
}

class _ComposerSendControlState extends State<ComposerSendControl>
    with WidgetsBindingObserver {
  static const _padding = 5.0;
  static const _gap = 8.0;
  static const _minRowHeight = 48.0;
  static const _items = <({String label, ComposerSendMode? mode, Glyph glyph})>[
    (
      label: '仅推理',
      mode: ComposerSendMode.reasoningOnly,
      glyph: ChatGlyphs.thinking,
    ),
    (label: '仅联网', mode: ComposerSendMode.webOnly, glyph: ChatGlyphs.globe),
    (label: '节省', mode: ComposerSendMode.economy, glyph: _economyGlyph),
    (label: '取消发送', mode: null, glyph: _cancelGlyph),
  ];

  static const _micGlyph = Glyph([
    GlyphPath(
      'M9 6 A3 3 0 0 1 15 6 V11 A3 3 0 0 1 9 11 Z M6 10 V11 A6 6 0 0 0 18 11 V10 M12 17 V21 M9 21 H15',
      role: GlyphRole.line,
    ),
  ]);
  static const _economyGlyph = Glyph([
    GlyphPath('M13 2 L5 13 H11 L10 22 L19 10 H13 Z', role: GlyphRole.line),
  ]);
  static const _cancelGlyph = Glyph([
    GlyphPath('M6 6 L18 18 M18 6 L6 18', role: GlyphRole.line),
  ]);

  final _anchor = GlobalKey();
  final _menuBox = GlobalKey();
  final _buttonFocus = FocusNode(debugLabel: 'GlassSeek composer action');
  final _menuFocus = FocusNode(debugLabel: 'GlassSeek send options');

  OverlayEntry? _menu;
  ModalRoute<dynamic>? _tapSelectorRoute;
  bool _dragging = false;
  bool _openSelectorOnRelease = false;
  bool _tapSelectorOpen = false;
  int _selectorEpoch = 0;
  bool _restoreFocus = false;
  bool _focused = false;
  int? _selected;
  Rect? _initialGlobalBounds;
  double _rowHeight = _minRowHeight;

  bool get _offersModes =>
      widget.enabled &&
      widget.hasContent &&
      !widget.recording &&
      widget.onStop == null;

  bool get _isStop => widget.onStop != null || widget.recording;
  String get _label => widget.onStop != null
      ? widget.stopLabel
      : widget.recording
      ? '结束录音'
      : widget.hasContent
      ? '发送消息'
      : '语音输入';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(covariant ComposerSendControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_offersModes) {
      _dismissTapSelector();
      _close(restoreFocus: false);
    }
  }

  @override
  void didChangeMetrics() => _close(restoreFocus: false);

  @override
  void deactivate() {
    _dismissTapSelector();
    _close(restoreFocus: false);
    super.deactivate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _close(restoreFocus: false);
    _buttonFocus.dispose();
    _menuFocus.dispose();
    super.dispose();
  }

  void _tap() {
    if (!widget.enabled || _dragging || _tapSelectorOpen) return;
    if (_menu != null) {
      _close();
      return;
    }
    if (widget.onStop case final stop?) {
      stop();
    } else if (widget.recording || !widget.hasContent) {
      widget.onVoice();
    } else {
      widget.onSend(ComposerSendMode.standard);
    }
  }

  void _open({required bool dragging}) {
    if (!_offersModes || _menu != null || _tapSelectorOpen) return;
    final overlay = Overlay.maybeOf(context);
    final anchor = _anchor.currentContext?.findRenderObject();
    final overlayBox = overlay?.context.findRenderObject();
    if (overlay == null ||
        anchor is! RenderBox ||
        overlayBox is! RenderBox ||
        !anchor.hasSize ||
        !overlayBox.hasSize) {
      return;
    }
    widget.onModesOpened?.call();
    final media = MediaQuery.of(context);
    final anchorOrigin = anchor.localToGlobal(
      Offset.zero,
      ancestor: overlayBox,
    );
    final anchorRect = anchorOrigin & anchor.size;
    final leftEdge = media.padding.left + _gap;
    final rightEdge = overlayBox.size.width - media.padding.right - _gap;
    final topEdge = media.padding.top + _gap;
    final bottomEdge =
        overlayBox.size.height -
        math.max(media.padding.bottom, media.viewInsets.bottom) -
        _gap;
    final maxWidth = rightEdge - leftEdge;
    final maxHeight = bottomEdge - topEdge;
    final textScale = media.textScaler.scale(16) / 16;
    final desiredWidth = 170.0 + math.max(0.0, textScale - 1) * 65;
    _rowHeight = math.max(_minRowHeight, textScale * 38);
    final menuHeight = _rowHeight * _items.length + _padding * 2;
    final upper = anchorRect.top - _gap - menuHeight;
    final lower = anchorRect.bottom + _gap;
    final fitsAbove = upper >= topEdge && upper + menuHeight <= bottomEdge;
    final fitsBelow = lower >= topEdge && lower + menuHeight <= bottomEdge;
    if (maxWidth < desiredWidth ||
        maxHeight < menuHeight ||
        (!fitsAbove && !fitsBelow)) {
      if (dragging) {
        // Present only after the original pointer is lifted, so release can
        // never choose an item in the compact, scrollable selector.
        _openSelectorOnRelease = true;
      } else {
        unawaited(_openTapSelector());
      }
      return;
    }

    final width = desiredWidth;
    final top = fitsAbove ? upper : lower;
    final left = (anchorRect.right - width)
        .clamp(leftEdge, rightEdge - width)
        .toDouble();
    final panel = Rect.fromLTWH(left, top, width, menuHeight);
    _initialGlobalBounds = overlayBox.localToGlobal(panel.topLeft) & panel.size;
    _dragging = dragging;
    _restoreFocus = !dragging && _buttonFocus.hasFocus;
    _selected = dragging ? null : 0;

    final entry = OverlayEntry(
      builder: (context) => Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: _close,
            ),
          ),
          Positioned.fromRect(rect: panel, child: _buildMenu(context)),
        ],
      ),
    );
    _menu = entry;
    overlay.insert(entry);
    if (!dragging) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(_menu, entry)) _menuFocus.requestFocus();
      });
    }
  }

  Future<void> _openTapSelector() async {
    if (!_offersModes || _tapSelectorOpen || !mounted) return;
    _tapSelectorOpen = true;
    final epoch = ++_selectorEpoch;
    final restoreFocus = _buttonFocus.hasFocus;
    // Reclaim the soft keyboard's area before the sheet starts sizing itself.
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      final mode = await prism.showFormSheet<ComposerSendMode>(
        context: context,
        builder: (sheet) {
          _tapSelectorRoute = ModalRoute.of(sheet);
          if (!mounted || epoch != _selectorEpoch || !_offersModes) {
            _dismissTapSelector();
            return const SizedBox.shrink();
          }
          final scheme = prism.Theme.of(sheet).colorScheme;
          return SingleChildScrollView(
            key: const ValueKey('compose-mode-selector'),
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (prism.ScaffoldSurface.of(sheet).hasDragHandle)
                  const prism.SheetDragHandle(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
                  child: Text(
                    '发送方式',
                    style: prism.AppTextStyle.headline.of(sheet),
                  ),
                ),
                prism.LiquidGlass(
                  style: prism.LiquidGlassStyle.menu(scheme),
                  borderRadius: prism.AppRadius.lg,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final (index, item) in _items.indexed)
                        prism.PressSurface(
                          key: ValueKey('compose-mode-row-$index'),
                          shape: prism.AppShape.md,
                          fill: prism.Colors.transparent,
                          foreground: item.mode == null
                              ? scheme.onSurfaceVariant
                              : scheme.onSurface,
                          minimum: const BoxConstraints(
                            minHeight: _minRowHeight,
                          ),
                          tapTarget: const Size.square(_minRowHeight),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 10,
                          ),
                          onPressed: _offersModes
                              ? () => Navigator.of(sheet).pop(item.mode)
                              : null,
                          child: Row(
                            children: [
                              GlyphIcon(item.glyph, size: 18),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  item.label,
                                  style: prism.AppTextStyle.subheadline.of(
                                    sheet,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      );
      if (mounted && epoch == _selectorEpoch && _offersModes) {
        if (mode != null) {
          widget.onSend(mode);
        } else if (restoreFocus && _buttonFocus.canRequestFocus) {
          _buttonFocus.requestFocus();
        }
      }
    } finally {
      _tapSelectorOpen = false;
      _tapSelectorRoute = null;
    }
  }

  void _dismissTapSelector() {
    _selectorEpoch++;
    final route = _tapSelectorRoute;
    if (route == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(_tapSelectorRoute, route) && route.isCurrent) {
        route.navigator?.pop();
      }
    });
  }

  void _close({bool restoreFocus = true}) {
    final menu = _menu;
    final shouldRestore = _restoreFocus;
    _menu = null;
    _dragging = false;
    _openSelectorOnRelease = false;
    _restoreFocus = false;
    _selected = null;
    _initialGlobalBounds = null;
    if (menu == null) return;
    menu.remove();
    menu.dispose();
    if (restoreFocus &&
        shouldRestore &&
        mounted &&
        _buttonFocus.canRequestFocus) {
      _buttonFocus.requestFocus();
    }
  }

  int? _itemAt(Offset global) {
    final menuRender = _menuBox.currentContext?.findRenderObject();
    late final Offset local;
    late final Size size;
    if (menuRender is RenderBox && menuRender.attached && menuRender.hasSize) {
      local = menuRender.globalToLocal(global);
      size = menuRender.size;
    } else if (_initialGlobalBounds case final bounds?) {
      local = global - bounds.topLeft;
      size = bounds.size;
    } else {
      return null;
    }
    if (!(Offset.zero & size).deflate(_padding).contains(local)) return null;
    final index = ((local.dy - _padding) / _rowHeight).floor();
    return index >= 0 && index < _items.length ? index : null;
  }

  void _highlight(int? index) {
    if (_selected == index) return;
    _selected = index;
    _menu?.markNeedsBuild();
  }

  void _choose(int? index) {
    final mode = index == null ? null : _items[index].mode;
    final allowed = _offersModes;
    _close();
    if (allowed && mode != null) widget.onSend(mode);
  }

  KeyEventResult _controlKey(FocusNode node, KeyEvent event) {
    if (!widget.enabled || event is! KeyDownEvent)
      return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.contextMenu ||
        (key == LogicalKeyboardKey.enter &&
            HardwareKeyboard.instance.isShiftPressed)) {
      if (!_offersModes) return KeyEventResult.ignored;
      _open(dragging: false);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.space) {
      _tap();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _menuKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      _close();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp) {
      final direction = key == LogicalKeyboardKey.arrowDown ? 1 : -1;
      _highlight(((_selected ?? 0) + direction) % _items.length);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.space) {
      _choose(_selected);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab) {
      _close();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _buildMenu(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: '发送方式',
      child: Focus(
        focusNode: _menuFocus,
        onKeyEvent: _menuKey,
        child: PrismPresence(
          token: 'compose-options',
          animateOnMount: true,
          child: prism.LiquidGlass(
            key: _menuBox,
            style: prism.LiquidGlassStyle.menu(scheme),
            borderRadius: prism.AppRadius.lg,
            child: Padding(
              padding: const EdgeInsets.all(_padding),
              child: Column(
                mainAxisSize: MainAxisSize.max,
                children: [
                  for (var index = 0; index < _items.length; index++)
                    Expanded(
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        onEnter: (_) => _highlight(index),
                        child: prism.PressSurface(
                          key: ValueKey('compose-mode-row-$index'),
                          tapTarget: const Size.square(_minRowHeight),
                          shape: prism.AppShape.md,
                          fill: _selected == index
                              ? scheme.primary.withValues(alpha: 0.15)
                              : prism.Colors.transparent,
                          selected: _selected == index,
                          foreground: index == _items.length - 1
                              ? scheme.onSurfaceVariant
                              : scheme.onSurface,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          onPressed: () => _choose(index),
                          child: Row(
                            children: [
                              GlyphIcon(_items[index].glyph, size: 18),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  _items[index].label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: prism.AppTextStyle.subheadline.of(
                                    context,
                                    emphasized: _selected == index,
                                  ),
                                ),
                              ),
                            ],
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

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final accented = widget.enabled && !_isStop && widget.hasContent;
    final foreground = accented ? scheme.onPrimary : scheme.onSurface;
    final colors = accented
        ? prism.LiquidGlassStyle.tinted(scheme, scheme.primary)
        : prism.LiquidGlassStyle.regular(scheme);
    final kind = _isStop
        ? 'stop'
        : widget.hasContent
        ? 'send'
        : 'mic';
    final primary = Semantics(
      container: true,
      button: true,
      enabled: widget.enabled,
      label: _label,
      hint: _offersModes ? '长按选择发送方式' : null,
      onTap: widget.enabled ? _tap : null,
      onLongPress: _offersModes ? () => _open(dragging: false) : null,
      child: Focus(
        focusNode: _buttonFocus,
        canRequestFocus: widget.enabled,
        onFocusChange: (value) {
          if (mounted && _focused != value) setState(() => _focused = value);
        },
        onKeyEvent: _controlKey,
        child: MouseRegion(
          cursor: widget.enabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTap: widget.enabled ? _tap : null,
            onSecondaryTap: _offersModes ? () => _open(dragging: false) : null,
            onLongPressStart: _offersModes
                ? (_) => _open(dragging: true)
                : null,
            onLongPressMoveUpdate: _offersModes
                ? (details) {
                    if (_dragging) _highlight(_itemAt(details.globalPosition));
                  }
                : null,
            onLongPressEnd: _offersModes
                ? (details) {
                    if (_dragging) {
                      _choose(_itemAt(details.globalPosition));
                    } else if (_openSelectorOnRelease) {
                      _openSelectorOnRelease = false;
                      unawaited(_openTapSelector());
                    }
                  }
                : null,
            onLongPressCancel: _offersModes
                ? () {
                    if (_dragging || _openSelectorOnRelease) _close();
                  }
                : null,
            child: SizedBox(
              key: _anchor,
              width: 48,
              height: 48,
              child: ElasticControl(
                enabled: widget.enabled,
                child: prism.LiquidGlass(
                  style: colors,
                  borderRadius: prism.AppRadius.xl,
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      shape: prism.AppShape.full.copyWith(
                        side: _focused
                            ? BorderSide(color: scheme.primary, width: 2)
                            : BorderSide.none,
                      ),
                    ),
                    child: Center(
                      child: PrismPresence(
                        token: kind,
                        child: GlyphIcon(
                          _isStop
                              ? ChatGlyphs.stop
                              : widget.hasContent
                              ? ChatGlyphs.send
                              : _micGlyph,
                          size: 22,
                          color: foreground.withValues(
                            alpha: widget.enabled ? 1 : 0.45,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (!widget.showModeShortcut || !_offersModes) return primary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ElasticControl(
          child: prism.IconButton(
            key: const ValueKey('compose-mode-shortcut'),
            tooltip: '发送方式',
            icon: const GlyphIcon(Glyphs.chevronDown, size: 15),
            onPressed: () => _open(dragging: false),
          ),
        ),
        primary,
      ],
    );
  }
}

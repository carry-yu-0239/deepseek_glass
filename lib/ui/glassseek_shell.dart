import 'package:flutter/services.dart'
    show LogicalKeyboardKey, SystemUiOverlayStyle;
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'appearance_backdrop.dart';
import 'appearance_workspace.dart';
import 'glass_chip.dart';
import 'glass_controls.dart';
import 'phone_workspace_pager.dart';
import 'prism_motion.dart';

/// Resolves the viewport once, so the shell and chat lifecycle agree about
/// whether the conversation is visible.
class GlassSeekShellLayout {
  const GlassSeekShellLayout._({
    required this.phone,
    required this.compact,
    required this.showDock,
    required this.selectedTab,
    required this.readingFocus,
  });

  factory GlassSeekShellLayout.of(
    BuildContext context, {
    required int selectedTab,
    required bool readingFocus,
  }) {
    final phone = !useGlassSplitWorkspace(context);
    return GlassSeekShellLayout._(
      phone: phone,
      compact: useCompactGlassHeight(context),
      showDock:
          phone &&
          !readingFocus &&
          MediaQuery.viewInsetsOf(context).bottom == 0,
      selectedTab: selectedTab,
      readingFocus: readingFocus,
    );
  }

  final bool phone, compact, showDock, readingFocus;
  final int selectedTab;
  bool get conversationVisible => !phone || selectedTab == 1;
}

/// The Prism window chrome. It places workspace views and routes navigation
/// gestures, but does not own business state or decide which actions are safe.
class GlassSeekShell extends StatelessWidget {
  const GlassSeekShell({
    super.key,
    required this.layout,
    required this.canNavigate,
    required this.canSelectTab,
    required this.onTabSelected,
    required this.title,
    required this.toolbarActions,
    required this.overflowItems,
    required this.conversationBuilder,
    required this.historyBuilder,
    required this.settingsBuilder,
    required this.onDesktopCommands,
    required this.onToggleReadingFocus,
    this.onUndoHistoryDeletion,
  });

  final GlassSeekShellLayout layout;
  final bool canNavigate;
  final bool Function(int) canSelectTab;
  final ValueChanged<int> onTabSelected;
  final Widget title;
  final List<Widget> toolbarActions;
  final List<prism.PopupMenuItem> overflowItems;
  final Widget Function(
    BuildContext context,
    prism.ColorScheme scheme,
    prism.LiquidGlassStyle glass,
  )
  conversationBuilder;
  final Widget Function({required bool showHeading}) historyBuilder;
  final WidgetBuilder settingsBuilder;
  final VoidCallback onDesktopCommands, onToggleReadingFocus;
  final VoidCallback? onUndoHistoryDeletion;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final glass = prism.LiquidGlassStyle.regular(scheme);
    final toolbarHeight = layout.compact ? 48.0 : 58.0;
    final overlay =
        (scheme.brightness == Brightness.dark
                ? SystemUiOverlayStyle.light
                : SystemUiOverlayStyle.dark)
            .copyWith(
              statusBarColor: const Color(0x00000000),
              systemNavigationBarColor: const Color(0x00000000),
              systemNavigationBarDividerColor: const Color(0x00000000),
              systemNavigationBarContrastEnforced: false,
            );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(
          LogicalKeyboardKey.keyP,
          control: true,
          shift: true,
        ): onDesktopCommands,
        const SingleActivator(LogicalKeyboardKey.keyP, meta: true, shift: true):
            onDesktopCommands,
        if (layout.readingFocus)
          const SingleActivator(LogicalKeyboardKey.escape):
              onToggleReadingFocus,
      },
      child: PopScope<void>(
        canPop: layout.conversationVisible,
        onPopInvokedWithResult: (didPop, _) {
          // The controller checks the live selection, which may have
          // changed since this frame was built.
          if (!didPop && layout.phone) onTabSelected(1);
        },
        child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlay,
          child: prism.PrismScaffold(
            backgroundColor: scheme.surface,
            resizeToAvoidBottomInset: true,
            bar: PreferredSize(
              preferredSize: Size.fromHeight(toolbarHeight + 10),
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                  child: prism.LiquidGlass(
                    style: glass,
                    borderRadius: prism.AppRadius.xl,
                    child: prism.AppBar(
                      toolbarHeight: toolbarHeight,
                      systemOverlayStyle: overlay,
                      titleSpacing: 12,
                      title: PrismPresence(
                        token: layout.phone ? layout.selectedTab : 1,
                        child: title,
                      ),
                      actions: [
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (layout.readingFocus)
                                GlassIconAction(
                                  buttonKey: const ValueKey(
                                    'leave-reading-focus',
                                  ),
                                  tooltip: '退出专注阅读',
                                  icon: const GlyphIcon(Glyphs.close),
                                  onPressed: onToggleReadingFocus,
                                )
                              else
                                GlassToolGroup(children: toolbarActions),
                              const SizedBox(width: 4),
                              GlassActionMenu(
                                buttonKey: const ValueKey('chat-more'),
                                tooltip: '更多',
                                enabled: canNavigate,
                                items: overflowItems,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            body: Stack(
              children: [
                const Positioned.fill(child: GlassAppearanceBackdrop()),
                SafeArea(
                  child: Builder(
                    builder: (context) => _workspace(context, scheme, glass),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _workspace(
    BuildContext context,
    prism.ColorScheme scheme,
    prism.LiquidGlassStyle glass,
  ) {
    final inset = layout.showDock ? prism.NavigationDock.insetOf(context) : 0.0;
    return Stack(
      children: [
        Positioned.fill(
          bottom: inset,
          child: PhoneWorkspacePager(
            key: const ValueKey('dock-content-edge'),
            phone: layout.phone,
            index: layout.selectedTab,
            canSwipe: layout.showDock && canNavigate,
            canSelect: canSelectTab,
            onSelected: onTabSelected,
            chat: GlassWorkspaceLayout(
              history: historyBuilder(showHeading: true),
              conversation: conversationBuilder(context, scheme, glass),
            ),
            history: layout.phone
                ? historyBuilder(showHeading: false)
                : const SizedBox.shrink(),
            settings: layout.phone
                ? settingsBuilder(context)
                : const SizedBox.shrink(),
          ),
        ),
        if (onUndoHistoryDeletion case final undo?)
          Positioned(
            right: 18,
            bottom: inset + 12,
            child: GlassChip(
              key: const ValueKey('undo-history-deletion'),
              label: '撤销删除',
              glass: glass,
              onTap: undo,
            ),
          ),
        if (layout.phone)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: GlassPhoneDock(
              visible: layout.showDock,
              index: layout.selectedTab,
              onSelected: onTabSelected,
            ),
          ),
      ],
    );
  }
}

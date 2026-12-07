import 'package:flutter/widgets.dart';

/// An exact initial message is available immediately without estimating the
/// pixel height of every preceding bubble. Both directions remain lazy.
class ChatMessageViewport extends StatelessWidget {
  const ChatMessageViewport({
    super.key,
    required this.controller,
    required this.itemCount,
    required this.itemBuilder,
    required this.padding,
    required this.scrollKey,
    this.centerIndex,
  });

  final ScrollController controller;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final EdgeInsets padding;
  final Key scrollKey;
  final int? centerIndex;

  @override
  Widget build(BuildContext context) {
    final index = centerIndex;
    if (index == null || index < 0 || index >= itemCount) {
      return ListView.builder(
        key: scrollKey,
        controller: controller,
        itemCount: itemCount,
        itemBuilder: itemBuilder,
        padding: padding,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      );
    }
    const center = ValueKey('message-anchor-center');
    return CustomScrollView(
      key: scrollKey,
      controller: controller,
      center: center,
      anchor: .09,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        if (index > 0)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              padding.left,
              padding.top,
              padding.right,
              0,
            ),
            sliver: SliverList.builder(
              itemCount: index,
              itemBuilder: (context, before) =>
                  itemBuilder(context, index - 1 - before),
            ),
          ),
        SliverPadding(
          key: center,
          padding: EdgeInsets.fromLTRB(
            padding.left,
            0,
            padding.right,
            padding.bottom,
          ),
          sliver: SliverList.builder(
            itemCount: itemCount - index,
            itemBuilder: (context, after) =>
                itemBuilder(context, index + after),
          ),
        ),
      ],
    );
  }
}

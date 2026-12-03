import 'dart:convert';
import 'dart:typed_data';

import 'package:deepseek_glass/l10n.dart';
import 'package:deepseek_glass/ui/attachment_preview.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

typedef Fixture = ({String name, PlatformFile? draft, String? saved});

Widget _host(List<Fixture> items) {
  return prism.PrismApp(
    theme: prism.ThemeData(
      colorScheme: prism.ColorScheme.fromSeed(
        seedColor: const Color(0xff496ae9),
      ),
    ),
    localizationsDelegates: const [GlassLocalizationsDelegate()],
    builder: (context, child) => prism.ViewScope(
      size: MediaQuery.sizeOf(context),
      isMobile: true,
      child: child!,
    ),
    home: Builder(
      builder: (context) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: Align(
            alignment: Alignment.topCenter,
            child: AttachmentStrip(alignEnd: true, items: items),
          ),
        );
      },
    ),
  );
}

void main() {
  testWidgets(
    'Photo opens full screen, keeps caption outside zoom, then closes',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final bytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAABwAAAAOCAIAAACzcetTAAAAHElEQVR4nGN8U5HDQG3ARHUTRw0dNXTU0BFrKACv8gHs9lZkUgAAAABJRU5ErkJggg==',
      );
      const name = '千灯湖夜景.png';
      final photo = PlatformFile(name: name, size: bytes.length, bytes: bytes);
      await tester.pumpWidget(_host([(name: name, draft: photo, saved: null)]));
      await tester.pumpAndSettle();
      final opener = find.byKey(const ValueKey(('attachment-open', name)));
      expect(opener, findsOneWidget);
      await tester.tap(opener);
      await tester.pumpAndSettle();

      final route = find.byKey(const ValueKey('attachment-image-preview'));
      final zoom = find.byKey(const ValueKey('attachment-image-zoom'));
      final caption = find.byKey(const ValueKey('attachment-image-caption'));
      final close = find.byKey(const ValueKey('attachment-preview-close'));
      expect(tester.getSize(route), const Size(390, 844));
      expect(tester.getCenter(close).dx, greaterThan(338));
      expect(
        tester.getBottomRight(zoom).dy,
        lessThan(tester.getTopLeft(caption).dy),
      );
      expect(tester.widget<Text>(caption).data, name);
      final target = tester.getCenter(zoom);
      Future<void> doubleTap() async {
        await tester.tapAt(target);
        await tester.pump(const Duration(milliseconds: 58));
        await tester.tapAt(target);
        await tester.pumpAndSettle();
      }

      final controller = tester
          .widget<InteractiveViewer>(zoom)
          .transformationController!;
      expect(controller.value.getMaxScaleOnAxis(), 1);
      await doubleTap();
      expect(controller.value.getMaxScaleOnAxis(), greaterThan(2));
      await doubleTap();
      expect(controller.value.getMaxScaleOnAxis(), 1);

      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(route, findsNothing);
      expect(opener, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Historical non-local files stay static and describe their type',
    (tester) async {
      await tester.pumpWidget(
        _host([
          (name: '手册.pdf', draft: null, saved: null),
          (name: '分组.xlsx', draft: null, saved: null),
          (name: '地图.png', draft: null, saved: null),
        ]),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey(('attachment-static', '手册.pdf'))),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey(('attachment-open', '手册.pdf'))),
        findsNothing,
      );
      expect(find.text('PDF'), findsOneWidget);
      expect(find.text('Excel'), findsOneWidget);
      expect(find.text('PNG'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(find.text('分享文件'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Local draft text opens single file sheet and is previewed literally',
    (tester) async {
      final bytes = Uint8List.fromList(
        utf8.encode('<img src="https://example.invalid/a.png">'),
      );
      const name = '讨论纪要.md';
      final file = PlatformFile(name: name, size: bytes.length, bytes: bytes);
      await tester.pumpWidget(_host([(name: name, draft: file, saved: null)]));
      await tester.pumpAndSettle();
      expect(
        find.text('Markdown · ' + bytes.length.toString() + ' B'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey(('attachment-open', name))));
      await tester.pumpAndSettle();
      expect(
        find.text('<img src="https://example.invalid/a.png">'),
        findsOneWidget,
      );
      expect(find.byType(Image), findsNothing);
      expect(find.text('分享文件'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭附件'));
      await tester.pumpAndSettle();
      expect(find.text('分享文件'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}

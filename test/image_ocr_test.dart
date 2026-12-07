import 'package:deepseek_glass/services/image_ocr.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'native OCR coordinates are constrained and map to their exact crop',
    () {
      final line = OcrLine.decode({
        'text': ' 多版本并发控制 ',
        'rect': [.1, .2, .7, .5],
      })!;
      expect(line.text, '多版本并发控制');
      final global = line.imageBounds(const Rect.fromLTWH(.2, .4, .5, .4));
      expect(global.left, closeTo(.25, .0001));
      expect(global.top, closeTo(.48, .0001));
      expect(global.right, closeTo(.55, .0001));
      expect(global.bottom, closeTo(.60, .0001));
      expect(
        OcrLine.decode({
          'text': '越界',
          'rect': [-.1, 0, 1, 1],
        }),
        isNull,
      );
      expect(
        OcrLine.decode({
          'text': '无面积',
          'rect': [0, 0, 0, 1],
        }),
        isNull,
      );
      expect(
        OcrLine.decode({
          'text': '非数字',
          'rect': [0, 0, double.nan, 1],
        }),
        isNull,
      );
    },
  );

  test(
    'explicit local recognition sends pixels only via Android channel',
    () async {
      const channel = MethodChannel('glassseek/android');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(channel, null);
      });
      final png = Uint8List.fromList([137, 80, 78, 71]);
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (method) async {
        calls++;
        expect(method.method, 'recognizeLocalImage');
        expect((method.arguments as Map).keys, ['png']);
        expect((method.arguments as Map)['png'], png);
        return [
          {
            'text': '原文',
            'rect': [.1, .2, .3, .4],
          },
        ];
      });
      const recognition = LocalImageRecognition();
      expect(await recognition.recognize(Uint8List(0)), isEmpty);
      expect(calls, 0);
      expect((await recognition.recognize(png)).single.text, '原文');
      expect(calls, 1);
    },
  );
}

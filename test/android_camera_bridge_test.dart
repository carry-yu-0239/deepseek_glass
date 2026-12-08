import 'package:deepseek_glass/services/android_bridge.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('glassseek/android');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test(
    'camera returns a JPEG platform file for the existing attachment flow',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'capturePhoto');
        return {
          'name': 'IMG_20261205_103300.jpg',
          'path':
              '/data/user/0/com.carryyu.glassseek.deepseek_glass/cache/glassseek-camera/photo-1.jpg',
          'size': 685622,
        };
      });
      final photo = await AndroidBridge.capturePhoto();
      expect(photo?.extension, 'jpg');
      expect(photo?.path, endsWith('glassseek-camera/photo-1.jpg'));
      expect(photo?.size, 685622);
    },
  );

  test('cancelling camera does not create an attachment', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    expect(await AndroidBridge.capturePhoto(), isNull);
  });

  test('rejects oversized or malformed camera output', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'name': 'IMG_20261205.jpg',
        'path': '/cache/photo.jpg',
        'size': 64 * 1024 * 1024 + 1,
      },
    );
    await expectLater(
      AndroidBridge.capturePhoto(),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'CAMERA_ERROR'),
      ),
    );
  });

  test(
    'does not invoke the Android camera handler on other platforms',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      messenger.setMockMethodCallHandler(channel, (_) async {
        fail('must not invoke the Android camera');
      });
      expect(await AndroidBridge.capturePhoto(), isNull);
    },
  );
}

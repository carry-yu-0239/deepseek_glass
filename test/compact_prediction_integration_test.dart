import 'dart:convert';

import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/models/usage.dart';
import 'package:deepseek_glass/services/prompt_prediction.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:shared_preferences/shared_preferences.dart';

class _PredictionStore extends LocalStore {
  @override
  Future<String?> readApiKey() async => 'sk-widget-fixture';

  @override
  Future<GenerationSettings> readGenerationSettings() async =>
      const GenerationSettings(
        predictions: true,
        predictionDisclosureVersion:
            GenerationSettings.currentPredictionDisclosure,
      );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  void size(WidgetTester tester, Size size) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.view.resetViewPadding);
    addTearDown(tester.view.resetPadding);
  }

  testWidgets('landscape phone keeps one workspace and a compact composer', (
    tester,
  ) async {
    size(tester, const Size(915, 412));
    tester.view.padding = const FakeViewPadding(left: 28, bottom: 12);
    tester.view.viewPadding = const FakeViewPadding(left: 28, bottom: 12);
    await tester.pumpWidget(buildGlassSeekApp(liquidGlass: null));
    await tester.pumpAndSettle();

    final input = find.byKey(const ValueKey('composer-input'));
    final send = find.byKey(const ValueKey('send-stop'));
    final edge = find.byKey(const ValueKey('dock-content-edge'));
    final dock = find.byType(prism.FloatingNavigationBar);
    expect(find.byKey(const ValueKey('tablet-history-pane')), findsNothing);
    expect(dock, findsOneWidget);
    expect(tester.getCenter(input).dy, closeTo(tester.getCenter(send).dy, 1));
    expect(
      tester.getBottomLeft(edge).dy,
      closeTo(tester.getTopLeft(dock).dy, .5),
    );
    final appBar = tester.widget<prism.AppBar>(find.byType(prism.AppBar).first);
    expect(appBar.systemOverlayStyle?.systemNavigationBarColor?.a, 0);
    expect(
      appBar.systemOverlayStyle?.systemNavigationBarContrastEnforced,
      false,
    );

    await tester.enterText(input, '草稿');
    tester.view.viewInsets = const FakeViewPadding(bottom: 186);
    await tester.pumpAndSettle();
    expect(dock, findsNothing);
    expect(tester.getBottomLeft(input).dy, lessThan(412 - 186));
    expect(tester.widget<prism.TextField>(input).controller?.text, '草稿');

    tester.view.viewInsets = const FakeViewPadding();
    tester.view.physicalSize = const Size(1024, 768);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tablet-history-pane')), findsOneWidget);
    expect(tester.widget<prism.TextField>(input).controller?.text, '草稿');
    expect(tester.takeException(), isNull);
  });

  testWidgets('typing in a fresh chat renders Flash prediction above draft', (
    tester,
  ) async {
    size(tester, const Size(390, 844));
    final requests = <Map<String, dynamic>>[];
    final storage = _PredictionStore();
    await tester.pumpWidget(
      buildGlassSeekApp(
        liquidGlass: null,
        store: storage,
        predictionFactory: () => PromptPredictionController(
          debounce: const Duration(milliseconds: 200),
          minimumInterval: Duration.zero,
          client: PromptPredictionClient(
            client: MockClient((request) async {
              requests.add(jsonDecode(request.body) as Map<String, dynamic>);
              return http.Response.bytes(
                utf8.encode(
                  jsonEncode({
                    'usage': {
                      'prompt_tokens': 30,
                      'prompt_cache_hit_tokens': 0,
                      'completion_tokens': 3,
                    },
                    'choices': [
                      {
                        'finish_reason': 'stop',
                        'message': {'content': '一下动态规划'},
                      },
                    ],
                  }),
                ),
                200,
              );
            }),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final input = find.byKey(const ValueKey('composer-input'));
    await tester.enterText(input, '请');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.enterText(input, '请讲');
    await tester.pump(const Duration(milliseconds: 100));
    expect(requests, isEmpty);
    await tester.pump(const Duration(milliseconds: 110));
    await tester.pumpAndSettle();
    expect(requests, hasLength(1));
    final usage = storage.usageLedger.forPurpose(
      DeepSeekUsagePurpose.prediction,
    );
    expect(usage.requests, 1);
    expect(usage.total, 33);
    expect(requests.single['model'], 'deepseek-flash');
    expect(requests.single['thinking'], {'type': 'disabled'});
    final prediction = find.byKey(const ValueKey('prompt-prediction'));
    expect(prediction, findsOneWidget);
    expect(
      tester.getBottomLeft(prediction).dy,
      lessThanOrEqualTo(tester.getTopLeft(input).dy),
    );
    final field = tester.widget<prism.TextField>(input);
    expect(field.controller?.text, '请讲');
    await tester.tap(prediction);
    await tester.pumpAndSettle();
    expect(field.controller?.text, startsWith('请讲'));
    expect(field.controller?.text.length, greaterThan(2));
    expect(requests, hasLength(1));
    expect(tester.takeException(), isNull);
  });
}

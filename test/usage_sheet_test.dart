import 'dart:convert';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/l10n.dart';
import 'package:deepseek_glass/models/usage.dart';
import 'package:deepseek_glass/screens/usage_sheet.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

void main() {
  testWidgets('opens balance and durable usage in a Prism sheet', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 780);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final stamp = DateTime.utc(2026, 12, 3, 1, 1);
    final recorded = DeepSeekUsage([
      DeepSeekUsageRecord(
        id: 'fork-safe-id',
        model: 'deepseek-flash',
        startedAt: stamp,
        reportedAt: stamp,
        uncachedInput: 100,
        output: 50,
        complete: true,
      ),
    ]);
    var calls = 0;
    await tester.pumpWidget(
      prism.PrismApp(
        localizationsDelegates: const [GlassLocalizationsDelegate()],
        builder: (context, child) => prism.ViewScope(
          size: const Size(360, 780),
          isMobile: true,
          child: child ?? const SizedBox.shrink(),
        ),
        home: Builder(
          builder: (context) => prism.PrismScaffold(
            bar: const PreferredSize(
              preferredSize: Size.zero,
              child: SizedBox.shrink(),
            ),
            body: Center(
              child: prism.TextButton(
                child: const Text('查看用量'),
                onPressed: () => showUsageSheet(
                  context,
                  apiKey: 'fixture',
                  records: [recorded, recorded],
                  clientFactory: () => DeepSeekClient(
                    client: MockClient((request) async {
                      calls++;
                      expect(
                        request.headers['Authorization'],
                        'Bearer fixture',
                      );
                      return http.Response(
                        jsonEncode({
                          'is_available': true,
                          'balance_infos': [
                            {
                              'currency': 'CNY',
                              'total_balance': '9.99',
                              'granted_balance': '0.99',
                              'topped_up_balance': '9.00',
                            },
                          ],
                        }),
                        200,
                      );
                    }),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看用量'));
    await tester.pumpAndSettle();
    expect(find.text('用量与余额'), findsOneWidget);
    expect(find.text('9.99'), findsOneWidget);
    expect(find.text('150'), findsOneWidget);
    expect(find.text('¥0.000600'), findsOneWidget);
    await tester.tap(find.text('刷新'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(tester.takeException(), isNull);
  });
}

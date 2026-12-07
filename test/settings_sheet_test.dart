import 'dart:async';

import 'package:deepseek_glass/l10n.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/screens/settings_sheet.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

const _bar = ValueKey('settings-actions');
const _appearance = ValueKey('settings-appearance');
const _usage = ValueKey('settings-usage');
const _save = ValueKey('settings-save');

Widget _settings({
  required VoidCallback onAppearance,
  required VoidCallback onUsage,
  required ValueChanged<GenerationSettings> onSave,
  Future<void> Function(GenerationSettings)? write,
  double scale = 1,
  bool dialogs = false,
}) => prism.PrismApp(
  localizationsDelegates: dialogs
      ? const [GlassLocalizationsDelegate()]
      : const [],
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(disableAnimations: true, textScaler: TextScaler.linear(scale)),
    child: child!,
  ),
  home: SettingsSheet(
    initialKey: '',
    initial: const GenerationSettings(),
    inline: true,
    onSave: (_, settings) async {
      onSave(settings);
      await write?.call(settings);
    },
    onAppearance: onAppearance,
    onUsage: onUsage,
  ),
);

void _viewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void _inOneToolbar() {
  for (final key in [_appearance, _usage, _save]) {
    expect(
      find.descendant(of: find.byKey(_bar), matching: find.byKey(key)),
      findsOneWidget,
    );
  }
}

void main() {
  test('previous prediction settings require a current disclosure receipt', () {
    final legacy = GenerationSettings.fromJson({'predictions': true});
    expect(legacy.predictions, isFalse);
  });

  testWidgets(
    'enabling remote prediction requires explicit disclosure and save',
    (tester) async {
      _viewport(tester, const Size(650, 1050));
      final saved = <GenerationSettings>[];
      await tester.pumpWidget(
        _settings(
          onAppearance: () {},
          onUsage: () {},
          onSave: saved.add,
          dialogs: true,
        ),
      );
      await tester.pumpAndSettle();
      final toggle = find.byWidgetPredicate(
        (widget) => widget is prism.Switch && widget.semanticLabel == '提示词预测',
      );
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text('启用远程提示词预测？'), findsOneWidget);
      expect(find.textContaining('未发送草稿'), findsOneWidget);
      expect(find.textContaining('API 用量'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.widget<prism.Switch>(toggle).value, isFalse);
      expect(saved, isEmpty);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.tap(find.text('启用预测'));
      await tester.pumpAndSettle();
      expect(tester.widget<prism.Switch>(toggle).value, isTrue);
      expect(saved, isEmpty);
      await tester.tap(find.byKey(_save));
      await tester.pumpAndSettle();
      expect(saved.single.predictions, isTrue);
      expect(
        GenerationSettings.fromJson(saved.single.toJson()).predictions,
        isTrue,
      );
    },
  );

  testWidgets('text edits invalidate the saved status', (tester) async {
    _viewport(tester, const Size(650, 1050));
    final saved = <GenerationSettings>[];
    await tester.pumpWidget(
      _settings(onAppearance: () {}, onUsage: () {}, onSave: saved.add),
    );
    final tokens = find.byKey(const ValueKey('max-tokens'));
    await tester.enterText(tokens, '1234');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_save));
    await tester.pumpAndSettle();
    expect(saved.single.maxTokens, 1234);
    expect(find.text('已保存'), findsOneWidget);
    await tester.enterText(tokens, '2345');
    await tester.pumpAndSettle();
    expect(find.text('已保存'), findsNothing);
    expect(find.text('未保存'), findsOneWidget);
    await tester.enterText(tokens, '1234');
    await tester.pumpAndSettle();
    expect(find.text('已保存'), findsOneWidget);

    final key = find.byKey(const ValueKey('api-key'));
    await tester.ensureVisible(key);
    await tester.enterText(key, 'never-transmitted-test-key');
    await tester.pumpAndSettle();
    expect(find.text('未保存'), findsOneWidget);
    expect(find.text('已保存'), findsNothing);
    await tester.enterText(key, '');
    await tester.pumpAndSettle();
    expect(find.text('已保存'), findsOneWidget);

    final system = find.byKey(const ValueKey('system-instruction'));
    await tester.ensureVisible(system);
    await tester.enterText(system, '响应约定');
    await tester.pumpAndSettle();
    expect(find.text('未保存'), findsOneWidget);
    expect(find.text('已保存'), findsNothing);
  });

  testWidgets('a save confirms its captured values, not later keyboard edits', (
    tester,
  ) async {
    _viewport(tester, const Size(650, 1050));
    final persisted = <GenerationSettings>[];
    final pending = Completer<void>();
    await tester.pumpWidget(
      _settings(
        onAppearance: () {},
        onUsage: () {},
        onSave: persisted.add,
        write: (_) => pending.future,
      ),
    );
    final field = find.byKey(const ValueKey('max-tokens'));
    await tester.enterText(field, '1000');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_save));
    await tester.pump();
    expect(find.text('保存中…'), findsOneWidget);
    tester.widget<prism.TextField>(field).controller!.text = '2000';
    pending.complete();
    await tester.pumpAndSettle();
    expect(persisted.single.maxTokens, 1000);
    expect(find.text('已保存'), findsNothing);
    expect(find.text('未保存'), findsOneWidget);
    expect(tester.widget<prism.TextField>(field).controller!.text, '2000');
  });

  testWidgets('modal Back protects an unsaved settings draft', (tester) async {
    _viewport(tester, const Size(650, 1050));
    await tester.pumpWidget(
      prism.PrismApp(
        localizationsDelegates: const [GlassLocalizationsDelegate()],
        builder: (context, child) => prism.ViewScope(
          size: MediaQuery.sizeOf(context),
          isMobile: false,
          child: child!,
        ),
        home: Builder(
          builder: (context) => prism.TextButton(
            onPressed: () => prism.showFormSheet<void>(
              context: context,
              builder: (_) => SettingsSheet(
                initialKey: '',
                initial: const GenerationSettings(),
                onSave: (_, _) async {},
              ),
            ),
            child: const Text('打开设置'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开设置'));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('max-tokens'));
    await tester.ensureVisible(field);
    await tester.enterText(field, '4321');
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放弃未保存的设置？'), findsOneWidget);
    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
    expect(tester.widget<prism.TextField>(field).controller!.text, '4321');

    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃更改'));
    await tester.pumpAndSettle();
    expect(field, findsNothing);
  });

  testWidgets(
    'settings actions stay grouped and functional as settings scroll',
    (tester) async {
      _viewport(tester, const Size(390, 435));
      var appearances = 0;
      var usage = 0;
      var saves = 0;
      await tester.pumpWidget(
        _settings(
          onAppearance: () => appearances++,
          onUsage: () => usage++,
          onSave: (_) => saves++,
        ),
      );
      await tester.pumpAndSettle();

      final field = find.byKey(const ValueKey('max-tokens'));
      await tester.ensureVisible(field);
      await tester.enterText(field, '123');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();

      _inOneToolbar();
      final top = tester.getTopLeft(find.byKey(_bar)).dy;
      for (final key in [_appearance, _usage]) {
        expect(
          tester.getCenter(find.byKey(key)).dy,
          closeTo(tester.getCenter(find.byKey(_save)).dy, 2),
        );
      }

      await tester.dragFrom(const Offset(188, 365), const Offset(0, -245));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byKey(_bar)).dy, closeTo(top, 1));

      await tester.tap(find.byKey(_appearance));
      await tester.tap(find.byKey(_usage));
      await tester.tap(find.byKey(_save));
      await tester.pumpAndSettle();
      expect((appearances, usage, saves), (1, 1, 1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('toolbar wraps at narrow widths with larger text', (
    tester,
  ) async {
    _viewport(tester, const Size(230, 490));
    await tester.pumpWidget(
      _settings(
        scale: 2.1,
        onAppearance: () {},
        onUsage: () {},
        onSave: (_) {},
      ),
    );
    await tester.pumpAndSettle();
    _inOneToolbar();

    final locations = [
      for (final key in [_appearance, _usage, _save])
        tester.getCenter(find.byKey(key)).dy.round(),
    ];
    expect(locations.toSet().length, greaterThan(1));
    expect(tester.takeException(), isNull);
  });
}

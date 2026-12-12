import 'package:deepseek_glass/models/document_location.dart';
import 'package:deepseek_glass/services/study_map.dart';
import 'package:deepseek_glass/services/study.dart';
import 'package:deepseek_glass/services/project_retrieval.dart';
import 'package:deepseek_glass/models/workspace.dart';
import 'package:deepseek_glass/storage/workspace_store.dart';
import 'dart:async';
import 'dart:io';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/classroom.dart';
import 'package:deepseek_glass/models/classroom_audio_job.dart';
import 'package:deepseek_glass/services/classroom_audio.dart';
import 'package:deepseek_glass/storage/classroom_audio_job_store.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/storage/classroom_store.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/ui/message_bubble.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

void main() {
  test('moving a source lesson revokes an existing desk reference', () async {
    final sessions = (await _CourseMemory().readSessions()).sessions;
    final rooms = _Lessons();
    final files = _CourseFiles();
    final course = StudyCourse(
      owner: sessions.first,
      project: (await files.read()).projects.first,
      frozen: await rooms.read('two'),
      sessions: () => sessions,
      allowed: () => true,
      files: () => [],
      rooms: rooms,
      index: ProjectRetrieval(files, rooms),
      savedAnswers: () => [],
    );
    final previous = sessions[1];
    final ref = course.passages(previous, await rooms.read('one')).first.key;
    expect((await course.resolve(ref))?.raw, contains('栈帧'));
    previous.projectId = 'other';
    expect(await course.resolve(ref), isNull);
  });

  for (final size in [const Size(340, 740), const Size(1024, 520)]) {
    testWidgets(
      'answer desk $size retains draft, position and verified references',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        FlutterSecureStorage.setMockInitialValues({});
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetViewInsets);
        final rooms = _Lessons();
        final captured =
            <({List<ChatMessage> history, GenerationSettings settings})>[];
        await tester.pumpWidget(
          buildGlassSeekApp(
            liquidGlass: null,
            store: _CourseMemory(withAnswer: true),
            workspaceStore: _CourseFiles(),
            classroomStore: rooms,
            clientFactory: () => _Client(captured),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(Finder target) async {
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        const channel = MethodChannel('glassseek/android');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final events = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method.startsWith('classroom')) events.add(call.method);
          if (call.method == 'classroomTake' || call.method == 'classroomStop')
            return {'chunks': [], 'ended': call.method == 'classroomStop'};
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        if (size.width < 400) {
          await tap(find.text('课堂'));
          await tap(find.byKey(const ValueKey('classroom-start')));
          expect(events, contains('classroomStart'));
          await tap(find.byTooltip('关闭'));
        }
        final input = find.byKey(const ValueKey('composer-input'));
        await tester.enterText(input, '下一问草稿');
        await tester.pumpAndSettle();
        final entry = find.text('查找相关资料');
        await tester.ensureVisible(entry);
        await tester.pumpAndSettle();
        // Scroll back from the live edge to a reading position.
        await tester.dragFrom(
          Offset(size.width * .6, 140),
          const Offset(0, 65),
        );
        await tester.pumpAndSettle();
        final before = tester.getTopLeft(entry);
        await tester.tap(entry);
        await tester.pumpAndSettle();
        expect(find.textContaining('课外'), findsNothing);
        if (size.width < 400) {
          tester.platformDispatcher.textScaleFactorTestValue = 1.5;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          tester.view.viewInsets = const FakeViewPadding(bottom: 240);
          await tester.pumpAndSettle();
        }
        for (final label in ['第一课 · 约', '第 7 页']) {
          await tap(find.textContaining(label));
          await tap(find.text('返回资料对照'));
        }
        if (size.width > 400) {
          rooms.changed = true;
          await tap(find.text('保存问题 · 3 条引用'));
          expect(find.text('来源已失效'), findsOneWidget);
          expect(await StudyMap('cs').load(), isEmpty);
        } else {
          await tap(find.text('移除引用').last);
        }
        await tap(find.text('保存问题 · 2 条引用'));
        final map = StudyMap('cs');
        expect((await map.load()).single.sources, hasLength(2));
        await tap(find.text('移除引用').first);
        expect((await map.load()).single.sources, hasLength(1));
        expect(await StudyMap('other').load(), isEmpty);
        if (size.width < 400) {
          tester.view.resetViewInsets();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
          await tester.pumpAndSettle();
        }
        await tap(find.text('返回聊天'));
        expect(tester.getTopLeft(entry).dy, closeTo(before.dy, 1));
        expect(tester.widget<prism.TextField>(input).controller!.text, '下一问草稿');
        expect(captured, isEmpty);
        if (size.width < 400) {
          expect(events, isNot(contains('classroomStop')));
          await tap(find.text('课堂 · 录音中'));
          await tap(find.byKey(const ValueKey('classroom-stop')));
          expect(events, contains('classroomStop'));
        }
      },
    );
  }

  testWidgets(
    'study through classroom resolves two lessons and slide, revokes stale originals',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final captured =
          <({List<ChatMessage> history, GenerationSettings settings})>[];
      final rooms = _Lessons();
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: _CourseMemory(),
          workspaceStore: _CourseFiles(),
          classroomStore: rooms,
          clientFactory: () => _Client(captured),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap(find.text('课堂'));
      await tap(find.text('查找这段的相关资料'));
      expect(find.text('计组 · 资料对照'), findsOneWidget);
      expect(captured, isEmpty);
      for (final label in ['第一课 · 约', '第二课 · 约', '第 7 页']) {
        await tap(find.textContaining(label));
        expect(find.textContaining(label), findsWidgets);
        await tap(find.text('返回资料对照'));
      }
      rooms.append = true;
      await tap(find.text('用 Flash 解释并举例'));
      final call = captured.single;
      expect(call.settings.thinking, isFalse);
      expect(call.settings.maxTokens, 400);
      expect(call.settings.model, 'deepseek-flash');
      expect(call.history.single.content, contains('栈帧'));
      expect(call.history.single.content, isNot(contains('课外')));
      expect(call.history.single.content, isNot(contains('新增')));
      await tap(find.text('标记到复习清单'));
      await tap(find.text('编辑'));
      await tester.enterText(
        find.byKey(const ValueKey('study-title')),
        'CALL 返回地址与栈帧',
      );
      await tap(find.text('保存笔记'));
      await tap(find.text('课程提问'));
      await tap(find.text('本地检索'));
      await tap(find.text('复习清单 · 查看'));
      expect(find.text('CALL 返回地址与栈帧'), findsOneWidget);
      expect(find.text('课堂答复'), findsOneWidget);
      await tap(find.text('练习 · 返回地址'));
      await tap(find.text('看提示'));
      await tap(find.text('105'));
      expect(find.textContaining('提示后答对'), findsOneWidget);
      await tap(find.text('105'));
      expect(find.textContaining('重做答对'), findsOneWidget);
      expect(find.textContaining('独立答对 0/4'), findsOneWidget);
      await tap(find.text('换一题'));
      await tap(find.text('242'));
      expect(find.textContaining('独立答对 1/4 · 待复习'), findsOneWidget);
      await tap(find.text('换一题'));
      await tap(find.text('516'));
      expect(find.textContaining('独立答对 2/4'), findsOneWidget);
      rooms.changed = true;
      await tap(find.textContaining('第一课 · 约'));
      expect(find.text('来源已失效'), findsOneWidget);
      rooms.deleted = true;
      await tap(find.textContaining('第 7 页'));
      expect(find.text('来源已失效'), findsOneWidget);
    },
  );
  testWidgets('classroom continuation keeps the verified context and prefix', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final captured =
        <({List<ChatMessage> history, GenerationSettings settings})>[];
    final prefixes = <ChatMessage?>[];
    await tester.pumpWidget(
      buildGlassSeekApp(
        liquidGlass: null,
        store: _Memory(),
        classroomStore: _Classroom(),
        clientFactory: () =>
            _Client(captured, firstStop: 'max_tokens', prefixes: prefixes),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('composer-input')),
      '异步总线怎么握手？',
    );
    await tester.tap(find.byKey(const ValueKey('send-stop')));
    await tester.pumpAndSettle();
    final original = captured.single.history.last.blocks.last['text'];
    final button = find.text('继续生成');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(captured, hasLength(2));
    expect(prefixes.map((entry) => entry?.content), [null, '课堂答复']);
    expect(captured.last.history.last.blocks.last['text'], original);
  });

  testWidgets(
    'retry and edit reuse the exact classroom snapshot across restart',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final captured =
          <({List<ChatMessage> history, GenerationSettings settings})>[];
      final store = _Memory();
      Future<void> reopen(ClassroomStore source) async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await tester.pumpWidget(
          buildGlassSeekApp(
            liquidGlass: null,
            store: store,
            classroomStore: source,
            clientFactory: () => _Client(captured),
          ),
        );
        await tester.pumpAndSettle();
      }

      await reopen(_Classroom());
      await tester.enterText(
        find.byKey(const ValueKey('composer-input')),
        '异步总线怎么握手？',
      );
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      await tester.pumpAndSettle();
      final first = captured.single.history.last.blocks.last['text'];
      expect(first, contains('请求应答'));

      await reopen(_ChangedClassroom());
      final retry = find.byTooltip('重新生成');
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(captured, hasLength(2));
      expect(captured.last.history.last.blocks.last['text'], first);
      expect(
        captured.last.history.last.blocks.last['text'],
        isNot(contains('后来新增')),
      );

      await reopen(_ChangedClassroom());
      final edit = find.byTooltip('编辑提问');
      await tester.ensureVisible(edit);
      await tester.tap(edit);
      await tester.pumpAndSettle();
      final dialogInput = find.byType(prism.TextField).last;
      await tester.enterText(dialogInput, '异步总线握手的作用是什么？');
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(captured, hasLength(3));
      expect(captured.last.history.last.content, '异步总线握手的作用是什么？');
      expect(captured.last.history.last.blocks.last['text'], first);

      await reopen(_ChangedClassroom(replaceOriginal: true));
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(
        captured,
        hasLength(3),
        reason:
            'Same ID with different raw content is no longer the same evidence',
      );
      expect(find.text('原课堂来源不可用，请重新提问'), findsOneWidget);
    },
  );

  testWidgets('recent locks a quote before another transcript arrives', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final store = _Memory();
    store.session.hasClassroomRecord = true;
    final room = _AppendingRoom();
    final captured =
        <({List<ChatMessage> history, GenerationSettings settings})>[];
    await tester.pumpWidget(
      buildGlassSeekApp(
        liquidGlass: null,
        store: store,
        classroomStore: room,
        clientFactory: () => _Client(captured),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('刚才没听懂'));
    await tester.pumpAndSettle();
    expect(captured, isEmpty);
    room.append = true;
    await tester.tap(find.byKey(const ValueKey('send-stop')));
    await tester.pumpAndSettle();
    expect(captured, hasLength(1));
    final q = store.session.messages.first;
    expect(q.classroomQuotes.single.snippetId, 'C1');
    expect(
      q.classroomManifest!.excerpts.where((e) => e.explicit).single.range.text,
      contains('公共时钟'),
    );
  });

  testWidgets('collects multiple scoped quotes and sends without typing', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final captured =
        <({List<ChatMessage> history, GenerationSettings settings})>[];
    final store = _Memory();
    await tester.pumpWidget(
      buildGlassSeekApp(
        liquidGlass: null,
        store: store,
        classroomStore: _Classroom(),
        clientFactory: () => _Client(captured),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap(find.text('课堂'));
    await tap(find.byKey(const ValueKey('classroom-quote-C1')));
    await tap(find.text('课堂资料'));
    await tap(find.byKey(const ValueKey('classroom-inspect-D1')));
    await tap(find.byKey(const ValueKey('classroom-quote-D1.1')));
    expect(find.text('已选 2/5'), findsOneWidget);
    await tap(find.byKey(const ValueKey('classroom-use-quotes')));
    expect(find.byTooltip('移除课堂引用'), findsNWidgets(2));
    final focus = tester
        .widget<prism.TextField>(find.byKey(const ValueKey('composer-input')))
        .focusNode!;
    expect(focus.hasFocus, isFalse);
    await tap(find.byKey(const ValueKey('send-stop')));
    final question = store.session.messages.first;
    expect(question.content, '请解释我选中的内容');
    expect(question.classroomQuotes.map((quote) => quote.snippetId), [
      'C1',
      'D1.1',
    ]);
    expect(question.classroomInput?.citations, {'C1', 'D1.1'});
    final reopened = ChatMessage.fromJson(question.toJson());
    final recorded = reopened.classroomManifest!;
    expect(recorded.citations, {'C1', 'D1.1'});
    expect(recorded.taskPreset, 'quote_explain');
    expect(
      recorded.excerpts.every(
        (entry) => entry.explicit && entry.range.sourceHash != null,
      ),
      isTrue,
    );
    expect(
      store.session.messages.last.classroomManifest?.citations,
      recorded.citations,
    );

    final wire = captured.single.history.single.blocks.last['text'] as String;
    expect(wire, contains('公共时钟定义'));
    expect(wire, contains('请求应答'));
    expect(RegExp('"selected":true').allMatches(wire), hasLength(2));
    expect(find.byTooltip('移除课堂引用'), findsNothing);
    expect(find.text('引用 D1.1'), findsOneWidget);
    await tap(find.text('引用 D1.1'));
    expect(find.text('[D1.1] 总线讲义.txt · 摘录 1'), findsOneWidget);
    expect(find.text('异步总线通过请求应答进行握手。'), findsOneWidget);
  });

  testWidgets('classroom follow-ups resolve their prior topic locally', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final captured =
        <({List<ChatMessage> history, GenerationSettings settings})>[];
    await tester.pumpWidget(
      buildGlassSeekApp(
        liquidGlass: null,
        store: _Memory(),
        classroomStore: _Classroom(),
        clientFactory: () => _Client(captured),
      ),
    );
    await tester.pumpAndSettle();
    Future<String> ask(String text) async {
      await tester.enterText(
        find.byKey(const ValueKey('composer-input')),
        text,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      await tester.pumpAndSettle();
      final wire = captured.last.history.last;
      return wire.blocks.isEmpty
          ? wire.content
          : wire.blocks.last['text'] as String;
    }

    expect(await ask('异步总线怎么握手？'), contains('请求应答'));
    expect(await ask('那为什么要这样设计？'), contains('请求应答'));
    expect(captured.last.history.last.content, '那为什么要这样设计？');
    expect(await ask('讲一个企鹅的笑话'), isNot(contains('请求应答')));
    expect(captured.last.settings.system, isNot(contains('GlassSeek 的课堂学习助教')));
    expect(captured.last.history.single.classroomInput, isNull);
    expect(
      captured.last.history.single.toApiJson().toString(),
      isNot(contains('课堂资料')),
    );
  });

  testWidgets(
    'classroom context is current-turn data, not a system instruction or old attachment',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final captured =
          <({List<ChatMessage> history, GenerationSettings settings})>[];
      final store = _Memory();
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: store,
          classroomStore: _Classroom(),
          clientFactory: () => _Client(captured),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('课堂'), findsOneWidget);
      await tester.tap(find.text('课堂'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('引用').first);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('classroom-use-quotes')));
      await tester.pumpAndSettle();
      expect(find.byTooltip('移除课堂引用'), findsOneWidget);
      final input = find.byKey(const ValueKey('composer-input'));
      final focus = tester.widget<prism.TextField>(input).focusNode!;
      expect(
        focus.hasFocus,
        isFalse,
        reason: 'Selecting a quote does not edit.',
      );
      await tester.enterText(input, '同步总线为什么需要公共时钟？');
      expect(focus.hasFocus, isTrue);
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      await tester.pumpAndSettle();
      expect(captured, hasLength(1));
      expect(
        focus.hasFocus,
        isFalse,
        reason: 'An accepted mobile send ends editing.',
      );
      final first = captured.first;
      final evidence = first.history.last.blocks.last['text'] as String;
      expect(evidence, contains('"selected":true'));
      expect(evidence, contains('公共时钟定义'));
      expect(first.settings.system, contains('课堂'));
      expect(first.settings.system, isNot(contains('公共时钟定义')));
      expect(first.settings.search, isFalse);
      expect(store.session.messages.first.content, '同步总线为什么需要公共时钟？');
      expect(store.session.messages.first.blocks, isEmpty);
      expect(find.byTooltip('移除课堂引用'), findsNothing);
      await tester.enterText(input, '异步总线怎么握手？');
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      await tester.pumpAndSettle();
      expect(captured, hasLength(2));
      expect(captured.last.history, hasLength(1));
      expect(
        captured.last.history.single.blocks.last['text'],
        contains('请求应答'),
      );
    },
  );

  testWidgets(
    'a stale start after going to background never restarts classroom audio',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      const channel = MethodChannel('glassseek/android');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final permission = Completer<void>();
      final methods = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method.startsWith('classroom')) methods.add(call.method);
        if (call.method == 'classroomStart') {
          await permission.future;
        }
        if (call.method == 'classroomStop' || call.method == 'classroomTake') {
          return {'chunks': [], 'ended': true};
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: _Memory(),
          classroomStore: _Classroom(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('课堂'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('继续转写'));
      await tester.pump();
      expect(methods, ['classroomStart']);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(methods, ['classroomStart', 'classroomStop']);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      permission.complete();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(methods, ['classroomStart', 'classroomStop']);
      expect(find.text('已暂停'), findsOneWidget);
    },
  );
  testWidgets('classroom resumes retained audio only on explicit user action', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final root = Directory.systemTemp.createTempSync('classroom-resume-');
    addTearDown(() => root.deleteSync(recursive: true));
    final file = File('${root.path}/native.wav')
      ..writeAsBytesSync(Uint8List(32044)..[44] = 47);
    final started = DateTime.now().subtract(const Duration(seconds: 4)).toUtc();
    final job = AudioJob(
      classroomId: 'lecture',
      captureEpoch: 'older',
      captureSeq: 0,
      chunkId: 'native-chunk',
      sampleStart: 0,
      sampleEnd: 16000,
      startedAt: started,
      endedAt: started.add(const Duration(seconds: 1)),
      byteLength: 32044,
      expiresAt: started.add(const Duration(minutes: 15)),
    );
    final jobs = ClassroomAudioJobStore(supportDirectory: () async => root);
    final classroom = ClassroomStore(supportDirectory: () async => root);
    final bridge = _ResumeBridge(job, file, jobs);
    await tester.pumpWidget(
      buildGlassSeekApp(
        liquidGlass: null,
        store: _Memory(),
        classroomStore: classroom,
        classroomAudio: bridge,
        classroomAudioJobs: jobs,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('课堂'));
    await tester.pumpAndSettle();
    expect(bridge.events, isEmpty);
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('classroom-resume-pending')));
      await Future<void>.delayed(const Duration(milliseconds: 120));
    });
    for (var i = 0; i < 30 && find.text('待转录后的原文').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(bridge.events, ['peek', 'ack', 'recognize']);
    expect(find.text('待转录后的原文'), findsOneWidget);
    final snapshot = await tester.runAsync(() => classroom.read('lecture'));
    expect(snapshot?.audioReceipts.single.rawText, '待转录后的原文');
    final outstanding = await tester.runAsync(() => jobs.list('lecture'));
    expect(outstanding, isEmpty);
  });
  testWidgets(
    'viewing classroom neither enables the mode nor writes a record',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _Memory(classroomMode: false);
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: store,
          classroomStore: _Classroom(),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> open() async {
        await tester.tap(find.byKey(const ValueKey('chat-more')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('将对话转为课堂'));
        await tester.pumpAndSettle();
      }

      final baseline = store.writes;
      await open();
      expect(store.session.classroomMode, isFalse);
      expect(store.session.hasClassroomRecord, isFalse);
      expect(store.writes, baseline);
      await tester.tap(find.byKey(const ValueKey('close-classroom')));
      await tester.pumpAndSettle();
      expect(store.writes, baseline);
      await open();
      await tester.tap(find.byKey(const ValueKey('classroom-enable')));
      await tester.pumpAndSettle();
      expect(store.session.classroomMode, isTrue);
      expect(store.session.hasClassroomRecord, isFalse);
      expect(store.writes, greaterThan(baseline));
    },
  );
  testWidgets(
    'ordinary wire history excludes classroom derivatives but local content remains',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _Memory(classroomMode: false);
      store.session.messages.addAll([
        ChatMessage(role: 'user', content: '安全历史'),
        ChatMessage(role: 'assistant', content: '安全回答'),
        ChatMessage(
          role: 'user',
          content: '旧课堂提问',
          classroomEvidence: '不应发送的旧资料',
        ),
        ChatMessage(role: 'assistant', content: '不应发送的课堂派生'),
        ChatMessage(role: 'user', content: '旧版追问'),
        ChatMessage(role: 'assistant', content: '不应发送的间接派生'),
      ]);
      final captured =
          <({List<ChatMessage> history, GenerationSettings settings})>[];
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: store,
          clientFactory: () => _Client(captured),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('重新生成'));
      await tester.pumpAndSettle();
      expect(captured, isEmpty);
      expect(store.session.messages.last.content, '不应发送的间接派生');
      final input = find.byKey(const ValueKey('composer-input'));
      await tester.enterText(input, '普通新问题');
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      await tester.pumpAndSettle();
      expect(captured.single.history.map((m) => m.content), [
        '安全历史',
        '安全回答',
        '普通新问题',
      ]);
      expect(
        store.session.messages.any((m) => m.content == '不应发送的课堂派生'),
        isTrue,
      );
    },
  );

  testWidgets(
    'stale retry and edit callbacks cannot fork an in-flight classroom preparation',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _Memory();
      store.session.messages.addAll([
        ChatMessage(role: 'user', content: '以前的问题'),
        ChatMessage(role: 'assistant', content: '以前的回答'),
      ]);
      final held = _HeldClassroom();
      final captured =
          <({List<ChatMessage> history, GenerationSettings settings})>[];
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: store,
          classroomStore: held,
          clientFactory: () => _Client(captured),
        ),
      );
      await tester.pumpAndSettle();
      final retry = tester
          .widgetList<MessageBubble>(find.byType(MessageBubble))
          .last
          .onRetry!;
      final edit = tester
          .widgetList<MessageBubble>(find.byType(MessageBubble))
          .first
          .onEdit!;
      final input = find.byKey(const ValueKey('composer-input'));
      await tester.enterText(input, '课堂新问题');
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      await tester.pump();
      expect(held.calls, 1);
      retry();
      edit();
      await tester.pump();
      expect(captured, isEmpty);
      expect(find.text('编辑提问'), findsNothing);
      expect(store.session.messages, hasLength(2));
      held.ready.complete(const ClassroomSnapshot());
      await tester.pumpAndSettle();
      expect(captured, hasLength(1));
      expect(store.lastSavedIds, ['lecture']);
      expect(store.session.messages.last.content, '课堂答复');
    },
  );
}

class _Memory extends LocalStore {
  _Memory({bool classroomMode = true})
    : session = ChatSession(id: 'lecture', classroomMode: classroomMode);
  final ChatSession session;
  int writes = 0;
  List<String> lastSavedIds = const [];
  @override
  Future<String?> readApiKey() async => 'class-fixture-key';
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (sessions: [session], activeId: session.id);
  @override
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) async {
    writes++;
    lastSavedIds = sessions.map((session) => session.id).toList();
  }
}

class _Classroom extends ClassroomStore {
  @override
  Future<ClassroomSnapshot> read(String chatId) async => ClassroomSnapshot(
    segments: [
      ClassroomSegment(
        id: 'C1',
        text: '同步总线依靠公共时钟定义操作时间。',
        startedAt: DateTime(2026, 12, 5, 9),
        endedAt: DateTime(2026, 12, 5, 9, 0, 12),
      ),
    ],
    documents: [
      ClassroomDocument(
        id: 'D1',
        name: '总线讲义.txt',
        chunks: const ['异步总线通过请求应答进行握手。'],
        addedAt: DateTime(2026, 12, 5),
      ),
    ],
  );
}

class _AppendingRoom extends _Classroom {
  bool append = false;
  @override
  Future<ClassroomSnapshot> read(String chatId) async {
    final first = await super.read(chatId);
    return ClassroomSnapshot(
      segments: [
        ...first.segments,
        if (append)
          ClassroomSegment(
            id: 'C2',
            text: '后来老师说的另一段',
            startedAt: DateTime(2026, 12, 5, 9, 1),
            endedAt: DateTime(2026, 12, 5, 9, 2),
          ),
      ],
    );
  }
}

class _ChangedClassroom extends _Classroom {
  _ChangedClassroom({this.replaceOriginal = false});
  final bool replaceOriginal;

  @override
  Future<ClassroomSnapshot> read(String chatId) async {
    final original = await super.read(chatId);
    return ClassroomSnapshot(
      segments: original.segments,
      documents: [
        if (!replaceOriginal)
          ...original.documents
        else
          ClassroomDocument(
            id: 'D1',
            name: '总线讲义.txt',
            addedAt: DateTime(2026, 12, 5),
            chunks: const ['同一编号下内容已变更。'],
          ),
        ClassroomDocument(
          id: 'D2',
          name: '追加练习.txt',
          addedAt: DateTime.now(),
          chunks: const ['后来新增：异步总线通过新例子演示请求应答。'],
        ),
      ],
      nextSegment: 2,
      nextDocument: 3,
    );
  }
}

class _Client extends DeepSeekClient {
  _Client(this.captured, {this.firstStop, this.prefixes});
  final List<({List<ChatMessage> history, GenerationSettings settings})>
  captured;
  final String? firstStop;
  final List<ChatMessage?>? prefixes;
  @override
  Stream<String> streamReply({
    required String apiKey,
    required List<ChatMessage> history,
    required bool thinking,
    required bool webSearch,
    GenerationSettings settings = const GenerationSettings(),
    ChatMessage? prefix,
    Future<void>? abortTrigger,
    void Function(List<Map<String, dynamic>> blocks)? onComplete,
    void Function(List<Map<String, dynamic>> blocks)? onProgress,
    void Function(String? reason)? onStop,
  }) async* {
    final first = captured.isEmpty;
    prefixes?.add(prefix);
    captured.add((history: history, settings: settings));
    yield '课堂答复';
    onStop?.call(first ? firstStop ?? 'end_turn' : 'end_turn');
    onComplete?.call([
      {'type': 'text', 'text': '课堂答复'},
    ]);
  }
}

class _ResumeBridge extends ClassroomAudio {
  _ResumeBridge(this.job, this.file, this.jobs);
  final AudioJob job;
  final File file;
  final ClassroomAudioJobStore jobs;
  final events = <String>[];
  bool acked = false;

  @override
  Future<DurableClassroomBatch> takeDurable(
    String classroomId, {
    bool stop = false,
    bool flush = false,
    int authRevision = 0,
  }) async {
    expect(classroomId, 'lecture');
    events.add('peek');
    return DurableClassroomBatch(
      [if (!acked) DurableClassroomOffer(job, file.path)],
      ended: true,
      error: false,
    );
  }

  @override
  Future<void> acknowledge(String classroomId, Iterable<String> chunks) async {
    expect(chunks, [job.chunkId]);
    expect((await jobs.readAudio(job))[44], 47);
    events.add('ack');
    acked = true;
    await file.delete();
  }

  @override
  Future<ClassroomAsrResult> recognize(
    Uint8List wav,
    String key, {
    Future<void>? cancel,
    Duration timeout = const Duration(seconds: 38),
  }) async {
    expect(acked, isTrue);
    expect(wav[44], 47);
    events.add('recognize');
    return const ClassroomAsrResult('待转录后的原文');
  }
}

class _HeldClassroom extends ClassroomStore {
  final ready = Completer<ClassroomSnapshot>();
  int calls = 0;
  @override
  Future<ClassroomSnapshot> read(String chatId) {
    calls++;
    return ready.future;
  }
}

class _CourseMemory extends _Memory {
  _CourseMemory({this.withAnswer = false});
  final bool withAnswer;
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (
    sessions: [
      for (final (id, name) in [('two', '第二课'), ('one', '第一课'), ('out', '其他')])
        ChatSession(
          id: id,
          name: name,
          messages: [
            if (withAnswer && id == 'two') ...[
              ChatMessage(role: 'user', content: 'CALL 的返回地址为什么放进栈帧？'),
              ChatMessage(
                role: 'assistant',
                content: 'CALL 保存下一条指令的地址。函数返回时，处理器取回这个地址，继续执行调用者的代码。\n\n' * 8,
              ),
            ],
          ],
          projectId: id == 'out' ? 'other' : 'cs',
          classroomMode: true,
          hasClassroomRecord: true,
        ),
    ],
    activeId: 'two',
  );
}

class _CourseFiles extends WorkspaceStore {
  @override
  Future<WorkspaceSnapshot> read() async => const WorkspaceSnapshot(
    projects: [
      ChatProject(id: 'cs', name: '计组'),
      ChatProject(id: 'other', name: '其他'),
    ],
  );
}

class _Lessons extends ClassroomStore {
  bool changed = false, deleted = false, append = false;
  @override
  Future<ClassroomSnapshot> read(String chatId) async {
    final date = DateTime(2026, 1, chatId == 'two' ? 2 : 1);
    return ClassroomSnapshot(
      segments: [
        ClassroomSegment(
          id: 'C1',
          startedAt: date,
          endedAt: date,
          text: switch (chatId) {
            'two' => 'CALL 的返回地址是什么？',
            'one' => changed ? '不同原文' : 'CALL 将返回地址保存在栈帧中。',
            _ => 'CALL 课外',
          },
        ),
        if (append)
          ClassroomSegment(
            id: 'C2',
            startedAt: date,
            endedAt: date,
            text: 'CALL 新增',
          ),
      ],
      documents: [
        if (!deleted && chatId == 'two')
          ClassroomDocument(
            id: 'D1',
            name: '计组.pdf',
            addedAt: date,
            chunks: const ['CALL 保存下一条指令地址。'],
            locations: const [DocumentLocation(page: 7)],
          ),
      ],
    );
  }
}

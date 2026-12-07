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
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

void main() {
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
      expect(captured.last.history.first.blocks, isEmpty);
      expect(captured.last.history.last.blocks.last['text'], contains('请求应答'));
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
}

class _Memory extends LocalStore {
  final session = ChatSession(id: 'lecture', classroomMode: true);
  @override
  Future<String?> readApiKey() async => 'class-fixture-key';
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (sessions: [session], activeId: session.id);
  @override
  Future<void> saveSessions(
    List<ChatSession> sessions,
    String activeId,
  ) async {}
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

class _Client extends DeepSeekClient {
  _Client(this.captured);
  final List<({List<ChatMessage> history, GenerationSettings settings})>
  captured;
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
    captured.add((history: history, settings: settings));
    yield '课堂答复';
    onStop?.call('end_turn');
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

import 'dart:io';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/classroom.dart';
import 'package:deepseek_glass/models/classroom_audio_job.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/screens/history_sheet.dart';
import 'package:deepseek_glass/services/classroom_audio.dart';
import 'package:deepseek_glass/storage/classroom_audio_job_store.dart';
import 'package:deepseek_glass/storage/classroom_store.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/ui/glass_controls.dart';
import 'package:deepseek_glass/ui/message_bubble.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, TargetPlatform;
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final when = DateTime.utc(2026, 12, 5);
ClassroomSegment segment(int i) => ClassroomSegment(
  id: 'C$i',
  text: '课堂片段第$i段',
  startedAt: when,
  endedAt: when.add(const Duration(seconds: 1)),
);
ClassroomDocument document(int i) => ClassroomDocument(
  id: 'D$i',
  name: '第$i份讲义',
  chunks: ['讲义$i'],
  addedAt: when,
);
ClassroomSnapshot sources(int n) => ClassroomSnapshot(
  segments: [for (var i = 1; i <= n; i++) segment(i)],
  documents: [for (var i = 1; i <= n; i++) document(i)],
  nextSegment: n + 1,
  nextDocument: n + 1,
);

void main() {
  test(
    'branch snapshot applies source-specific ceilings and honors revocation',
    () {
      final one = sources(1);
      final binding = ClassroomBinding.live('root').inherit(one);
      final branch = ClassroomBinding.fromJson(binding.toJson());
      expect(branch.classroomId, 'root');
      final later = sources(2);
      expect(branch.viewOf(later).segments.map((x) => x.id), ['C1']);
      expect(branch.viewOf(later).documents.map((x) => x.id), ['D1']);
      expect(branch.inherit(later).segmentLimit, 2);
      final revoked = ClassroomSnapshot(
        segments: later.segments,
        documents: [later.documents.last],
        nextSegment: 3,
        nextDocument: 3,
      );
      expect(branch.viewOf(revoked).documents, isEmpty);
    },
  );

  test(
    'capture owner stays distinct from the durable evidence resource',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      FlutterSecureStorage.setMockInitialValues({});
      final root = Directory.systemTemp.createTempSync(
        'glassseek-shared-lecture-',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      ClassroomStore store() =>
          ClassroomStore(supportDirectory: () async => root);
      final job = AudioJob(
        classroomId: 'branch-capture-owner',
        captureEpoch: 'branch-epoch',
        captureSeq: 0,
        chunkId: 'branch-sealed-0',
        sampleStart: 0,
        sampleEnd: 16000,
        startedAt: when,
        endedAt: when.add(const Duration(seconds: 1)),
        byteLength: 32044,
        expiresAt: when.add(const Duration(minutes: 15)),
        transcript: '分支转录正文。',
      );
      final first = await store().commitAudioJobForResource('room', job);
      expect(first.segments.single.text, '分支转录正文。');
      final recovered = await store().commitAudioJobForResource('room', job);
      expect(recovered.audioReceipts, hasLength(1));
      expect((await store().read('branch-capture-owner')).segments, isEmpty);
      expect((await store().read('room')).segments.single.id, 'C1');
    },
  );

  testWidgets(
    'a shared lecture cannot lose native pending audio when deleting its source chat',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1100, 850);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _History();
      store.records.add(
        ChatSession(
          id: 'pinned',
          parentId: 'source',
          hasClassroomRecord: true,
          classroomBinding: ClassroomBinding.live('source').inherit(sources(1)),
        ),
      );
      final room = _Room();
      final native = _PendingNativeAudio();
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: store,
          classroomStore: room,
          classroomAudio: native,
          classroomAudioJobs: _EmptyQueue(),
        ),
      );
      await tester.pumpAndSettle();
      final menu = tester
          .widgetList<GlassActionMenu>(find.byType(GlassActionMenu))
          .singleWhere(
            (item) => item.buttonKey == const ValueKey('chat-options-source'),
          );
      menu.items.singleWhere((item) => item.label == '删除').onPressed!();
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(ConfirmDelete),
          matching: find.text('删除'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(find.text('共享课堂还有录音待转写，请先处理再删除'), findsOneWidget);
      expect(store.records.map((session) => session.id), ['source', 'pinned']);
      expect(native.checked, ['source']);
      expect(native.deleted, isEmpty);
      expect(room.deleted, isEmpty);
    },
  );

  testWidgets(
    'fork roundtrip pins evidence and deleting its origin preserves the room',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1100, 850);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _History();
      final classroom = _Room();
      Widget app() => buildGlassSeekApp(
        liquidGlass: null,
        store: store,
        classroomStore: classroom,
        clientFactory: _Client.new,
      );
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      final retry = tester
          .widgetList<MessageBubble>(find.byType(MessageBubble))
          .singleWhere((bubble) => !bubble.message.isUser)
          .onRetry!;
      retry();
      await tester.pumpAndSettle();
      final branch = store.records.firstWhere(
        (session) => session.parentId == 'source',
      );
      expect(branch.classroomBinding?.isPinned, isTrue);
      expect(branch.classroomResourceId, 'source');
      expect(store.activeId, branch.id);
      classroom.source = sources(2);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      Future<void> openClassroom() async {
        await tester.tap(find.byKey(const ValueKey('chat-more')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('将对话转为课堂'));
        await tester.pumpAndSettle();
      }

      await openClassroom();
      expect(find.text('课堂片段第1段'), findsOneWidget);
      expect(find.text('课堂片段第2段'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('close-classroom')));
      await tester.pumpAndSettle();

      final menu = tester
          .widgetList<GlassActionMenu>(find.byType(GlassActionMenu))
          .singleWhere(
            (item) => item.buttonKey == const ValueKey('chat-options-source'),
          );
      menu.items.singleWhere((item) => item.label == '删除').onPressed!();
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(ConfirmDelete),
          matching: find.text('删除'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(store.records.map((session) => session.id), [branch.id]);
      expect(classroom.deleted, isEmpty);

      await openClassroom();
      expect(find.text('课堂片段第1段'), findsOneWidget);
      expect(find.text('课堂片段第2段'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('classroom-join-live')));
      await tester.pumpAndSettle();
      expect(find.text('课堂片段第2段'), findsOneWidget);
      expect(store.records.single.classroomBinding?.isPinned, isFalse);
      expect(find.byKey(const ValueKey('classroom-join-live')), findsNothing);
    },
  );
}

class _History extends LocalStore {
  List<ChatSession> records = [
    ChatSession(
      id: 'source',
      name: '总线课堂',
      hasClassroomRecord: true,
      messages: [
        ChatMessage(role: 'user', content: '普通问题'),
        ChatMessage(role: 'assistant', content: '第一次回答'),
      ],
    ),
  ];
  String activeId = 'source';
  @override
  Future<String?> readApiKey() async => 'fake';
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (
    sessions: [for (final item in records) ChatSession.fromJson(item.toJson())],
    activeId: activeId,
  );
  @override
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) async {
    records = [
      for (final item in sessions) ChatSession.fromJson(item.toJson()),
    ];
    this.activeId = activeId;
  }
}

class _Room extends ClassroomStore {
  ClassroomSnapshot source = sources(1);
  final deleted = <String>[];
  @override
  Future<ClassroomSnapshot> read(String id) async =>
      id == 'source' && !deleted.contains(id)
      ? source
      : const ClassroomSnapshot();
  @override
  Future<void> delete(String id) async => deleted.add(id);
}

class _Client extends DeepSeekClient {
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
    yield '重试后的回复';
    onStop?.call('end_turn');
  }
}

class _EmptyQueue extends ClassroomAudioJobStore {
  @override
  Future<void> sweepInterruptedWrites() async {}
  @override
  Future<List<AudioJob>> list(String classroomId) async => [];
}

class _PendingNativeAudio extends ClassroomAudio {
  final checked = <String>[];
  final deleted = <String>[];

  @override
  Future<DurableClassroomBatch> takeDurable(
    String classroomId, {
    bool stop = false,
    bool flush = false,
    int authRevision = 0,
  }) async {
    checked.add(classroomId);
    return DurableClassroomBatch(
      [
        DurableClassroomOffer(
          AudioJob(
            classroomId: classroomId,
            captureEpoch: 'existing-epoch',
            captureSeq: 0,
            chunkId: 'sealed',
            sampleStart: 0,
            sampleEnd: 16000,
            startedAt: when,
            endedAt: when.add(const Duration(seconds: 1)),
            byteLength: 32044,
            expiresAt: when.add(const Duration(minutes: 15)),
            authRevision: authRevision,
          ),
          '/unused-test-wav',
        ),
      ],
      ended: false,
      error: false,
    );
  }

  @override
  Future<void> deletePending(String classroomId) async =>
      deleted.add(classroomId);
}

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:convert';

import 'package:flutter/rendering.dart';
import 'package:file_picker/file_picker.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/classroom.dart';
import 'package:deepseek_glass/storage/classroom_store.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Room extends ClassroomStore {
  _Room(this.zone, this.directory)
    : super(supportDirectory: () async => directory);
  final Directory directory;
  final Zone zone;
  ClassroomSnapshot snapshot = const ClassroomSnapshot();
  @override
  Future<ClassroomSnapshot> read(String chatId) async => snapshot;
  @override
  Future<ClassroomSnapshot> importDocument(
    String chatId,
    PlatformFile file,
  ) async {
    return snapshot = await zone.run(() async {
      await super.importDocument(chatId, file);
      return ClassroomStore(
        supportDirectory: () async => directory,
      ).read(chatId);
    });
  }
}

void main() {
  testWidgets('from chat through file selection to provider and back', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final bytes = utf8.encode(
      '<html><head><title>HEAD_ONLY</title><style>${".secret{color:red}" * 6000}</style></head><body><h1>潮汐实验</h1><p>蓝色浮标高度为七米。</p><script>document.write("SCRIPT_ONLY")</script></body></html>',
    );
    FilePicker.platform = _Picker(
      PlatformFile(name: 'demo.html', size: bytes.length, bytes: bytes),
    );
    const export = String.fromEnvironment('LESSON_SHOTS');
    if (export.isNotEmpty)
      await tester.runAsync(() async {
        final data = ByteData.sublistView(
          await File('assets/pdf/document-sans.ttf').readAsBytes(),
        );
        for (final family in [
          'Ahem',
          'Roboto',
          '.SF Pro Text',
          '.SF Pro Display',
          'sans-serif',
        ]) {
          await (FontLoader(family)..addFont(Future.value(data))).load();
        }
      });
    final capture = GlobalKey();
    Future<void> shot(String id) async {
      if (export.isEmpty) return;
      await tester.pumpAndSettle();
      final boundary =
          capture.currentContext!.findRenderObject() as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$export/$id.png').writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
    }

    final store = _Memory(classroomMode: false);
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('lesson-test-'),
    ))!;
    addTearDown(() => dir.delete(recursive: true));
    final rooms = _Room(
      (await tester.runAsync(() async => Zone.current))!,
      dir,
    );

    final wire = <({String path, Map<String, dynamic> body})>[];
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: buildGlassSeekApp(
          liquidGlass: null,
          store: store,
          classroomStore: rooms,
          clientFactory: () => DeepSeekClient(
            client: MockClient.streaming((request, stream) async {
              wire.add((
                path: request.url.path,
                body:
                    jsonDecode(await stream.bytesToString())
                        as Map<String, dynamic>,
              ));
              return http.StreamedResponse(
                Stream.fromIterable([
                  for (final frame in [
                    {
                      'type': 'content_block_start',
                      'index': 0,
                      'content_block': {
                        'type': 'text',
                        'text': '课件记录了一次潮汐实验。蓝色浮标的高度是七米 [D1.1]。',
                      },
                    },
                    {'type': 'content_block_stop', 'index': 0},
                    {
                      'type': 'message_delta',
                      'delta': {'stop_reason': 'end_turn'},
                    },
                    {'type': 'message_stop'},
                  ])
                    utf8.encode('data: ${jsonEncode(frame)}\n\n'),
                ]),
                200,
                headers: {'content-type': 'text/event-stream'},
              );
            }),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await shot('home');
    await tap(find.text('开始一节课'));
    await shot('start');
    await tester.tap(find.text('开启课堂并加课件'));
    await tester.pump();
    for (int i = 0; i < 100 && rooms.snapshot.documents.isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    await shot('files');
    expect(rooms.snapshot.documents.single.chunks.single, contains('七米'));
    await tap(find.text('回到对话提问'));
    await shot('ready');
    Future<void> ask(String q) async {
      await tester.enterText(find.byKey(const ValueKey('composer-input')), q);
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      for (var k = 0; k < 35; k++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 8)),
        );
        await tester.pump(const Duration(milliseconds: 60));
      }
      final payload = jsonEncode((wire.last.body['messages'] as List).last);
      expect(payload, contains('七米'));
      expect(payload, isNot(contains('HEAD_ONLY')));
      expect(payload, isNot(contains('SCRIPT_ONLY')));
      expect(wire.last.body['system'].toString(), isNot(contains('七米')));
    }

    await ask('这是啥');
    await shot('reply');
    await tap(find.textContaining('本轮资料 1 段'));
    expect(find.text('本轮发送的原文'), findsOneWidget);
    await shot('proof');
    await tap(find.text('保存问题 · 1 条引用'));
    await tap(find.text('返回聊天'));
    await tap(find.text('记到本课笔记'));
    expect(store.session.notes.single.answer, contains('七米'));
    expect(store.session.notes.single.sent!.citations, contains('D1.1'));
    await tap(find.text('下课'));
    expect(store.session.lessonEnded, isTrue);
    await tap(find.text('稍后再看'));
    final restored = ChatSession.fromJson(
      jsonDecode(jsonEncode(store.session)),
    );
    expect(restored.lessonEnded, isTrue);
    expect(restored.notes.single.later, isTrue);
    expect(restored.notes.single.question, '这是啥');
    await tap(find.text('取消稍后再看'));
    expect(store.session.notes.single.later, isFalse);
    await tap(find.text('继续提问'));
    await ask('再举个例子');
    await tap(find.text('笔记 1'));
    await tap(find.text('复习与练习'));
    expect(find.text('复习清单'), findsOneWidget);
    expect(find.text('这是啥'), findsWidgets);
    await shot('notes');
    await tap(find.text('返回聊天'));
    expect(wire, hasLength(2));
    expect(wire.last.path, endsWith('/messages'));
  });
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

class _Picker extends FilePicker {
  _Picker(this.file);
  final PlatformFile file;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    expect(allowedExtensions, contains("html"));
    return FilePickerResult([file]);
  }
}

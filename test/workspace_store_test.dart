import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:deepseek_glass/storage/workspace_store.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late Directory support;
  late Directory temp;
  late WorkspaceStore store;
  WorkspaceStore openStore() => WorkspaceStore(
    supportDirectory: () async => support,
    temporaryDirectory: () async => temp,
  );
  PlatformFile file(String name, String content) {
    final bytes = Uint8List.fromList(utf8.encode(content));
    return PlatformFile(name: name, size: bytes.length, bytes: bytes);
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('glassseek-workspace-');
    support = Directory('${root.path}/support');
    temp = Directory('${root.path}/temp');
    store = openStore();
  });
  tearDown(() async => root.delete(recursive: true));

  test(
    'local naming suggestion is editable without replacing its encrypted source',
    () async {
      final project = await store.saveProject(name: '算法');
      final body = '# 数据结构复习讲义\n\n算法摘要';
      final original = await store.importFile(
        file('scan_2026.md', body),
        projectId: project.id,
      );
      expect(
        await store.suggestFileName(original.id, projectId: project.id),
        '数据结构复习讲义',
      );
      await expectLater(
        store.renameFile(original.id, '越权', projectId: null),
        throwsA(isA<WorkspaceException>()),
      );
      await store.renameFile(original.id, '期末复习', projectId: project.id);
      final reopened = openStore();
      final current = (await reopened.read()).files.single;
      expect(current.id, original.id);
      expect(current.name, '期末复习.md');
      final staged = await reopened.stageFiles([
        original.id,
      ], projectId: project.id);
      try {
        expect(await File(staged.files.single.path!).readAsString(), body);
      } finally {
        await staged.dispose();
      }
    },
  );

  test(
    'projects and global/project files persist, isolate, and cascade on delete',
    () async {
      final project = await store.saveProject(
        name: '研究项目',
        systemPrompt: '给出引用',
      );
      final other = await store.saveProject(name: '另一个项目');
      final shared = await store.importFile(file('共享.md', '全局正文'));
      final local = await store.importFile(
        file('项目.md', '项目正文'),
        projectId: project.id,
      );
      final outside = await store.importFile(
        file('其他.md', '其他正文'),
        projectId: other.id,
      );

      final reopened = openStore();
      final snapshot = await reopened.read();
      expect(snapshot.project(project.id)?.systemPrompt, '给出引用');
      expect(snapshot.filesFor(null).map((entry) => entry.id), [shared.id]);
      expect(snapshot.filesFor(project.id).map((entry) => entry.id), [
        local.id,
        shared.id,
      ]);
      expect(
        snapshot
            .filesFor(project.id, includeGlobal: false)
            .map((entry) => entry.id),
        [local.id],
      );
      await expectLater(
        reopened.stageFiles([local.id], projectId: null),
        throwsA(isA<WorkspaceException>()),
      );
      await expectLater(
        reopened.stageFiles([outside.id], projectId: project.id),
        throwsA(isA<WorkspaceException>()),
      );
      await expectLater(
        reopened.removeFile(local.id, projectId: null),
        throwsA(isA<WorkspaceException>()),
      );

      await reopened.deleteProject(project.id);
      final after = await reopened.read();
      expect(after.project(project.id), isNull);
      expect(after.files.map((entry) => entry.id), [outside.id, shared.id]);
      expect(
        await File(
          '${support.path}/glassseek-workspace-v1/${local.id}.bin',
        ).exists(),
        isFalse,
      );
    },
  );

  test(
    'durable payload and metadata are encrypted; only a send copy is plaintext',
    () async {
      final original = File('${root.path}/picked.txt');
      final data = utf8.encode('SECRET_MARKER_FOR_GLASSSEEK\n' * 13000);
      await original.writeAsBytes(data);
      final entry = await store.importFile(
        PlatformFile(
          name: '../picked.txt',
          size: data.length,
          path: original.path,
        ),
      );
      await original.delete();

      final home = Directory('${support.path}/glassseek-workspace-v1');
      final rawIndex = await File('${home.path}/workspace.index').readAsBytes();
      final rawBlob = await File('${home.path}/${entry.id}.bin').readAsBytes();
      expect(latin1.decode(rawIndex), isNot(contains('picked.txt')));
      expect(
        latin1.decode(rawBlob),
        isNot(contains('SECRET_MARKER_FOR_GLASSSEEK')),
      );
      expect(await temp.exists(), isFalse);

      final staged = await openStore().stageFiles([entry.id], projectId: null);
      final upload = staged.files.single;
      expect(upload.name, '.._picked.txt');
      expect(upload.size, data.length);
      expect(await File(upload.path!).readAsBytes(), data);
      await staged.dispose();
      expect(await File(upload.path!).exists(), isFalse);
    },
  );

  test('rejects payload changes and rolls back failed imports', () async {
    final source = file('legal.md', 'original');
    final entry = await store.importFile(source);
    final encrypted = File(
      '${support.path}/glassseek-workspace-v1/${entry.id}.bin',
    );
    final bytes = await encrypted.readAsBytes();
    bytes[12] ^= 1;
    await encrypted.writeAsBytes(bytes);
    await expectLater(
      store.stageFiles([entry.id], projectId: null),
      throwsA(isA<WorkspaceException>()),
    );
    expect(
      await Directory(
        '${temp.path}/glassseek-workspace-send-v1',
      ).list().isEmpty,
      isTrue,
    );
    await expectLater(
      store.importFile(
        PlatformFile(name: 'too-short.txt', size: 100, bytes: Uint8List(1)),
      ),
      throwsA(isA<WorkspaceException>()),
    );
    expect((await store.read()).files.map((file) => file.id), [entry.id]);
    expect(WorkspaceStore.isSupported(file('data.exe', 'content')), isFalse);
    expect(
      WorkspaceStore.isSupported(
        PlatformFile(
          name: 'large.md',
          size: 33 * 1024 * 1024,
          bytes: Uint8List(1),
        ),
      ),
      isFalse,
    );
  });

  test(
    'concurrent writers persist without loss and missing keys fail closed',
    () async {
      final other = openStore();
      await Future.wait([
        store.saveProject(name: 'A'),
        other.saveProject(name: 'B'),
        store.importFile(file('parallel.txt', 'content')),
      ]);
      final snapshot = await other.read();
      expect(
        snapshot.projects.map((project) => project.name),
        unorderedEquals(['A', 'B']),
      );
      expect(snapshot.files, hasLength(1));
      final fileBefore = await File(
        '${support.path}/glassseek-workspace-v1/workspace.index',
      ).readAsBytes();
      FlutterSecureStorage.setMockInitialValues({});
      await expectLater(openStore().read(), throwsA(isA<WorkspaceException>()));
      await expectLater(
        openStore().saveProject(name: 'C'),
        throwsA(isA<WorkspaceException>()),
      );
      expect(
        await File(
          '${support.path}/glassseek-workspace-v1/workspace.index',
        ).readAsBytes(),
        fileBefore,
      );
    },
  );
}

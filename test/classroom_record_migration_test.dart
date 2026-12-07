import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:deepseek_glass/storage/classroom_store.dart';
import 'package:deepseek_glass/models/classroom.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final at = DateTime.utc(2026, 12, 7, 8);
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('classroom-record-test-');
  });
  tearDown(() async => root.delete(recursive: true));

  Future<File> legacy(String room, {bool saveKey = true}) async {
    final secret = SecretKey(List.filled(32, 7));
    if (saveKey) {
      await const FlutterSecureStorage().write(
        key: 'glassseek_classroom_aes_key_v1',
        value: base64Encode(await secret.extractBytes()),
      );
    }
    final now = at.toIso8601String();
    final box = await AesGcm.with256bits().encrypt(
      utf8.encode(
        jsonEncode({
          'version': 1,
          'nextSegment': 3,
          'nextDocument': 3,
          'segments': [
            {'id': 'C2', 'text': '旧课堂_不可明文', 'startedAt': now, 'endedAt': now},
          ],
          'documents': [
            {
              'id': 'D2',
              'name': '旧课件.txt',
              'addedAt': now,
              'chunks': ['旧材料'],
            },
          ],
        }),
      ),
      secretKey: secret,
      aad: utf8.encode('classroom-v1:$room'),
    );
    final hash = (await Sha256().hash(
      utf8.encode(room),
    )).bytes.map((n) => n.toRadixString(16).padLeft(2, '0')).join();
    final target = File('${root.path}/glassseek-classroom-v1/$hash.bin');
    await target.parent.create(recursive: true);
    await target.writeAsBytes(box.concatenation());
    return target;
  }

  Future<List<File>> objects() => root
      .list(recursive: true)
      .where((entry) => entry is File && entry.path.endsWith('.record'))
      .cast<File>()
      .toList();

  test(
    'old IDs remain and new audio never rewrites existing ciphertext objects',
    () async {
      final path = await legacy('old');
      final original = await path.readAsBytes();
      final store = ClassroomStore(supportDirectory: () async => root);
      expect((await store.read('old')).segments.single.id, 'C2');
      await store.appendTranscript('old', '新录音_不可明文', startedAt: at);
      expect(await path.readAsBytes(), isNot(original));
      final before = {
        for (final file in await objects()) file.path: await file.readAsBytes(),
      };
      expect(before.length, greaterThanOrEqualTo(2));
      await store.appendTranscript(
        'old',
        '另一段录音',
        startedAt: at.add(const Duration(seconds: 10)),
      );
      final after = {
        for (final file in await objects()) file.path: await file.readAsBytes(),
      };
      expect(after.length, before.length + 1);
      for (final entry in before.entries) {
        expect(after[entry.key], entry.value);
        expect(latin1.decode(entry.value), isNot(contains('不可明文')));
      }
      final reopened = ClassroomStore(supportDirectory: () async => root);
      final result = await reopened.read('old');
      expect(result.segments.map((segment) => segment.id), ['C2', 'C3', 'C4']);
      expect(result.documents.single.id, 'D2');
      expect(
        result.segments.first.timePrecision,
        ClassroomTimePrecision.legacyInterpolated,
      );
      expect(result.storageBytes, greaterThan(0));
      expect(result.storageCapBytes, greaterThan(result.storageBytes!));
      await reopened.removeDocument('old', 'D2');
      expect((await objects()).length, after.length - 1);
      expect((await reopened.read('old')).nextDocument, 3);
      await reopened.delete('old');
      expect(await path.exists(), isFalse);
      expect(await objects(), isEmpty);
    },
  );

  test(
    'interrupted v1 migration keeps original bytes and reopens exactly once',
    () async {
      final path = await legacy('old');
      final previous = await path.readAsBytes();
      final interrupted = ClassroomStore(
        supportDirectory: () async => root,
        beforePublishIndex: (_) async =>
            throw StateError('simulated publish failure'),
      );
      await expectLater(
        interrupted.appendTranscript('old', '追加事件', startedAt: at),
        throwsStateError,
      );
      expect(await path.readAsBytes(), previous);
      expect(await objects(), isEmpty);
      final recovered = ClassroomStore(supportDirectory: () async => root);
      final old = await recovered.read('old');
      expect(old.segments.single.id, 'C2');
      expect(old.documents.single.id, 'D2');
      final next = await recovered.appendTranscript(
        'old',
        '追加事件',
        startedAt: at,
      );
      expect(next.segments.map((entry) => entry.id), ['C2', 'C3']);
      expect(
        (await ClassroomStore(
          supportDirectory: () async => root,
        ).read('old')).segments.length,
        2,
      );
    },
  );

  test(
    'room writer is shared by instances but cannot stall another classroom',
    () async {
      final entered = Completer<void>(), release = Completer<void>();
      final first = ClassroomStore(
        supportDirectory: () async => root,
        beforePublishIndex: (room) async {
          if (room != 'focused') return;
          entered.complete();
          await release.future;
        },
      );
      final second = ClassroomStore(supportDirectory: () async => root);
      final write = first.appendTranscript('focused', '等待提交', startedAt: at);
      await entered.future.timeout(const Duration(seconds: 3));
      final same = second.appendTranscript(
        'focused',
        '排在后面的分片',
        startedAt: at.add(const Duration(seconds: 1)),
      );
      try {
        final outside = await second
            .appendTranscript('outside', '独立课堂', startedAt: at)
            .timeout(const Duration(seconds: 3));
        expect(outside.segments.single.id, 'C1');
      } finally {
        release.complete();
        await write;
      }
      final ordered = await same;
      expect(ordered.segments.map((entry) => entry.text), ['等待提交', '排在后面的分片']);
      expect((await first.read('outside')).segments.single.text, '独立课堂');
    },
  );

  test(
    'tampered record in one classroom cannot be replayed or overwritten',
    () async {
      final writer = ClassroomStore(supportDirectory: () async => root);
      await writer.appendTranscript('one', '甲', startedAt: at);
      final one = (await objects()).single;
      await writer.appendTranscript('two', '乙', startedAt: at);
      final two = (await objects()).firstWhere(
        (entry) => entry.path != one.path,
      );
      final replacement = await two.readAsBytes();
      expect(replacement.length, await one.length());
      await one.writeAsBytes(replacement);
      final reader = ClassroomStore(supportDirectory: () async => root);
      await expectLater(reader.read('one'), throwsA(isA<ClassroomException>()));
      await expectLater(
        reader.appendTranscript('one', '不可覆盖', startedAt: at),
        throwsA(isA<ClassroomException>()),
      );
      expect(await one.readAsBytes(), replacement);
      expect((await reader.read('two')).segments.single.text, '乙');
    },
  );

  test(
    'missing key does not overwrite an existing classroom or create a replacement key',
    () async {
      final path = await legacy('old', saveKey: false);
      final previous = await path.readAsBytes();
      final store = ClassroomStore(supportDirectory: () async => root);
      await expectLater(store.read('old'), throwsA(isA<ClassroomException>()));
      await expectLater(
        store.importDocument(
          'new',
          PlatformFile(name: '新.txt', size: 1, bytes: Uint8List.fromList([65])),
        ),
        throwsA(isA<ClassroomException>()),
      );
      expect(await path.readAsBytes(), previous);
      expect(
        await const FlutterSecureStorage().read(
          key: 'glassseek_classroom_aes_key_v1',
        ),
        isNull,
      );
    },
  );
}

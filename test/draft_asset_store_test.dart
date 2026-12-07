import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:deepseek_glass/storage/draft_asset_store.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

Future<List<int>> collect(Stream<List<int>> bytes) async {
  final buffer = BytesBuilder(copy: false);
  await for (final chunk in bytes) {
    buffer.add(chunk);
  }
  return buffer.takeBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, support;
  DraftAssetStore open() => DraftAssetStore(
    supportDirectory: () async => support,
    temporaryDirectory: () async => Directory('${root.path}/temp'),
  );
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('glassseek-draft-');
    support = Directory('${root.path}/support');
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'two same-name files restore exact different bytes after picker deletion',
    () async {
      final originalA = File('${root.path}/one/same.pdf');
      final originalB = File('${root.path}/two/same.pdf');
      await originalA.parent.create();
      await originalB.parent.create();
      final firstBytes = utf8.encode('picker-private-first' * 9000);
      final secondBytes = utf8.encode('picker-private-other' * 9000);
      expect(firstBytes.length, secondBytes.length);
      await originalA.writeAsBytes(firstBytes);
      await originalB.writeAsBytes(secondBytes);
      final store = open();
      PlatformFile source(File file, int size) =>
          PlatformFile(name: 'same.pdf', size: size, path: file.path);
      final a = await store.importFile(
        'chat-one',
        source(originalA, firstBytes.length),
      );
      final b = await store.importFile(
        'chat-one',
        source(originalB, secondBytes.length),
      );
      final c = await store.importFile(
        'chat-two',
        source(originalB, secondBytes.length),
      );
      expect(a.assetId, isNot(b.assetId));
      await originalA.delete();
      await originalB.delete();
      final restarted = open();
      final sha = Sha256();
      expect(
        await sha.hash(await collect(restarted.openRead('chat-one', a))),
        await sha.hash(firstBytes),
      );
      expect(
        await sha.hash(await collect(restarted.openRead('chat-one', b))),
        await sha.hash(secondBytes),
      );
      await expectLater(
        collect(restarted.openRead('chat-two', a)),
        throwsA(isA<Exception>()),
      );
      final disk = await support
          .list(recursive: true)
          .where((e) => e is File)
          .toList();
      expect(disk, hasLength(3));
      for (final file in disk.cast<File>()) {
        expect(
          latin1.decode(await file.readAsBytes()),
          isNot(contains('picker-private-')),
        );
      }
      await restarted.remove('chat-one', a);
      await expectLater(
        collect(restarted.openRead('chat-one', a)),
        throwsA(isA<Exception>()),
      );
      expect(await collect(restarted.openRead('chat-two', c)), secondBytes);
    },
  );

  test(
    'an interrupted import or changed size never leaves a usable asset',
    () async {
      final store = open();
      final source = PlatformFile(
        name: 'example.txt',
        size: 32,
        bytes: Uint8List(10),
      );
      await expectLater(
        store.importFile('chat-one', source),
        throwsA(isA<Exception>()),
      );
      expect(
        await support.list(recursive: true).where((e) => e is File).toList(),
        isEmpty,
      );
    },
  );
  test(
    'ciphertext copied to a different attachment ID fails authentication',
    () async {
      final store = open();
      final one = await store.importFile(
        'chat',
        PlatformFile(
          name: 'same.txt',
          size: 4,
          bytes: Uint8List.fromList([1, 2, 3, 4]),
        ),
      );
      final two = await store.importFile(
        'chat',
        PlatformFile(
          name: 'same.txt',
          size: 4,
          bytes: Uint8List.fromList([4, 3, 2, 1]),
        ),
      );
      final blobs = await support
          .list(recursive: true)
          .where((e) => e is File)
          .cast<File>()
          .toList();
      final oneBlob = blobs.singleWhere(
        (f) => f.path.endsWith('${one.assetId}.enc'),
      );
      final twoBlob = blobs.singleWhere(
        (f) => f.path.endsWith('${two.assetId}.enc'),
      );
      await oneBlob.copy(twoBlob.path);
      await expectLater(
        collect(store.openRead('chat', two)),
        throwsA(isA<DraftAssetException>()),
      );
      expect(await collect(store.openRead('chat', one)), [1, 2, 3, 4]);
    },
  );
  test(
    'staging failure cleans plaintext and cold cleanup preserves committed owners',
    () async {
      final store = open();
      final file = PlatformFile(
        name: 'same.txt',
        size: 4,
        bytes: Uint8List.fromList([1, 2, 3, 4]),
      );
      final one = await store.importFile('chat', file);
      final missing = await store.importFile('chat', file);
      final orphan = await store.importFile('other', file);
      await store.remove('chat', missing);
      await expectLater(
        store.stageForSend('chat', [one, missing]),
        throwsA(isA<DraftAssetException>()),
      );
      expect(
        Directory(
          '${root.path}/temp',
        ).listSync(recursive: true).whereType<File>(),
        isEmpty,
      );
      await store.sweepUnowned({
        'chat': DraftSnapshot(attachments: [one]),
      }, grace: Duration.zero);
      expect(await collect(store.openRead('chat', one)), [1, 2, 3, 4]);
      await expectLater(
        collect(store.openRead('other', orphan)),
        throwsA(isA<DraftAssetException>()),
      );
    },
  );
}

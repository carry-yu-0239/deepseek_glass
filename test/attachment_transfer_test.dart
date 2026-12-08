import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/application/attachment_transfer.dart';
import 'package:deepseek_glass/storage/draft_asset_store.dart';
import 'package:deepseek_glass/storage/workspace_store.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _TraceClient extends DeepSeekClient {
  _TraceClient({this.onChunk});
  final void Function()? onChunk;
  final names = <String>[];
  final content = <String>[];
  @override
  Future<Map<String, dynamic>> uploadFile({
    required String key,
    required String name,
    required Stream<List<int>> bytes,
    required int length,
    required bool image,
    Future<void>? abortTrigger,
  }) async {
    names.add(name);
    final collected = <int>[];
    await for (final chunk in bytes) {
      collected.addAll(chunk);
      onChunk?.call();
    }
    expect(collected.length, length);
    content.add(utf8.decode(collected));
    return {
      'type': image ? 'image' : 'document',
      'source': {'type': 'file', 'file_id': 'provider-${names.length}'},
    };
  }
}

PlatformFile _file(String name, String content) {
  final bytes = Uint8List.fromList(utf8.encode(content));
  return PlatformFile(name: name, size: bytes.length, bytes: bytes);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'leases release before client finalization; dedup affects labels only',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final home = Directory.systemTemp.createTempSync(
        'glassseek-attach-home-',
      );
      final temp = Directory.systemTemp.createTempSync(
        'glassseek-attach-stage-',
      );
      addTearDown(() => home.deleteSync(recursive: true));
      addTearDown(() => temp.deleteSync(recursive: true));
      final assets = DraftAssetStore(
        supportDirectory: () async => home,
        temporaryDirectory: () async => temp,
      );
      final workspace = WorkspaceStore(
        supportDirectory: () async => home,
        temporaryDirectory: () async => temp,
      );
      final draft = await assets.importFile(
        'owner',
        _file('same.txt', 'draft-bytes'),
      );
      final reference = await workspace.importFile(
        _file('same.txt', 'workspace-bytes'),
      );
      final trace = <String>[];
      final client = _TraceClient(onChunk: () => trace.add('chunk'));
      final phases = <double>[];
      final transfer = AttachmentTransfer(
        ownerId: 'owner',
        projectId: null,
        draftFiles: [assets.forComposer('owner', draft)],
        references: [reference],
        draftAssets: assets,
        workspaceStore: workspace,
        isImage: (_) => false,
        savePreview: (_) async => fail('Documents do not create image mirrors'),
        deletePreview: (_) async => fail('Documents have no fallback mirror'),
      );
      await transfer.run(
        client: client,
        credential: 'fixture',
        abort: Completer<void>().future,
        persistDraft: () async => trace.add('persist'),
        canContinue: () => true,
        onProgress: phases.add,
        onProcessing: () => fail('Documents do not enter image processing'),
        onFailure: (error, _) => fail('$error'),
        onStagingReleased: (canFinishNormally) async {
          expect(canFinishNormally, isTrue);
          trace.add('close');
          client.close();
          expect(temp.listSync(recursive: true).whereType<File>(), isEmpty);
        },
      );
      expect(trace.first, 'persist');
      expect(trace.last, 'close');
      expect(phases.last, 1);
      expect(transfer.uploaded, isTrue);
      expect(client.names, ['same.txt', 'same.txt']);
      expect(client.content, ['draft-bytes', 'workspace-bytes']);
      expect(transfer.names, ['same.txt', 'same (2).txt']);
      expect(transfer.sentAttachments['same.txt']?.ownerId, 'owner');
      expect(
        transfer.sentAttachments['same (2).txt']?.workspaceFileId,
        reference.id,
      );
      expect(transfer.blocks.map((item) => item['source']['file_id']), [
        'provider-1',
        'provider-2',
      ]);
    },
  );

  test(
    'revocation while mirroring leaves one uncommitted fallback to discard',
    () async {
      var authorized = true;
      final trace = <String>[];
      final transfer = AttachmentTransfer(
        ownerId: 'owner',
        projectId: null,
        draftFiles: [_file('one.png', 'one'), _file('two.png', 'two')],
        references: const [],
        draftAssets: DraftAssetStore(),
        workspaceStore: WorkspaceStore(),
        isImage: (_) => true,
        savePreview: (file) async {
          trace.add('preview:${file.name}');
          authorized = false;
          return 'mirror.png';
        },
        deletePreview: (file) async => trace.add('delete:$file'),
      );
      final client = _TraceClient();
      await transfer.run(
        client: client,
        credential: 'fixture',
        abort: Completer<void>().future,
        persistDraft: () async => trace.add('persist'),
        canContinue: () => authorized,
        onProgress: (_) {},
        onProcessing: () => trace.add('processing'),
        onFailure: (_, persisted) => trace.add('failure:$persisted'),
        onStagingReleased: (canFinishNormally) async {
          expect(canFinishNormally, isTrue);
          trace.add('close');
          client.close();
        },
      );
      expect(client.names, ['one.png', 'two.png']);
      expect(transfer.uploaded, isFalse);
      expect(transfer.pictures, {'one.png': 'mirror.png'});
      expect(trace, [
        'persist',
        'processing',
        'preview:one.png',
        'failure:true',
        'close',
      ]);
      transfer.discardFallbackPreviews();
      expect(trace.last, 'delete:mirror.png');
    },
  );

  test(
    'authorization is checked at each byte chunk, not only each file',
    () async {
      var authorized = true;
      var chunksWritten = 0;
      final failures = <bool>[];
      final client = _TraceClient(
        onChunk: () {
          chunksWritten++;
          authorized = false;
        },
      );
      final streamed = PlatformFile(
        name: 'stream.txt',
        size: 2,
        readStream: Stream.fromIterable([
          [1],
          [2],
        ]),
      );
      final transfer = AttachmentTransfer(
        ownerId: 'owner',
        projectId: null,
        draftFiles: [streamed, _file('unstarted.txt', 'later')],
        references: const [],
        draftAssets: DraftAssetStore(),
        workspaceStore: WorkspaceStore(),
        isImage: (_) => false,
        savePreview: (_) async => null,
        deletePreview: (_) async {},
      );
      await transfer.run(
        client: client,
        credential: 'fixture',
        abort: Completer<void>().future,
        persistDraft: () async {},
        canContinue: () => authorized,
        onProgress: (_) {},
        onProcessing: () {},
        onFailure: (_, persisted) => failures.add(persisted),
        onStagingReleased: (canFinishNormally) async {
          expect(canFinishNormally, isTrue);
          client.close();
        },
      );
      expect(chunksWritten, 1);
      expect(client.names, ['stream.txt']);
      expect(transfer.blocks, isEmpty);
      expect(transfer.uploaded, isFalse);
      expect(failures, [true]);
    },
  );

  test(
    'a failed persistence cannot send even when its error reporter throws',
    () async {
      final storageError = StateError('fixture storage failure');
      final reportingError = StateError('fixture reporting failure');
      final client = _TraceClient();
      final transfer = AttachmentTransfer(
        ownerId: 'owner',
        projectId: null,
        draftFiles: [_file('untouched.txt', 'untouched')],
        references: const [],
        draftAssets: DraftAssetStore(),
        workspaceStore: WorkspaceStore(),
        isImage: (_) => false,
        savePreview: (_) async => null,
        deletePreview: (_) async {},
      );
      var settled = false;
      await expectLater(
        transfer.run(
          client: client,
          credential: 'fixture',
          abort: Completer<void>().future,
          persistDraft: () async => throw storageError,
          canContinue: () => true,
          onProgress: (_) => fail('Storage must precede transfer'),
          onProcessing: () => fail('Storage must precede transfer'),
          onFailure: (error, persisted) {
            expect(error, same(storageError));
            expect(persisted, isFalse);
            throw reportingError;
          },
          onStagingReleased: (canFinishNormally) async {
            expect(canFinishNormally, isFalse);
            client.close();
            await Future<void>.value();
            settled = true;
          },
        ),
        throwsA(same(reportingError)),
      );
      expect(settled, isTrue);
      expect(client.names, isEmpty);
      expect(transfer.uploaded, isFalse);
    },
  );
}

import 'dart:async';

import 'package:file_picker/file_picker.dart';

import '../api/deepseek_client.dart';
import '../models/sent_attachment.dart';
import '../models/workspace.dart';
import '../storage/draft_asset_store.dart';
import '../storage/workspace_store.dart';

/// One explicit attachment send. Owns its authenticated staging leases and
/// candidate attachments; the caller owns permission, the client, committing
/// the message, and the decision to discard uncommitted fallback previews.
final class AttachmentTransfer {
  AttachmentTransfer({
    required this.ownerId,
    required this.projectId,
    required List<PlatformFile> draftFiles,
    required List<WorkspaceFile> references,
    required DraftAssetStore draftAssets,
    required WorkspaceStore workspaceStore,
    required bool Function(PlatformFile) isImage,
    required Future<String?> Function(PlatformFile) savePreview,
    required Future<void> Function(String) deletePreview,
  }) : _draftFiles = List.unmodifiable(draftFiles),
       _references = List.unmodifiable(references),
       _draftAssets = draftAssets,
       _workspaceStore = workspaceStore,
       _isImage = isImage,
       _savePreview = savePreview,
       _deletePreview = deletePreview;

  final String ownerId;
  final String? projectId;
  final List<PlatformFile> _draftFiles;
  final List<WorkspaceFile> _references;
  final DraftAssetStore _draftAssets;
  final WorkspaceStore _workspaceStore;
  final bool Function(PlatformFile) _isImage;
  final Future<String?> Function(PlatformFile) _savePreview;
  final Future<void> Function(String) _deletePreview;

  final blocks = <Map<String, dynamic>>[];
  final pictures = <String, String>{};
  final sentAttachments = <String, SentAttachmentReference>{};
  final names = <String>[];
  bool _uploaded = false;
  bool get uploaded => _uploaded;

  Future<void> run({
    required DeepSeekClient client,
    required String credential,
    required Future<void> abort,
    required Future<void> Function() persistDraft,
    required bool Function() canContinue,
    required void Function(double) onProgress,
    required void Function() onProcessing,
    required void Function(Object, bool persistedDraft) onFailure,
    required Future<void> Function(bool canFinishNormally) onStagingReleased,
  }) async {
    final files = List<PlatformFile>.of(_draftFiles);
    var sent = 0;
    final total =
        files.fold<int>(0, (amount, file) => amount + file.size) +
        _references.fold<int>(0, (amount, file) => amount + file.size);
    final updates = Stopwatch()..start();

    void assertAuthorized() {
      if (!canContinue()) throw const _TransferStopped();
    }

    Stream<List<int>> progress(PlatformFile file) async* {
      final source = file.bytes != null
          ? Stream<List<int>>.value(file.bytes!)
          : file.readStream ?? file.xFile.openRead();
      await for (final bytes in source) {
        assertAuthorized();
        sent += bytes.length;
        if (updates.elapsedMilliseconds >= 85 || sent >= total) {
          onProgress((sent / total).clamp(0, 1).toDouble());
          updates.reset();
        }
        yield bytes;
      }
    }

    DraftSendFiles? stagedDraft;
    StagedWorkspaceFiles? stagedWorkspace;
    var persistedDraft = false;
    var canFinishNormally = false;
    try {
      await persistDraft();
      persistedDraft = true;
      assertAuthorized();
      final managed = [
        for (final file in files)
          if (DraftAssetStore.metadata(file) case final asset?) asset,
      ];
      if (managed.isNotEmpty) {
        stagedDraft = await _draftAssets.stageForSend(ownerId, managed);
        var index = 0;
        for (var i = 0; i < files.length; i++) {
          if (DraftAssetStore.metadata(files[i]) != null) {
            files[i] = stagedDraft.files[index++];
          }
        }
      }
      assertAuthorized();
      if (_references.isNotEmpty) {
        stagedWorkspace = await _workspaceStore.stageFiles(
          _references.map((file) => file.id),
          projectId: projectId,
        );
        files.addAll(stagedWorkspace.files);
      }
      names.addAll(_displayNames(files));
      for (final (i, draft) in _draftFiles.indexed) {
        if (DraftAssetStore.metadata(draft) case final asset?) {
          sentAttachments[names[i]] = SentAttachmentReference.local(
            ownerId: ownerId,
            attachment: asset,
          );
        }
      }
      if (stagedWorkspace != null) {
        for (final (i, file) in stagedWorkspace.files.indexed) {
          final workspaceId = file.identifier ?? _references[i].id;
          sentAttachments[names[_draftFiles.length + i]] =
              SentAttachmentReference.workspace(workspaceId);
        }
      }
      for (final file in files) {
        assertAuthorized();
        blocks.add(
          await client.uploadFile(
            key: credential,
            name: file.name,
            bytes: progress(file),
            length: file.size,
            image: _isImage(file),
            abortTrigger: abort,
          ),
        );
      }
      assertAuthorized();
      if (files.any(_isImage)) {
        onProcessing();
        for (final (i, file) in files.indexed) {
          assertAuthorized();
          if (!_isImage(file) || sentAttachments.containsKey(names[i])) {
            continue;
          }
          final local = await _savePreview(file);
          if (local != null) pictures[names[i]] = local;
        }
      }
      _uploaded = canContinue();
      canFinishNormally = true;
    } catch (error) {
      onFailure(error, persistedDraft);
      canFinishNormally = true;
    } finally {
      await stagedDraft?.dispose();
      if (stagedWorkspace != null) {
        try {
          await stagedWorkspace.dispose();
        } catch (_) {}
      }
      // The caller may settle task state now, even if its failure reporter
      // threw. Such an exception still precludes the normal send handoff.
      await onStagingReleased(canFinishNormally);
    }
  }

  void discardFallbackPreviews() {
    for (final name in pictures.values) {
      unawaited(_deletePreview(name));
    }
  }

  static Iterable<String> _displayNames(List<PlatformFile> files) sync* {
    final used = <String>{};
    for (final file in files) {
      final name = file.name;
      var label = name;
      var index = 2;
      while (!used.add(label)) {
        final dot = name.lastIndexOf('.');
        label = dot > 0
            ? '${name.substring(0, dot)} ($index)${name.substring(dot)}'
            : '$name ($index)';
        index++;
      }
      yield label;
    }
  }
}

class _TransferStopped implements Exception {
  const _TransferStopped();
}

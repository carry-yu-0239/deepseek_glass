import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../models/appearance_settings.dart';
import '../../models/workspace.dart';
import '../../screens/prompt_templates.dart';
import '../../storage/classroom_audio_job_store.dart';
import '../../storage/classroom_store.dart';
import '../../storage/draft_asset_store.dart';
import '../../storage/local_store.dart';
import '../../storage/profile_directory.dart';
import '../../storage/storage_profile.dart';
import '../../storage/workspace_store.dart';
import 'backup_catalog.dart';
import 'glassseek_archive.dart';

typedef BackupPreview = ({
  BackupCatalog catalog,
  String fingerprint,
  String localFingerprint,
  int conflicts,
  BackupUnlock unlock,
});

class BackupDependencyError implements Exception {
  const BackupDependencyError();
}

class BackupRepository {
  BackupRepository(
    this.history, {
    WorkspaceStore? workspace,
    ClassroomStore? classrooms,
    DraftAssetStore? attachments,
    ClassroomAudioJobStore? recordings,
    this.beforePublish,
  }) : _workspace = workspace ?? WorkspaceStore(profile: history.profile),
       _classrooms = classrooms ?? ClassroomStore(profile: history.profile),
       _attachments = attachments ?? DraftAssetStore(profile: history.profile),
       _recordings =
           recordings ?? ClassroomAudioJobStore(profile: history.profile);

  final LocalStore history;
  final WorkspaceStore _workspace;
  final ClassroomStore _classrooms;
  final DraftAssetStore _attachments;
  final ClassroomAudioJobStore _recordings;
  final Future<void> Function()? beforePublish;
  bool _restoring = false;

  Future<BackupCatalog> capture(BackupCancellation cancellation) async {
    cancellation.check();
    final saved = await history.readSessions();
    if (history.recoveryIssues.isNotEmpty) {
      throw StateError('Unreadable history');
    }
    final drafts = history.draftSnapshots;
    final offsets = history.readingOffsets;
    final usage = history.usageLedger;
    final rooms = <String, Map<String, dynamic>>{};
    if (!kIsWeb) {
      for (final room
          in saved.sessions
              .map((session) => session.classroomResourceId)
              .toSet()) {
        cancellation.check();
        final data = await _classrooms.readBackup(room);
        if (data != null) rooms[room] = data;
      }
    }
    final catalog = BackupCatalog(
      databaseVersion: history.databaseVersion,
      sessions: saved.sessions,
      activeId: saved.activeId,
      drafts: drafts,
      offsets: offsets,
      usage: usage,
      rooms: rooms,
      audio: kIsWeb ? const [] : await _recordings.readBackup(),
      workspace: kIsWeb ? const WorkspaceSnapshot() : await _workspace.read(),
      knowledge: await history.readKnowledgeForBackup(),
      generation: await history.readGenerationSettings(),
      appearance: await AppearanceStore(profile: history.profile).read(),
      budget: await history.readDailyUsageBudget(),
      sendHint: await history.readSendModeHintSeen(),
      templates: await PromptTemplateBook(profile: history.profile).read(),
    );
    catalog.validate();
    cancellation.check();
    return catalog;
  }

  Map<String, BackupStream> _assets(BackupCatalog catalog) => {
    for (final file in catalog.workspace.files)
      BackupCatalog.workspaceKey(file): () => _workspace.openBackupFile(file),
    for (final MapEntry(:key, value: (owner, file))
        in catalog.draftAssets.entries)
      key: () => _attachments.openRead(owner, file),
    for (final job in catalog.audio)
      BackupCatalog.audioKey(job): () async* {
        yield await _recordings.readAudio(job);
      },
  };

  Stream<List<int>> export(
    String password,
    BackupCancellation cancellation,
  ) async* {
    final catalog = await capture(cancellation);
    yield* BackupArchive.encode(
      manifest: catalog.toJson(),
      assets: _assets(catalog),
      password: password,
      cancellation: cancellation,
    );
  }

  Future<BackupPreview> inspect(
    BackupStream source,
    String password,
    BackupCancellation cancellation,
  ) async {
    late final BackupCatalog incoming;
    final result = await BackupArchive.decode(
      source: source,
      password: password,
      cancellation: cancellation,
      validate: (raw) => incoming = BackupCatalog.fromJson(raw),
    );
    try {
      final local = await capture(cancellation);
      return (
        catalog: incoming,
        fingerprint: result.fingerprint,
        localFingerprint: await _fingerprint(local),
        conflicts: local.conflictsWith(incoming),
        unlock: result.unlock,
      );
    } catch (_) {
      result.unlock.dispose();
      rethrow;
    }
  }

  Future<StorageProfile> restore(
    BackupStream source,
    BackupPreview preview,
    BackupPlan plan,
    BackupCancellation cancellation,
  ) async {
    if (_restoring) throw StateError('Restore already running');
    _restoring = true;
    final target = StorageProfile.staging();
    final restored = LocalStore.persistent(target);
    var published = false;
    var closed = false;
    try {
      final local = await capture(cancellation);
      if (await _fingerprint(local) != preview.localFingerprint) {
        throw StateError('Local data changed after preview');
      }
      final selection = local.apply(preview.catalog, plan);
      final catalog = selection.catalog;
      if (kIsWeb &&
          (catalog.rooms.isNotEmpty ||
              catalog.workspace.projects.isNotEmpty ||
              catalog.assetSizes.isNotEmpty ||
              catalog.workspace.pendingDeletions.isNotEmpty)) {
        throw UnsupportedError('Restore these sections on a native device');
      }
      final priorProjects = {
        for (final project in [
          ...local.workspace.projects,
          ...preview.catalog.workspace.projects,
        ])
          project.id,
      };
      final priorFiles = {
        for (final file in [
          ...local.workspace.files,
          ...preview.catalog.workspace.files,
        ])
          file.id,
      };
      final activeProjects = catalog.workspace.projects
          .map((item) => item.id)
          .toSet();
      final activeFiles = catalog.workspace.files
          .map((item) => item.id)
          .toSet();
      for (final session in catalog.sessions) {
        if (session.hasClassroomRecord &&
            !catalog.rooms.containsKey(session.classroomResourceId)) {
          throw const FormatException('Classroom record is missing');
        }
        if (priorProjects.contains(session.projectId) &&
                !activeProjects.contains(session.projectId) ||
            BackupCatalog.sentFor(session).any(
              (ref) =>
                  priorFiles.contains(ref.workspaceFileId) &&
                  !activeFiles.contains(ref.workspaceFileId),
            )) {
          throw const BackupDependencyError();
        }
      }
      final workspace = WorkspaceStore(profile: target);
      final queue = ClassroomAudioJobStore(profile: target);
      final classrooms = ClassroomStore(profile: target);
      final drafts = DraftAssetStore(profile: target);
      final writers = <String, Future<void> Function(Stream<List<int>>)>{
        for (final file in catalog.workspace.files)
          BackupCatalog.workspaceKey(file): (source) =>
              workspace.restoreBackupFile(file, source),
        for (final job in catalog.audio)
          BackupCatalog.audioKey(job): (source) async {
            await queue.retainStream(job, source);
          },
        for (final MapEntry(:key, value: (owner, file))
            in catalog.draftAssets.entries)
          key: (source) => drafts.restoreBackupFile(owner, file, source),
      };
      if (!kIsWeb) {
        await workspace.restoreBackup(catalog.workspace);
        for (final MapEntry(:key, :value) in catalog.rooms.entries) {
          cancellation.check();
          await classrooms.restoreBackup(key, value);
        }
      }
      await BackupArchive.decode(
        source: source,
        unlock: preview.unlock,
        cancellation: cancellation,
        expectedFingerprint: preview.fingerprint,
        readAsset: (id, bytes) async {
          if (selection.incomingAssets.contains(id)) {
            await writers.remove(id)!(bytes);
          } else {
            await bytes.drain<void>();
          }
        },
      );
      final currentFiles = _assets(local);
      for (final MapEntry(:key, :value) in writers.entries) {
        cancellation.check();
        final source = currentFiles[key];
        if (source == null) throw const FormatException('Restore file missing');
        await value(source());
      }
      await restored.saveGenerationSettings(catalog.generation);
      await restored.saveDailyUsageBudget(catalog.budget);
      if (catalog.sendHint) await restored.markSendModeHintSeen();
      await AppearanceStore(profile: target).write(catalog.appearance);
      await PromptTemplateBook(profile: target).save(catalog.templates);
      for (final entry in catalog.knowledge) {
        cancellation.check();
        await restored.saveKnowledge(entry);
      }
      restored
        ..usageLedger = catalog.usage
        ..draftSnapshots = catalog.drafts
        ..readingOffsets = catalog.offsets;
      await restored.saveSessions(catalog.sessions, catalog.activeId ?? '');
      final reloaded = await restored.retryRecovery();
      if (restored.recoveryIssues.isNotEmpty ||
          jsonEncode(reloaded.sessions.map((item) => item.toJson()).toList()) !=
              jsonEncode(
                catalog.sessions.map((item) => item.toJson()).toList(),
              )) {
        throw const FormatException('Restored history verification failed');
      }
      await beforePublish?.call();
      // Source stores are checked again before the switch. The normal UI holds
      // a mutation lease throughout, and publish rejects a stale active profile.
      if (await _fingerprint(await capture(cancellation)) !=
          preview.localFingerprint) {
        throw StateError('Local data changed during restore');
      }
      await restored.close();
      closed = true;
      cancellation.check();
      await target.publish(replacing: history.profile);
      published = true;
      return target;
    } finally {
      try {
        if (!closed) await restored.close();
      } finally {
        _restoring = false;
        if (!published) await _discard(target);
      }
    }
  }

  static Future<String> _fingerprint(BackupCatalog catalog) async =>
      (await Sha256().hash(
        utf8.encode(jsonEncode(catalog.toJson())),
      )).toString();

  Future<void> _discard(StorageProfile profile) async {
    // An interrupted publication may have committed. Keep anything this
    // installation now points to, even when the caller saw an I/O error.
    try {
      if ((await StorageProfile.readActive()).id == profile.id) return;
      if (!kIsWeb) {
        final directory = await profileDirectory(profile);
        if (await directory.exists()) await directory.delete(recursive: true);
      }
      await profile.discardPreferences();
      const secure = FlutterSecureStorage();
      for (final name in const [
        'glassseek_history_aes_key_v2',
        'glassseek_workspace_aes_key_v1',
        'glassseek_classroom_aes_key_v1',
        'glassseek_classroom_audio_jobs_key_v1',
        'glassseek_draft_assets_key_v1',
        'glassseek_prompt_templates_v1',
      ]) {
        await secure.delete(key: profile.key(name));
      }
    } on Exception {
      // Unpublished fallback data remains for diagnostics or later cleanup.
    }
  }
}

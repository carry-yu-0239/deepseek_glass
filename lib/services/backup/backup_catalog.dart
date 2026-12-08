import 'dart:convert';

import '../../models/appearance_settings.dart';
import '../../models/chat_message.dart';
import '../../models/classroom_audio_job.dart';
import '../../models/draft_snapshot.dart';
import '../../models/generation_settings.dart';
import '../../models/knowledge_entry.dart';
import '../../models/sent_attachment.dart';
import '../../models/usage.dart';
import '../../models/workspace.dart';
import '../../screens/prompt_templates.dart';
import '../../storage/history_database.dart';
import '../../storage/classroom_store.dart';
import '../../storage/draft_asset_store.dart';
import '../../storage/workspace_store.dart';

enum BackupSection {
  history('对话和课堂'),
  workspace('项目和资料库'),
  knowledge('知识收藏'),
  settings('设置和提示词'),
  usage('用量记录');

  const BackupSection(this.label);
  final String label;
}

enum BackupMode { replace, merge }

enum BackupConflict { keepLocal, useBackup }

typedef BackupPlan = ({
  Set<BackupSection> sections,
  BackupMode mode,
  BackupConflict conflict,
});

class BackupCatalog {
  BackupCatalog({
    required this.databaseVersion,
    required this.sessions,
    required this.activeId,
    required this.drafts,
    required this.offsets,
    required this.rooms,
    required this.audio,
    required this.workspace,
    required this.knowledge,
    required this.generation,
    required this.appearance,
    required this.budget,
    required this.sendHint,
    required this.templates,
    required this.usage,
  });

  final int databaseVersion;
  final List<ChatSession> sessions;
  final String? activeId;
  final Map<String, DraftSnapshot> drafts;
  final Map<String, double> offsets;
  final Map<String, Map<String, dynamic>> rooms;
  final List<AudioJob> audio;
  final WorkspaceSnapshot workspace;
  final List<KnowledgeEntry> knowledge;
  final GenerationSettings generation;
  final AppearanceSettings appearance;
  final double? budget;
  final bool sendHint;
  final List<PromptTemplate> templates;
  final DeepSeekUsage usage;

  static String workspaceKey(WorkspaceFile file) => 'workspace:${file.id}';
  static String audioKey(AudioJob job) =>
      'audio:${jsonEncode([job.classroomId, job.chunkId])}';
  static String draftKey(String owner, DraftAttachment file) =>
      'draft:${jsonEncode([owner, file.assetId])}';

  static Iterable<SentAttachmentReference> sentFor(ChatSession session) sync* {
    for (final message in session.messages) {
      yield* message.sentAttachments.values;
      for (final version in message.previousReplies) {
        yield* version.restore().sentAttachments.values;
      }
    }
  }

  Map<String, (String, DraftAttachment)> get draftAssets {
    final assets = <String, (String, DraftAttachment)>{};
    void add(String owner, DraftAttachment item) {
      final key = draftKey(owner, item);
      final existing = assets[key]?.$2;
      if (existing != null &&
          (item.name != existing.name || item.size != existing.size)) {
        throw const FormatException('Conflicting local attachment metadata');
      }
      assets[key] = (owner, item);
    }

    for (final MapEntry(key: id, value: draft) in drafts.entries) {
      for (final file in draft.attachments) {
        add(id, file);
      }
    }
    for (final session in sessions) {
      for (final ref in sentFor(session)) {
        if (ref.local case final item?) add(ref.ownerId!, item);
      }
    }
    return assets;
  }

  Map<String, int> get assetSizes => {
    for (final value in workspace.files) workspaceKey(value): value.size,
    for (final MapEntry(:key, :value) in draftAssets.entries)
      key: value.$2.size,
    for (final job in audio) audioKey(job): job.byteLength,
  };

  Map<String, dynamic> toJson() => {
    'catalogVersion': 1,
    'databaseVersion': databaseVersion,
    'sessions': [for (final session in sessions) session.toJson()],
    'active': activeId,
    'drafts': drafts.map((id, draft) => MapEntry(id, draft.toJson())),
    'offsets': offsets,
    'rooms': rooms,
    'audio': [for (final job in audio) job.toJson()],
    'projects': [for (final project in workspace.projects) project.toJson()],
    'files': [for (final file in workspace.files) file.toJson()],
    'pendingProjectDeletions': workspace.pendingDeletions.map(
      (key, ids) => MapEntry(key, ids.toList()),
    ),
    'knowledge': [for (final item in knowledge) item.toJson()],
    'generation': generation.toJson(),
    'appearance': appearance.toJson(),
    'budget': budget,
    'sendHint': sendHint,
    'templates': [for (final value in templates) value.toJson()],
    'usage': usage.toJson(),
    'assets': assetSizes,
  };

  factory BackupCatalog.fromJson(Map<String, dynamic> raw) {
    final version = raw['databaseVersion'];
    if (raw['catalogVersion'] != 1 ||
        version is! int ||
        version < 0 ||
        version > historySchemaVersion) {
      throw const FormatException('Unsupported backup database version');
    }
    final history = (raw['sessions'] as List)
        .cast<Map<String, dynamic>>()
        .map(ChatSession.fromJson)
        .toList();
    final catalog = BackupCatalog(
      databaseVersion: version,
      sessions: history,
      activeId: raw['active'] as String?,
      drafts: (raw['drafts'] as Map<String, dynamic>).map(
        (key, value) => MapEntry(key, DraftSnapshot.fromJson(value as Map)),
      ),
      offsets: (raw['offsets'] as Map<String, dynamic>).map(
        (key, value) => MapEntry(key, (value as num).toDouble()),
      ),
      rooms: (raw['rooms'] as Map<String, dynamic>)
          .cast<String, Map<String, dynamic>>(),
      audio: (raw['audio'] as List)
          .cast<Map<String, dynamic>>()
          .map(AudioJob.fromJson)
          .toList(),
      workspace: WorkspaceSnapshot(
        projects: (raw['projects'] as List)
            .cast<Map<String, dynamic>>()
            .map(ChatProject.fromJson)
            .toList(),
        files: (raw['files'] as List)
            .cast<Map<String, dynamic>>()
            .map(WorkspaceFile.fromJson)
            .toList(),
        pendingDeletions:
            (raw['pendingProjectDeletions'] as Map<String, dynamic>).map(
              (id, files) =>
                  MapEntry(id, (files as List).cast<String>().toSet()),
            ),
      ),
      knowledge: (raw['knowledge'] as List)
          .cast<Map>()
          .map(KnowledgeEntry.fromJson)
          .toList(),
      generation: GenerationSettings.fromJson(
        raw['generation'] as Map<String, dynamic>,
      ),
      appearance: AppearanceSettings.fromJson(
        raw['appearance'] as Map<String, dynamic>,
      ),
      budget: (raw['budget'] as num?)?.toDouble(),
      sendHint: raw['sendHint'] as bool,
      templates: (raw['templates'] as List)
          .cast<Map<String, dynamic>>()
          .map(PromptTemplate.fromJson)
          .toList(),
      usage: DeepSeekUsage.fromJson(raw['usage'] as Map),
    );
    catalog.validate();
    final sizes = catalog.assetSizes;
    final claimed = raw['assets'] as Map;
    if (sizes.length != claimed.length ||
        !sizes.entries.every((entry) => claimed[entry.key] == entry.value)) {
      throw const FormatException('Backup asset inventory mismatch');
    }
    final usage = (raw['usage'] as Map)['requests'] as List;
    if (usage.length != catalog.usage.requests) {
      throw const FormatException('Invalid usage records');
    }
    return catalog;
  }

  void validate() {
    WorkspaceStore.validateBackup(workspace);
    for (final MapEntry(:key, :value) in rooms.entries) {
      if (key.trim().isEmpty || key.length > 160) {
        throw const FormatException('Invalid classroom identity');
      }
      ClassroomStore.decodeBackup(value);
    }
    for (final (owner, file) in draftAssets.values) {
      DraftAssetStore.validateBackupFile(owner, file);
    }
    final ids = sessions.map((session) => session.id).toSet();
    if (ids.length != sessions.length ||
        (activeId != null && !ids.contains(activeId)) ||
        !ids.containsAll([...drafts.keys, ...offsets.keys]) ||
        offsets.values.any((offset) => !offset.isFinite || offset < 0) ||
        audio.map(audioKey).toSet().length != audio.length ||
        workspace.files.map(workspaceKey).toSet().length !=
            workspace.files.length ||
        workspace.projects.map((item) => item.id).toSet().length !=
            workspace.projects.length ||
        knowledge.map((item) => item.id).toSet().length != knowledge.length ||
        templates.map((item) => item.id).toSet().length != templates.length) {
      throw const FormatException('Invalid backup inventory');
    }
    if (draftAssets.values.fold(0, (sum, item) => sum + item.$2.size) >
        512 * 1024 * 1024) {
      throw const FormatException('Draft attachments exceed storage limit');
    }
  }

  int conflictsWith(BackupCatalog other) {
    final left = _comparable();
    final right = other._comparable();
    return left.entries
        .where(
          (entry) =>
              right.containsKey(entry.key) && entry.value != right[entry.key],
        )
        .length;
  }

  Map<String, String> _comparable() => {
    for (final item in sessions)
      'session:${item.id}': jsonEncode([
        item.toJson(),
        drafts[item.id]?.toJson(),
        offsets[item.id],
      ]),
    for (final MapEntry(:key, :value) in rooms.entries)
      'room:$key': jsonEncode(value),
    for (final item in audio) audioKey(item): jsonEncode(item.toJson()),
    for (final item in workspace.projects)
      'project:${item.id}': jsonEncode(item.toJson()),
    for (final item in workspace.files)
      workspaceKey(item): jsonEncode(item.toJson()),
    for (final item in knowledge)
      'knowledge:${item.id}': jsonEncode(item.toJson()),
    for (final item in usage.records)
      'usage:${item.id}': jsonEncode(item.toJson()),
    for (final item in templates)
      'template:${item.id}': jsonEncode(item.toJson()),
  };

  ({BackupCatalog catalog, Set<String> incomingAssets}) apply(
    BackupCatalog incoming,
    BackupPlan plan,
  ) {
    if (plan.sections.isEmpty)
      throw const FormatException('Empty restore selection');
    final replace = plan.mode == BackupMode.replace;
    final preferIncoming = plan.conflict == BackupConflict.useBackup;
    bool selected(BackupSection section) => plan.sections.contains(section);
    Map<String, T> combine<T>(
      BackupSection section,
      Map<String, T> local,
      Map<String, T> remote,
    ) {
      if (!selected(section)) return local;
      if (replace) return remote;
      return {
        ...local,
        for (final entry in remote.entries)
          if (preferIncoming || !local.containsKey(entry.key))
            entry.key: entry.value,
      };
    }

    final history = combine(
      BackupSection.history,
      {for (final item in sessions) item.id: (this, item)},
      {for (final item in incoming.sessions) item.id: (incoming, item)},
    );
    final work = BackupSection.workspace;
    final recorded = BackupSection.history;
    final files = combine(
      work,
      {for (final item in workspace.files) workspaceKey(item): (this, item)},
      {
        for (final item in incoming.workspace.files)
          workspaceKey(item): (incoming, item),
      },
    );
    final queued = combine(
      recorded,
      {for (final item in audio) audioKey(item): (this, item)},
      {for (final item in incoming.audio) audioKey(item): (incoming, item)},
    );
    final preferSettings =
        selected(BackupSection.settings) && (replace || preferIncoming);
    final settings = preferSettings ? incoming : this;
    final active = selected(recorded) && (replace || preferIncoming)
        ? incoming.activeId ?? activeId
        : activeId ?? incoming.activeId;
    final projects = combine(
      work,
      {for (final item in workspace.projects) item.id: item},
      {for (final item in incoming.workspace.projects) item.id: item},
    );
    final pending = combine(
      work,
      workspace.pendingDeletions,
      incoming.workspace.pendingDeletions,
    );
    final liveFiles = {for (final value in files.values) value.$2.id};
    final catalog = BackupCatalog(
      databaseVersion: databaseVersion,
      sessions: history.values.map((pair) => pair.$2).toList(),
      activeId: history.containsKey(active) ? active : history.keys.firstOrNull,
      drafts: {
        for (final MapEntry(:key, :value) in history.entries)
          if (value.$1.drafts[key] case final draft?) key: draft,
      },
      offsets: {
        for (final MapEntry(:key, :value) in history.entries)
          if (value.$1.offsets[key] case final offset?) key: offset,
      },
      rooms: combine(recorded, rooms, incoming.rooms),
      audio: queued.values.map((pair) => pair.$2).toList(),
      workspace: WorkspaceSnapshot(
        projects: projects.values.toList(),
        files: files.values.map((pair) => pair.$2).toList(),
        pendingDeletions: {
          for (final entry in pending.entries)
            if (!projects.containsKey(entry.key))
              entry.key: entry.value.difference(liveFiles),
        },
      ),
      knowledge: combine(
        BackupSection.knowledge,
        {for (final item in knowledge) item.id: item},
        {for (final item in incoming.knowledge) item.id: item},
      ).values.toList(),
      generation: settings.generation,
      appearance: settings.appearance,
      budget: settings.budget,
      sendHint: settings.sendHint,
      templates: combine(
        BackupSection.settings,
        {for (final item in templates) item.id: item},
        {for (final item in incoming.templates) item.id: item},
      ).values.toList(),
      usage: DeepSeekUsage(
        combine(
          BackupSection.usage,
          {for (final item in usage.records) item.id: item},
          {for (final item in incoming.usage.records) item.id: item},
        ).values,
      ),
    );
    catalog.validate();
    final localDrafts = draftAssets;
    final backupDrafts = incoming.draftAssets;
    final incomingAssets = <String>{
      for (final MapEntry(:key, :value) in files.entries)
        if (identical(value.$1, incoming)) key,
      for (final MapEntry(:key, :value) in queued.entries)
        if (identical(value.$1, incoming)) key,
      for (final MapEntry(:key, :value) in catalog.draftAssets.entries)
        if (backupDrafts[key] case final remote?
            when remote.$2.name == value.$2.name &&
                remote.$2.size == value.$2.size &&
                (!localDrafts.containsKey(key) ||
                    (selected(recorded) && (replace || preferIncoming))))
          key,
    };
    return (catalog: catalog, incomingAssets: incomingAssets);
  }
}

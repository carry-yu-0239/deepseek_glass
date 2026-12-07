import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/chat_message.dart';
import '../models/draft_snapshot.dart';
import '../models/generation_settings.dart';
import '../models/knowledge_entry.dart';
import '../models/usage.dart';

enum LocalRecordKind { conversation, view, usage }

/// Names only the affected logical record. The original slot stays encrypted
/// and untouched; a read-only session does not attempt automatic repair.
class LocalRecoveryIssue {
  const LocalRecoveryIssue(this.kind, this.sessionId);
  final LocalRecordKind kind;
  final String? sessionId;
}

class LocalStore {
  static const _secure = FlutterSecureStorage();
  static const _keyName = 'deepseek_api_key';
  static const _historyName = 'glassseek_history_v1';
  static const _encryptedName = 'glassseek_sessions_v2';
  static const _encryptionKeyName = 'glassseek_history_aes_key_v2';
  static const _manifestName = 'glassseek_sessions_v3_manifest';
  static const _recordPrefix = 'glassseek_sessions_v3_record_';
  static const _recordIds = Uuid();

  final _cipher = AesGcm.with256bits();
  final _sha = Sha256();
  Future<void> _writeTail = Future.value();
  SecretKey? _key;
  _HistoryIndex? _index;
  bool _verifiedCommittedRecords = false;
  final _recoveryIssues = <LocalRecoveryIssue>[];
  List<LocalRecoveryIssue> get recoveryIssues =>
      List.unmodifiable(_recoveryIssues);
  final _recordHashes = <String, Hash>{};
  final _snapshottedIds = <String>{};
  final _uncommittedRecords = <String, String>{};
  DeepSeekUsage? _committedLedger;
  final _drafts = <String, DraftSnapshot>{};
  final _scrollOffsets = <String, double>{};
  Map<String, DraftSnapshot>? _nextDrafts, _uncommittedDrafts;
  Map<String, double>? _nextOffsets, _uncommittedOffsets;
  int _saveRevision = 0;

  /// Optional dirty and view state for the next save. Values are captured
  /// synchronously by saveSessions so pending saves do not share mutable state.
  Set<String>? dirtySessionIds;

  /// One-shot policy: an explicitly rejected UI transaction must not be
  /// silently replayed by a later checkpoint. Ordinary draft retries remain.
  bool keepFailedSave = true;
  Map<String, DraftSnapshot> get draftSnapshots => Map.of(_drafts);
  set draftSnapshots(Map<String, DraftSnapshot> value) =>
      _nextDrafts = Map.of(value);

  // Keep the original text-only caller contract until all composer writes use
  // complete snapshots. The legacy encrypted view field remains readable.
  Map<String, String> get draftTexts => {
    for (final entry in _drafts.entries)
      if (entry.value.text.isNotEmpty) entry.key: entry.value.text,
  };
  set draftTexts(Map<String, String> value) => draftSnapshots = {
    for (final entry in value.entries)
      entry.key: DraftSnapshot(text: entry.value),
  };
  Map<String, double> get readingOffsets => Map.of(_scrollOffsets);
  set readingOffsets(Map<String, double> value) => _nextOffsets = Map.of(value);
  DeepSeekUsage usageLedger = DeepSeekUsage();

  static const _settingsName = 'glassseek_generation_settings_v1';

  static const _sendHintName = 'glassseek_send_mode_hint_seen';
  Future<bool> readSendModeHintSeen() async =>
      (await SharedPreferences.getInstance()).getBool(_sendHintName) ?? false;
  Future<void> markSendModeHintSeen() async {
    await (await SharedPreferences.getInstance()).setBool(_sendHintName, true);
  }

  Future<GenerationSettings> readGenerationSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_settingsName);
    if (raw == null) return const GenerationSettings();
    try {
      return GenerationSettings.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } on Object {
      return const GenerationSettings();
    }
  }

  Future<void> saveGenerationSettings(GenerationSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(_settingsName, jsonEncode(settings.toJson()))) {
      throw StateError('无法保存设置');
    }
  }

  static const _budgetName = 'glassseek_daily_usage_budget_cny';
  Future<double?> readDailyUsageBudget() async {
    final value = (await SharedPreferences.getInstance()).getDouble(
      _budgetName,
    );
    return value != null && value.isFinite && value > 0 ? value : null;
  }

  Future<void> saveDailyUsageBudget(double? value) async {
    final prefs = await SharedPreferences.getInstance();
    if (value == null) {
      if (!await prefs.remove(_budgetName)) throw StateError('无法保存额度');
    } else {
      if (!value.isFinite || value <= 0 || value > 100000)
        throw ArgumentError.value(value);
      if (!await prefs.setDouble(_budgetName, value))
        throw StateError('无法保存额度');
    }
  }

  static const _knowledgePrefix = 'glassseek_knowledge_v1_';
  static const _maxKnowledgeItems = 240;

  Future<List<KnowledgeEntry>> readKnowledge() => _enqueue(() async {
    final prefs = await SharedPreferences.getInstance();
    final valid = <KnowledgeEntry>[];
    for (final name in prefs.getKeys().where(
      (key) => key.startsWith(_knowledgePrefix),
    )) {
      final id = name.substring(_knowledgePrefix.length);
      if (!KnowledgeEntry.validId(id)) continue;
      try {
        final encoded = prefs.getString(name);
        if (encoded == null || encoded.length > 24 * 1024) continue;
        final entry = KnowledgeEntry.fromJson(
          jsonDecode(await _decrypt(prefs, name)) as Map,
        );
        if (entry.id == id) valid.add(entry);
      } on Object {
        // An unreadable item cannot be interpreted or returned as a source.
        // Leave its encrypted bytes untouched; other records still load.
      }
    }
    valid.sort((a, b) => b.savedAt.compareTo(a.savedAt));
    return List.unmodifiable(valid);
  });

  Future<void> saveKnowledge(KnowledgeEntry entry) => _enqueue(() async {
    final prefs = await SharedPreferences.getInstance();
    final name = '$_knowledgePrefix${entry.id}';
    if (!prefs.containsKey(name) &&
        prefs
                .getKeys()
                .where((key) => key.startsWith(_knowledgePrefix))
                .length >=
            _maxKnowledgeItems) {
      throw StateError('知识收藏已满');
    }
    await _setEncrypted(prefs, name, utf8.encode(jsonEncode(entry.toJson())));
  });

  Future<void> removeKnowledge(String id) => _enqueue(() async {
    if (!KnowledgeEntry.validId(id)) throw ArgumentError.value(id);
    final prefs = await SharedPreferences.getInstance();
    final name = '$_knowledgePrefix$id';
    if (prefs.containsKey(name) && !await prefs.remove(name)) {
      throw StateError('无法移除知识收藏');
    }
  });

  Future<String?> readApiKey() => _secure.read(key: _keyName);
  Future<void> saveApiKey(String value) =>
      _secure.write(key: _keyName, value: value.trim());
  Future<void> clearApiKey() => _secure.delete(key: _keyName);

  Future<SecretKey> _historyKey({required bool create}) async {
    if (_key case final cached?) return cached;
    final existing = await _secure.read(key: _encryptionKeyName);
    if (existing != null) return _key = SecretKey(base64Decode(existing));
    if (!create) throw StateError('本地会话加密密钥丢失。');
    final key = await _cipher.newSecretKey();
    await _secure.write(
      key: _encryptionKeyName,
      value: base64Encode(await key.extractBytes()),
    );
    return _key = key;
  }

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final next = _writeTail.then((_) => operation());
    _writeTail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<String> _decrypt(
    SharedPreferences prefs,
    String name, {
    bool legacy = false,
  }) async {
    final encoded = prefs.getString(name);
    if (encoded == null) throw StateError('本地会话记录缺失。');
    final box = SecretBox.fromConcatenation(
      base64Decode(encoded),
      nonceLength: 12,
      macLength: 16,
    );
    return utf8.decode(
      await _cipher.decrypt(
        box,
        secretKey: await _historyKey(create: false),
        aad: legacy ? const [] : utf8.encode(name),
      ),
    );
  }

  Future<void> _setEncrypted(
    SharedPreferences prefs,
    String name,
    List<int> bytes,
  ) async {
    final encrypted = await _cipher.encrypt(
      bytes,
      secretKey: await _historyKey(create: true),
      aad: utf8.encode(name),
    );
    if (!await prefs.setString(name, base64Encode(encrypted.concatenation()))) {
      throw StateError('无法保存本地会话。');
    }
  }

  Future<void> _initialize(SharedPreferences prefs) async {
    if (_index != null) return;
    if (prefs.containsKey(_manifestName)) {
      final raw = jsonDecode(await _decrypt(prefs, _manifestName)) as Map;
      final index = _HistoryIndex.fromJson(raw);
      final drafts = <String, DraftSnapshot>{};
      final offsets = <String, double>{};
      for (final entry in index.views.entries) {
        try {
          final view = jsonDecode(await _decrypt(prefs, entry.value)) as Map;
          final DraftSnapshot? draft;
          if (view['draftV1'] case final Map value) {
            draft = DraftSnapshot.fromJson(value);
          } else if (view['draft'] case final String text) {
            draft = DraftSnapshot(text: text);
          } else {
            draft = null;
          }
          final scroll = view['scroll'];
          if (scroll != null &&
              (scroll is! num || !scroll.isFinite || scroll < 0)) {
            throw const FormatException('Invalid history view offset');
          }
          if (draft != null) drafts[entry.key] = draft;
          if (scroll is num) offsets[entry.key] = scroll.toDouble();
        } on Object {
          _recoveryIssues.add(
            LocalRecoveryIssue(LocalRecordKind.view, entry.key),
          );
        }
      }
      final usage = index.usage;
      if (usage != null) {
        try {
          usageLedger = DeepSeekUsage.fromJson(
            jsonDecode(await _decrypt(prefs, usage)) as Map,
          );
        } on Object {
          _recoveryIssues.add(
            const LocalRecoveryIssue(LocalRecordKind.usage, null),
          );
        }
      }
      _committedLedger = usageLedger;
      _drafts.addAll(drafts);
      _scrollOffsets.addAll(offsets);
      _index = index;
      return;
    }

    final List<ChatSession> sessions;
    final String? activeId;
    if (prefs.containsKey(_encryptedName)) {
      final whole =
          jsonDecode(await _decrypt(prefs, _encryptedName, legacy: true))
              as Map;
      final ledger = whole['usage'];
      if (ledger is Map) usageLedger = DeepSeekUsage.fromJson(ledger);
      sessions = (whole['sessions'] as List)
          .map(
            (json) =>
                ChatSession.fromJson(Map<String, dynamic>.from(json as Map)),
          )
          .toList();
      activeId = whole['activeId'] as String?;
    } else if (prefs.getString(_historyName) case final legacy?) {
      final messages = (jsonDecode(legacy) as List)
          .map(
            (json) =>
                ChatMessage.fromJson(Map<String, dynamic>.from(json as Map)),
          )
          .toList();
      final session = ChatSession(messages: messages);
      sessions = [session];
      activeId = session.id;
    } else {
      _index = const _HistoryIndex();
      _committedLedger = usageLedger;
      _verifiedCommittedRecords = true;
      return;
    }

    // Keep all old data unless and until the encrypted v3 commit succeeds.
    await _commit(
      prefs,
      ids: sessions.map((session) => session.id),
      activeId: activeId,
      snapshots: {
        for (final session in sessions)
          session.id: jsonEncode(session.toJson()),
      },
      ledger: usageLedger,
      force: true,
    );
  }

  Future<List<ChatSession>> _readCommittedSessions(
    SharedPreferences prefs,
  ) async {
    final sessions = <ChatSession>[];
    Object? firstError;
    StackTrace? firstStack;
    _recoveryIssues.removeWhere(
      (issue) => issue.kind == LocalRecordKind.conversation,
    );
    for (final entry in _index!.records.entries) {
      try {
        final raw = await _decrypt(prefs, entry.value);
        final session = ChatSession.fromJson(
          jsonDecode(raw) as Map<String, dynamic>,
        );
        if (session.id != entry.key) throw StateError('本地会话索引不匹配。');
        _recordHashes[entry.key] = await _sha.hash(utf8.encode(raw));
        sessions.add(session);
      } on Object catch (error, stack) {
        _recordHashes.remove(entry.key);
        _recoveryIssues.add(
          LocalRecoveryIssue(LocalRecordKind.conversation, entry.key),
        );
        firstError ??= error;
        firstStack ??= stack;
      }
    }
    _verifiedCommittedRecords = true;
    if (sessions.isEmpty && firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
    return sessions;
  }

  Future<({List<ChatSession> sessions, String? activeId})> readSessions() {
    final revision = _saveRevision;
    return _enqueue(() async {
      final prefs = await SharedPreferences.getInstance();
      await _initialize(prefs);
      final index = _index!;
      final sessions = await _readCommittedSessions(prefs);
      if (revision == _saveRevision) {
        _snapshottedIds
          ..clear()
          ..addAll(index.records.keys);
      }
      if (_recoveryIssues.isEmpty && prefs.containsKey(_manifestName)) {
        await _removeObsolete(prefs, index);
      }
      final activeId = sessions.any((session) => session.id == index.activeId)
          ? index.activeId
          : sessions.firstOrNull?.id;
      return (sessions: sessions, activeId: activeId);
    });
  }

  /// Recheck after the storage/key becomes available. No ciphertext is
  /// replaced merely because this action was requested.
  Future<({List<ChatSession> sessions, String? activeId})>
  retryRecovery() async {
    await _enqueue(() async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      _key = null;
      _index = null;
      _recoveryIssues.clear();
      _recordHashes.clear();
      _snapshottedIds.clear();
      _uncommittedRecords.clear();
      _uncommittedDrafts = null;
      _uncommittedOffsets = null;
      _drafts.clear();
      _scrollOffsets.clear();
      _committedLedger = null;
      usageLedger = DeepSeekUsage();
      _verifiedCommittedRecords = false;
    });
    return readSessions();
  }

  /// [dirtySessionIds] is an optional caller guarantee that only these
  /// conversations changed. New conversations are automatically captured.
  /// Null keeps the original whole-list API semantics. Supplied view maps
  /// replace previous values; absent maps retain them.
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) {
    final retryFailed = keepFailedSave;
    keepFailedSave = true;
    final dirtyIds = dirtySessionIds;
    final draftSnapshot = _nextDrafts;
    final scrollSnapshot = _nextOffsets;
    dirtySessionIds = null;
    _nextDrafts = null;
    _nextOffsets = null;
    if (_recoveryIssues.isNotEmpty) {
      return Future.error(StateError('本地会话处于只读恢复状态。'));
    }
    final ids = [for (final session in sessions) session.id];
    final idSet = ids.toSet();
    if (idSet.length != ids.length) {
      throw ArgumentError('Duplicate session IDs');
    }
    // Snapshot mutable models synchronously, but only stringify dirty/new IDs.
    // Values captured by a queued operation are unaffected by later edits.
    final snapshots = {
      for (final session in sessions)
        if (dirtyIds == null ||
            dirtyIds.contains(session.id) ||
            !_snapshottedIds.contains(session.id))
          session.id: jsonEncode(session.toJson()),
    };
    _snapshottedIds
      ..clear()
      ..addAll(ids);
    _saveRevision++;
    final ledger = usageLedger;
    return _enqueue(() async {
      final prefs = await SharedPreferences.getInstance();
      await _initialize(prefs);
      if (!_verifiedCommittedRecords) await _readCommittedSessions(prefs);
      if (_recoveryIssues.isNotEmpty) throw StateError('本地会话处于只读恢复状态。');
      final previousRecords = retryFailed
          ? null
          : Map<String, String>.of(_uncommittedRecords);
      final previousDrafts = _uncommittedDrafts;
      final previousOffsets = _uncommittedOffsets;
      // Preserve snapshots from a failed write for later queued metadata-only
      // saves, while the latest snapshot wins for each ID. Deletion wins too.
      _uncommittedRecords.addAll(snapshots);
      _uncommittedRecords.removeWhere((id, _) => !idSet.contains(id));
      if (draftSnapshot != null) _uncommittedDrafts = draftSnapshot;
      if (scrollSnapshot != null) _uncommittedOffsets = scrollSnapshot;
      try {
        await _commit(
          prefs,
          ids: ids,
          activeId: activeId,
          snapshots: _uncommittedRecords,
          drafts: _uncommittedDrafts,
          scrollOffsets: _uncommittedOffsets,
          ledger: ledger,
        );
      } catch (_) {
        if (previousRecords != null) {
          _uncommittedRecords
            ..clear()
            ..addAll(previousRecords);
          _uncommittedDrafts = previousDrafts;
          _uncommittedOffsets = previousOffsets;
        }
        rethrow;
      }
      _uncommittedRecords.clear();
      _uncommittedDrafts = null;
      _uncommittedOffsets = null;
    });
  }

  Future<void> _commit(
    SharedPreferences prefs, {
    required Iterable<String> ids,
    required String? activeId,
    required Map<String, String> snapshots,
    required DeepSeekUsage ledger,
    Map<String, DraftSnapshot>? drafts,
    Map<String, double>? scrollOffsets,
    bool force = false,
  }) async {
    final old = _index ?? const _HistoryIndex();
    final nextRecords = <String, String>{};
    final nextViews = <String, String>{};
    final nextHashes = <String, Hash>{};
    final nextDrafts = <String, DraftSnapshot>{};
    final nextOffsets = <String, double>{};
    var usage = old.usage;
    Future<String> writeRecord(List<int> bytes) async {
      final name = '$_recordPrefix${_recordIds.v4()}';
      await _setEncrypted(prefs, name, bytes);
      return name;
    }

    try {
      for (final id in ids) {
        final snapshot = snapshots[id];
        final existing = old.records[id];
        final oldHash = _recordHashes[id];
        if (snapshot != null) {
          final bytes = utf8.encode(snapshot);
          final hash = await _sha.hash(bytes);
          nextHashes[id] = hash;
          nextRecords[id] = existing != null && hash == oldHash
              ? existing
              : await writeRecord(bytes);
        } else if (existing != null) {
          nextRecords[id] = existing;
          if (oldHash != null) nextHashes[id] = oldHash;
        } else {
          throw StateError('缺少需保存的会话快照。');
        }

        final draft = (drafts ?? _drafts)[id];
        final offset = (scrollOffsets ?? _scrollOffsets)[id];
        final hasDraft = draft != null && !draft.isEmpty;
        final hasOffset = offset != null && offset.isFinite && offset >= 0;
        if (!hasDraft && !hasOffset) continue;
        if (hasDraft) nextDrafts[id] = draft;
        if (hasOffset) nextOffsets[id] = offset;
        final existingView = old.views[id];
        nextViews[id] =
            existingView != null &&
                jsonEncode(nextDrafts[id]?.toJson()) ==
                    jsonEncode(_drafts[id]?.toJson()) &&
                nextOffsets[id] == _scrollOffsets[id]
            ? existingView
            : await writeRecord(
                utf8.encode(
                  jsonEncode({
                    if (hasDraft && draft.text.isNotEmpty) 'draft': draft.text,
                    if (hasDraft &&
                        (draft.attachments.isNotEmpty ||
                            draft.references.isNotEmpty ||
                            draft.quotes.isNotEmpty ||
                            draft.updatedAt != null))
                      'draftV1': draft.toJson(),
                    if (hasOffset) 'scroll': offset,
                  }),
                ),
              );
      }
      if (force ||
          !identical(ledger, _committedLedger) ||
          usage == null && ledger.requests > 0) {
        usage = ledger.requests == 0
            ? null
            : await writeRecord(utf8.encode(jsonEncode(ledger.toJson())));
      }
      final next = _HistoryIndex(
        records: nextRecords,
        views: nextViews,
        activeId: activeId,
        usage: usage,
      );
      final nextJson = jsonEncode(next.toJson());
      if (force || nextJson != jsonEncode(old.toJson())) {
        // Records are immutable and written first. Readers can see either
        // complete index, not a partially rewritten conversation. This does
        // not change the OS durability guarantees of SharedPreferences.
        await _setEncrypted(prefs, _manifestName, utf8.encode(nextJson));
      }
      _index = next;
      _committedLedger = ledger;
      _recordHashes
        ..clear()
        ..addAll(nextHashes);
      _drafts
        ..clear()
        ..addAll(nextDrafts);
      _scrollOffsets
        ..clear()
        ..addAll(nextOffsets);
    } on Object {
      // SharedPreferences mutates its Dart-side cache before platform success.
      // Don't let an unsuccessful marker write masquerade as a committed one.
      try {
        await prefs.reload();
      } on Object {
        // Preserve the original write error.
      }
      rethrow;
    }

    if (prefs.containsKey(_manifestName)) {
      await _removeObsolete(prefs, _index!);
    }
  }

  Future<void> _removeObsolete(
    SharedPreferences prefs,
    _HistoryIndex index,
  ) async {
    final live = {...index.records.values, ...index.views.values, index.usage};
    for (final key in prefs.getKeys()) {
      if (key != _historyName &&
          key != _encryptedName &&
          (!key.startsWith(_recordPrefix) || live.contains(key))) {
        continue;
      }
      try {
        if (!await prefs.remove(key)) await prefs.reload();
      } on Object {
        // Stale v3 slots remain encrypted. Retrying cleanup must not invalidate
        // a successfully published marker (or delete a legitimate live slot).
        try {
          await prefs.reload();
        } on Object {
          // Retried on the next successful history read/save.
        }
      }
    }
  }
}

class _HistoryIndex {
  const _HistoryIndex({
    this.records = const {},
    this.views = const {},
    this.activeId,
    this.usage,
  });

  final Map<String, String> records;
  final Map<String, String> views;
  final String? activeId;
  final String? usage;

  Map<String, Object?> toJson() => {
    'activeId': activeId,
    'records': records,
    'views': views,
    'usage': usage,
  };

  factory _HistoryIndex.fromJson(Map raw) => _HistoryIndex(
    activeId: raw['activeId'] as String?,
    records: Map<String, String>.from(raw['records'] as Map),
    views: Map<String, String>.from(raw['views'] as Map),
    usage: raw['usage'] as String?,
  );
}

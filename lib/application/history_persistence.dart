import 'dart:async';

import '../models/chat_message.dart';
import '../models/draft_snapshot.dart';
import '../storage/local_store.dart';

/// Values projected from the current application state at the write boundary.
/// LocalStore takes its own eager snapshot before it enqueues disk I/O.
class HistorySaveSnapshot {
  const HistorySaveSnapshot({
    required this.sessions,
    required this.activeId,
    required this.drafts,
    required this.readingOffsets,
  });

  final List<ChatSession> sessions;
  final String activeId;
  final Map<String, DraftSnapshot> drafts;
  final Map<String, double> readingOffsets;
}

/// Identifies one staged history mutation. Its owner ends it only after
/// applying the committed change, or after abandoning a failed write.
class HistoryWriteLease {
  HistoryWriteLease._();

  final Completer<void> _finished = Completer<void>();
}

/// Owns the dirty set, save ordering and mutation gate for one application's
/// history. The caller still owns session/composer state and UI publication.
class HistoryPersistence {
  HistoryPersistence(this._store);

  final LocalStore _store;
  final _dirty = <String>{};
  HistoryWriteLease? _mutation;

  bool get hasMutation => _mutation != null;
  Future<void>? get pendingMutation => _mutation?._finished.future;

  void markDirty(String id) => _dirty.add(id);
  void markAllDirty(Iterable<String> ids) => _dirty.addAll(ids);
  void forgetDirty(String id) => _dirty.remove(id);

  HistoryWriteLease beginMutation() {
    if (hasMutation) throw StateError('History mutation already active');
    return _mutation = HistoryWriteLease._();
  }

  void endMutation(HistoryWriteLease lease) {
    if (!identical(_mutation, lease)) {
      throw StateError('History mutation lease is not active');
    }
    _mutation = null;
    lease._finished.complete();
  }

  Future<void> save({
    bool historyTransaction = false,
    required bool Function() canWrite,
    required void Function(String id) checkpoint,
    required HistorySaveSnapshot Function() capture,
  }) async {
    while (!historyTransaction) {
      final mutation = pendingMutation;
      if (mutation == null) break;
      await mutation;
    }
    if (!canWrite()) throw StateError('本地会话不可写');

    final dirty = Set<String>.of(_dirty);
    for (final id in dirty) {
      checkpoint(id);
    }
    _dirty.clear();

    // Keep this section synchronous. LocalStore's view/dirty settings are
    // one-shot, and its synchronous serialization must see these exact
    // session contents before any unrelated callback gets to edit them.
    final snapshot = capture();
    _store
      ..draftSnapshots = snapshot.drafts
      ..readingOffsets = snapshot.readingOffsets
      ..dirtySessionIds = dirty
      ..keepFailedSave = !historyTransaction;
    try {
      await _store.saveSessions(snapshot.sessions, snapshot.activeId);
    } catch (_) {
      _dirty.addAll(dirty);
      rethrow;
    }
  }
}

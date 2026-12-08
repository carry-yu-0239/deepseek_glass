import 'dart:async';

import 'package:deepseek_glass/application/history_persistence.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final one = ChatSession(id: 'one');
  final two = ChatSession(id: 'two');

  HistorySaveSnapshot snapshot() => HistorySaveSnapshot(
    sessions: [one, two],
    activeId: two.id,
    drafts: {two.id: DraftSnapshot(text: 'draft')},
    readingOffsets: {two.id: 50},
  );

  test(
    'checkpoints and captures views before returning to the event loop',
    () async {
      final events = <String>[];
      final store = _ObservedStore(events);
      final history = HistoryPersistence(store)
        ..markAllDirty([one.id, two.id])
        ..forgetDirty(two.id);
      final saved = history.save(
        canWrite: () => true,
        checkpoint: (id) => events.add('checkpoint $id'),
        capture: () {
          events.add('capture');
          return snapshot();
        },
      );
      expect(events, ['checkpoint one', 'capture', 'store']);
      expect(store.requests.single.dirty, {'one'});
      expect(store.requests.single.active, 'two');
      expect(store.requests.single.retry, isTrue);
      expect(store.drafts![two.id]?.text, 'draft');
      expect(store.offsets, {'two': 50.0});
      await saved;
    },
  );

  test('ordinary save waits through a replacement mutation gate', () async {
    final store = _ObservedStore([]);
    final history = HistoryPersistence(store)..markDirty(one.id);
    final first = history.beginMutation();
    final waiting = history.save(
      canWrite: () => true,
      checkpoint: (_) {},
      capture: snapshot,
    );
    expect(history.hasMutation, isTrue);
    expect(store.requests, isEmpty);

    await history.save(
      historyTransaction: true,
      canWrite: () => true,
      checkpoint: (_) {},
      capture: snapshot,
    );
    expect(store.requests.single.retry, isFalse);
    history.endMutation(first);
    final second = history.beginMutation();
    history.markDirty(two.id);
    await Future<void>.delayed(Duration.zero);
    expect(store.requests, hasLength(1));
    history.endMutation(second);
    expect(history.hasMutation, isFalse);
    await waiting;
    expect(store.requests.last.dirty, {'two'});
    expect(store.requests.last.retry, isTrue);
  });

  test(
    'failed checkpoint merges dirty IDs without dropping newer work',
    () async {
      final store = _ObservedStore([]);
      final history = HistoryPersistence(store)..markDirty(one.id);
      final disk = Completer<void>();
      store.nextWrite = disk.future;
      final failed = expectLater(
        history.save(
          canWrite: () => true,
          checkpoint: (_) {},
          capture: snapshot,
        ),
        throwsStateError,
      );
      history.markDirty(two.id);
      disk.completeError(StateError('fixture disk error'));
      await failed;
      await history.save(
        canWrite: () => true,
        checkpoint: (_) {},
        capture: snapshot,
      );
      expect(store.requests.map((item) => item.dirty), [
        {'one'},
        {'two', 'one'},
      ]);
    },
  );

  test(
    'storage availability is rechecked before capture after gate release',
    () async {
      final store = _ObservedStore([]);
      final history = HistoryPersistence(store)..markDirty(one.id);
      final lease = history.beginMutation();
      var writable = true;
      final failed = expectLater(
        history.save(
          canWrite: () => writable,
          checkpoint: (_) => fail('must not checkpoint read-only history'),
          capture: () => fail('must not capture read-only history'),
        ),
        throwsStateError,
      );
      writable = false;
      history.endMutation(lease);
      await failed;
      expect(store.requests, isEmpty);
      writable = true;
      await history.save(
        canWrite: () => writable,
        checkpoint: (_) {},
        capture: snapshot,
      );
      expect(store.requests.single.dirty, {'one'});
    },
  );
}

class _ObservedStore extends LocalStore {
  _ObservedStore(this.events);

  final List<String> events;
  final requests = <({Set<String>? dirty, String active, bool retry})>[];
  Future<void>? nextWrite;
  Map<String, DraftSnapshot>? drafts;
  Map<String, double>? offsets;

  @override
  set draftSnapshots(Map<String, DraftSnapshot> value) => drafts = value;

  @override
  set readingOffsets(Map<String, double> value) => offsets = value;

  @override
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) {
    events.add('store');
    requests.add((
      dirty: dirtySessionIds,
      active: activeId,
      retry: keepFailedSave,
    ));
    final pending = nextWrite;
    nextWrite = null;
    return pending ?? Future<void>.value();
  }
}

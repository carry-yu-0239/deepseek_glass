import 'dart:async';

import 'package:deepseek_glass/application/classroom_recording.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/classroom.dart';
import 'package:deepseek_glass/models/classroom_audio_job.dart';
import 'package:deepseek_glass/services/classroom_audio.dart';
import 'package:deepseek_glass/storage/classroom_audio_job_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'background stops one delayed native start; late start is ignored',
    () async {
      final bridge = _Bridge()..startGate = Completer<void>();
      final fixture = _Fixture(bridge);
      final capture = fixture.recording;
      final pending = capture.start(fixture.owner, 'key');
      expect(capture.phase, ClassroomPhase.starting);
      expect(capture.owner, same(fixture.owner));
      expect(capture.captureToken, isNotEmpty);
      await capture.start(
        ChatSession(id: 'another', classroomMode: true),
        'key',
      );
      expect(bridge.events, ['start:room']);

      capture.background();
      expect(capture.phase, ClassroomPhase.stopping);
      await capture
          .pause(); // Shares the background stop, not another native call.
      bridge.startGate!.complete();
      await pending;
      expect(bridge.events, ['start:room', 'stop:room']);
      expect(capture.captureToken, isNull);
      expect(capture.owner, isNull);
      expect(capture.phase, ClassroomPhase.paused);
      expect(fixture.started, 0);
      expect(fixture.stopped, 1);
      capture.dispose();
    },
  );

  test(
    'pause commits and acknowledges a retained tail; dispose only stops native',
    () async {
      for (final disposing in [false, true]) {
        final bridge = _Bridge()..offers = [_gap()];
        final fixture = _Fixture(bridge);
        final capture = fixture.recording;
        await capture.start(fixture.owner, 'key');
        expect(capture.phase, ClassroomPhase.recording);
        if (disposing) {
          capture.dispose();
        } else {
          await capture.pause();
          capture.dispose();
        }
        // Idempotent coordinator disposal must not stop or dispose native twice.
        capture.dispose();
        expect(bridge.events, [
          'start:room',
          'stop:room',
          if (!disposing) ...[
            'list:room',
            'read:room',
            'commit:tail',
            'ack:tail',
          ],
          'dispose:false',
        ]);
        expect(fixture.stopped, disposing ? 0 : 1);
      }
    },
  );

  test(
    'background revokes a pending manual handoff before any ack or ASR',
    () async {
      final bridge = _Bridge()..takeGate = Completer<DurableClassroomBatch>();
      final fixture = _Fixture(bridge);
      final capture = fixture.recording;
      final pending = capture.resumePending(fixture.owner, 'key');
      await Future<void>.delayed(Duration.zero);
      expect(bridge.events, ['take:room']);
      capture.background();
      bridge.takeGate!.complete(
        DurableClassroomBatch([_gap()], ended: false, error: false),
      );
      await pending;
      expect(bridge.events, ['take:room']);
      expect(capture.pendingCount('room'), isNull);
      expect(capture.queuedJobs('room'), isEmpty);
      capture.dispose();
    },
  );
  test(
    'disposed late poll cannot stop native twice or acknowledge the tail',
    () async {
      final bridge = _Bridge()..takeGate = Completer<DurableClassroomBatch>();
      final fixture = _Fixture(bridge);
      final capture = fixture.recording;
      await capture.start(fixture.owner, 'key');
      final poll = capture.poll();
      await Future<void>.delayed(Duration.zero);
      expect(bridge.events, ['start:room', 'take:room']);
      capture.dispose();
      bridge.takeGate!.complete(
        DurableClassroomBatch([_gap()], ended: true, error: false),
      );
      await poll;
      expect(bridge.events, [
        'start:room',
        'take:room',
        'stop:room',
        'dispose:false',
      ]);
      expect(fixture.stopped, 0);
    },
  );
}

DurableClassroomOffer _gap() {
  final start = DateTime.utc(2026, 12, 7);
  return DurableClassroomOffer(
    AudioJob(
      classroomId: 'room',
      captureEpoch: 'epoch',
      captureSeq: 0,
      chunkId: 'tail',
      sampleStart: 0,
      sampleEnd: 16000,
      startedAt: start,
      endedAt: start.add(const Duration(seconds: 1)),
      byteLength: 32044,
      expiresAt: start.add(const Duration(minutes: 15)),
      gapReason: AudioGapReason.overflow,
    ),
    null,
  );
}

class _Fixture {
  _Fixture(this.bridge) {
    recording = ClassroomRecording(
      audio: bridge,
      jobs: _Jobs(bridge.events),
      readClassroom: (id) async {
        bridge.events.add('read:$id');
        return const ClassroomSnapshot();
      },
      commit: (job) async => bridge.events.add('commit:${job.chunkId}'),
      isMounted: () => true,
      isCurrent: (session) => session == owner,
      hasOwner: (id) => id == owner.id,
      deletionPending: (_) => false,
      credential: () => 'key',
      inForeground: () => true,
      isPaused: () => false,
      stopSpeech: () => null,
      didStart: (_) => started++,
      publish: (_) {},
      captureChanged: () {},
      didStop: () => stopped++,
      errorOf: (id) => errors[id],
      setError: (id, error) => errors[id] = error,
    );
  }

  final _Bridge bridge;
  final owner = ChatSession(id: 'room', classroomMode: true);
  final errors = <String, String?>{};
  late final ClassroomRecording recording;
  int started = 0, stopped = 0;
}

class _Jobs extends ClassroomAudioJobStore {
  _Jobs(this.events);

  final List<String> events;

  @override
  Future<List<AudioJob>> list(String classroomId) async {
    events.add('list:$classroomId');
    return [];
  }
}

class _Bridge extends ClassroomAudio {
  final events = <String>[];
  List<DurableClassroomOffer> offers = [];
  Completer<void>? startGate;
  Completer<DurableClassroomBatch>? takeGate;

  @override
  Future<void> start({String? classroomId, String? captureEpoch}) async {
    events.add('start:$classroomId');
    expect(captureEpoch, isNotEmpty);
    if (startGate case final pending?) await pending.future;
  }

  @override
  Future<DurableClassroomBatch> takeDurable(
    String classroomId, {
    bool stop = false,
    bool flush = false,
    int authRevision = 0,
  }) async {
    events.add('${stop ? 'stop' : 'take'}:$classroomId');
    if (takeGate case final pending?) return pending.future;
    return DurableClassroomBatch(offers, ended: stop, error: false);
  }

  @override
  Future<void> acknowledge(String classroomId, Iterable<String> chunks) async {
    events.add('ack:${chunks.join(',')}');
  }

  @override
  void dispose({bool stopNative = true}) => events.add('dispose:$stopNative');
}

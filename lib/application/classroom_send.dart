import '../models/chat_message.dart';
import '../models/classroom.dart';
import '../models/context_selection.dart';
import '../models/draft_snapshot.dart';
import '../services/classroom_audio.dart';
import '../services/classroom_capture_handoff.dart';
import '../services/classroom_freshness.dart';
import 'classroom_recording.dart';
import 'classroom_turn_preparation.dart';

/// Freeze the recording boundary before the undo window. Later audio may
/// finish processing but must never extend this question's time range.
final class ClassroomSend {
  ClassroomSend(this.id, this.owner, this.recording, this.text, this.excluded)
    : askedAt = DateTime.now(),
      epoch = recording.owner == owner ? recording.captureToken : null,
      fence = recording.fence(owner.id),
      needsLive = ClassroomTurnPreparation.needsLive(text, excluded);

  final String id, text;
  final ChatSession owner;
  final ClassroomRecording recording;
  final Set<ContextSource> excluded;
  final DateTime askedAt;
  final String? epoch;
  final ClassroomCaptureFence? fence;
  final bool needsLive;
  late final ClassroomFreshnessWait? wait = needsLive && epoch != null
      ? ClassroomFreshnessWait()
      : null;
  bool _cancelled = false;
  bool get cancelled => _cancelled;

  void cancel() {
    _cancelled = true;
    wait?.useExisting();
  }

  Future<void> refresh(
    Future<void> Function(String) read,
    ClassroomSnapshot Function(ChatSession) visible,
    bool Function() alive,
  ) async {
    final pending = wait;
    await read(owner.id);
    if (_cancelled ||
        pending == null ||
        recording.owner != owner ||
        recording.phase != ClassroomPhase.recording)
      return;
    Future<void> ready() async {
      await recording.poll(flush: true);
      while (!pending.done && alive() && identical(recording.owner, owner)) {
        await recording.refreshPending(owner.id);
        final frozen = classroomSnapshotAt(
          visible(owner),
          askedAt,
          captureToken: epoch,
          fence: fence,
        );
        final coverage = classroomCoverageAt(
          frozen: frozen,
          askedAt: askedAt,
          epoch: epoch,
          fence: fence,
          queue: recording.queuedJobs(owner.id),
          queuePending: recording.pendingCount(owner.id),
        );
        if (pending.done || coverage.pendingBeforeCutoff == 0) return;
        await Future<void>.delayed(const Duration(milliseconds: 130));
      }
    }

    await pending.run(ready());
  }

  ({bool invalidSelection, ClassroomPreparedEvidence? evidence}) prepare(
    ClassroomSnapshot snapshot,
    List<DraftClassroomQuote> quotes,
    Set<String> allowedWorkspaceIds,
  ) => ClassroomTurnPreparation.prepare(
    snapshot: snapshot,
    question: text,
    askedAt: askedAt,
    roomId: owner.classroomResourceId,
    excluded: excluded,
    quotes: quotes,
    history: owner.messages,
    allowedWorkspaceIds: allowedWorkspaceIds,
    needsLive: needsLive,
    captureToken: epoch,
    fence: fence,
    queue: recording.queuedJobs(owner.id),
    queuePending: recording.pendingCount(owner.id),
  );
}

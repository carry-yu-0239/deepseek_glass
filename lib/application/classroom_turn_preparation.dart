import '../models/chat_message.dart';
import '../models/classroom.dart';
import '../models/classroom_audio_job.dart';
import '../models/classroom_coverage.dart';
import '../models/classroom_turn_manifest.dart';
import '../models/context_selection.dart';
import '../models/draft_snapshot.dart';
import '../models/request_evidence.dart';
import '../services/classroom_audio.dart';
import '../services/classroom_capture_handoff.dart';
import '../services/classroom_context.dart';
import '../services/classroom_freshness.dart';
import '../services/classroom_query_plan.dart';
import '../services/classroom_review.dart';
import '../services/classroom_tutor_prompt.dart';

/// Typed evidence sent with one question. Ordinary questions have no evidence
/// even if classroom mode is enabled.
class ClassroomPreparedEvidence {
  const ClassroomPreparedEvidence._({
    required this.wire,
    required this.binding,
    required this.coverage,
    required this.manifest,
  });

  final String wire;
  final ClassroomEvidenceBinding binding;
  final ClassroomCoverage? coverage;
  final ClassroomTurnManifest manifest;
}

/// Combines already authorized, locally visible evidence into one turn.
/// The caller owns the async wait and supplies the cutoff sampled at submit
/// time, even if a flush populated the snapshot after submit.
abstract final class ClassroomTurnPreparation {
  static final _liveCue = RegExp(
    r'刚才|刚刚|现在(?:讲|老师|说到)|老师在|课上|'
    r'(?:他|她)刚说|this moment|just said',
    caseSensitive: false,
  );

  static bool needsLive(String question, Set<ContextSource> excluded) =>
      !excluded.contains(ContextSource.transcript) &&
      (ClassroomReviewPlan.parse(question)?.scope == 'recent' ||
          _liveCue.hasMatch(question));

  static ({bool invalidSelection, ClassroomPreparedEvidence? evidence})
  prepare({
    required ClassroomSnapshot snapshot,
    required String question,
    required DateTime askedAt,
    required String roomId,
    required Set<ContextSource> excluded,
    required List<DraftClassroomQuote> quotes,
    required Iterable<ChatMessage> history,
    required Set<String> allowedWorkspaceIds,
    required bool needsLive,
    String? captureToken,
    ClassroomCaptureFence? fence,
    Iterable<AudioJob> queue = const [],
    int? queuePending,
  }) {
    final frozen = classroomSnapshotAt(
      _selectedSnapshot(snapshot, excluded, quotes),
      askedAt,
      captureToken: captureToken,
      fence: fence,
    );
    final context = ClassroomContext.build(
      frozen,
      question,
      askedAt: askedAt,
      plan: ClassroomQueryPlan.build(
        question,
        snapshot: frozen,
        classroomId: roomId,
        history: excluded.contains(ContextSource.history) ? const [] : history,
        allowedWorkspaceIds: allowedWorkspaceIds,
        hasExplicitQuote: quotes.isNotEmpty,
      ),
      quotes: quotes,
    );
    if (context.invalidSelection) {
      return (invalidSelection: true, evidence: null);
    }
    if (!context.requiresClassroom && !needsLive && quotes.isEmpty) {
      return (invalidSelection: false, evidence: null);
    }
    final manifest = context.manifest(roomId);
    final coverage = excluded.contains(ContextSource.transcript)
        ? null
        : classroomCoverageAt(
            frozen: frozen,
            askedAt: askedAt,
            epoch: captureToken,
            fence: fence,
            queue: queue,
            queuePending: queuePending,
          );
    final block = manifest.contextBlock();
    return (
      invalidSelection: false,
      evidence: ClassroomPreparedEvidence._(
        wire: coverage != null && (needsLive || coverage.latestMayBeIncomplete)
            ? '$block\n${coverage.evidenceNote}'
            : block,
        binding: ClassroomEvidenceBinding(
          classroomId: roomId,
          citations: manifest.citations,
        ),
        coverage: coverage,
        manifest: manifest,
      ),
    );
  }

  static ClassroomSnapshot _selectedSnapshot(
    ClassroomSnapshot raw,
    Set<ContextSource> excluded,
    List<DraftClassroomQuote> quotes,
  ) {
    final transcript = excluded.contains(ContextSource.transcript);
    final documents = excluded.contains(ContextSource.classroomFiles);
    if (!transcript && !documents) return raw;
    final explicitIds = quotes.map((quote) => quote.snippetId).toSet();
    return ClassroomSnapshot(
      segments: transcript
          ? raw.segments
                .where((segment) => explicitIds.contains(segment.id))
                .toList()
          : raw.segments,
      documents: documents
          ? [
              for (final document in raw.documents)
                if (explicitIds.any((id) => id.startsWith('${document.id}.')))
                  ClassroomDocument(
                    id: document.id,
                    name: document.name,
                    addedAt: document.addedAt,
                    // Keep chunk positions so an explicit D1.2 stays D1.2.
                    chunks: [
                      for (final (index, text) in document.chunks.indexed)
                        explicitIds.contains(document.citation(index))
                            ? text
                            : '',
                    ],
                    locations: document.locations,
                    unavailablePages: document.unavailablePages,
                    paginationPartial: document.paginationPartial,
                  ),
            ]
          : raw.documents,
      audioReceipts: transcript ? const [] : raw.audioReceipts,
      nextSegment: raw.nextSegment,
      nextDocument: raw.nextDocument,
    );
  }
}

/// A point-in-time classroom scope. Create this policy anew at each
/// authorization boundary; it must not outlive a source refresh or revocation.
class ClassroomReplayPolicy {
  const ClassroomReplayPolicy({
    required this.roomId,
    required this.classroomMode,
    required this.binding,
    required this.cachedSnapshot,
    required this.readFailed,
  });

  final String roomId;
  final bool classroomMode, readFailed;
  final ClassroomBinding? binding;
  final ClassroomSnapshot? cachedSnapshot;

  ClassroomSnapshot? _visibleCached() {
    final snapshot = cachedSnapshot;
    if (snapshot == null) return null;
    return binding?.viewOf(snapshot) ?? snapshot;
  }

  bool hasEvidence(ClassroomEvidenceBinding? proof) {
    if (proof == null) return true;
    if (roomId != proof.classroomId) return false;
    if (proof.citations.isEmpty) return true;
    final visible = _visibleCached();
    if (visible == null) return false;
    return _hasCitations(visible, proof.citations);
  }

  static bool _hasCitations(ClassroomSnapshot visible, Set<String> citations) {
    final segments = visible.segments.map((segment) => segment.id).toSet();
    final documents = {
      for (final file in visible.documents) file.id: file.chunks.length,
    };
    return citations.every((citation) {
      if (citation.startsWith('C')) return segments.contains(citation);
      final split = citation.indexOf('.');
      final index = int.parse(citation.substring(split + 1));
      return index <= (documents[citation.substring(0, split)] ?? 0);
    });
  }

  static bool _sameCitations(Set<String> left, Set<String> right) =>
      left.length == right.length && left.containsAll(right);

  bool allowsQuestion(ChatMessage question) {
    final proof = question.classroomInput;
    final manifest = question.classroomManifest;
    final wire = question.classroomEvidence;
    if (!classroomMode ||
        proof == null ||
        manifest == null ||
        wire == null ||
        proof.classroomId != roomId ||
        manifest.roomId != proof.classroomId ||
        manifest.promptVersion != ClassroomTutorPrompt.version ||
        !_sameCitations(proof.citations, manifest.citations) ||
        readFailed) {
      return false;
    }
    final visible = _visibleCached();
    if (proof.citations.isNotEmpty &&
        (visible == null || !_hasCitations(visible, proof.citations))) {
      return false;
    }
    if (!manifest.matchesSnapshot(visible ?? const ClassroomSnapshot())) {
      return false;
    }
    final block = manifest.contextBlock();
    final coverage = question.classroomCoverage;
    return wire == block ||
        (coverage != null && wire == '$block\n${coverage.evidenceNote}');
  }

  bool allowsReply(
    ChatMessage question,
    ChatMessage reply, {
    required String? projectId,
    required bool Function(Set<String>) workspaceAllows,
  }) {
    final proof = reply.requestEvidence;
    final original = question.classroomManifest;
    final resumed = reply.classroomManifest;
    final replyBinding = proof?.classroom;
    return allowsQuestion(question) &&
        proof != null &&
        original != null &&
        resumed != null &&
        replyBinding != null &&
        replyBinding.classroomId == original.roomId &&
        resumed.roomId == original.roomId &&
        _sameCitations(replyBinding.citations, original.citations) &&
        resumed.contextBlock() == original.contextBlock() &&
        reply.generationScopeRecorded &&
        reply.generationProjectId == projectId &&
        workspaceAllows(proof.workspaceIds);
  }
}

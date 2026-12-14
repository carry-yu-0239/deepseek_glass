import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

import '../api/deepseek_client.dart';
import '../models/chat_message.dart';
import '../models/context_selection.dart';
import '../models/draft_snapshot.dart';
import '../models/message_quote.dart';
import '../models/request_evidence.dart';
import '../models/workspace.dart';
import '../storage/draft_asset_store.dart';
import 'attachment_transfer.dart';
import 'classroom_turn_preparation.dart';
import 'conversation_sources.dart';

/// A submission keeps its owner even when the editor switches sessions.
/// Live permission checks are intentionally separate from this snapshot.
final class SendSubmission {
  SendSubmission({
    required this.id,
    required this.owner,
    required this.submittedText,
    required List<PlatformFile> files,
    required Iterable<WorkspaceFile> references,
    required List<DraftClassroomQuote> quotes,
    required List<MessageQuote> messageQuotes,
    required this.quoteEvidence,
    required this.excluded,
  }) : files = List.unmodifiable(files),
       references = List.unmodifiable(references),
       quotes = List.unmodifiable(quotes),
       messageQuotes = List.unmodifiable(messageQuotes);

  final String id, submittedText;
  final ChatSession owner;
  final List<PlatformFile> files;
  final List<WorkspaceFile> references;
  final List<DraftClassroomQuote> quotes;
  final List<MessageQuote> messageQuotes;
  final RequestEvidence quoteEvidence;
  final Set<ContextSource> excluded;
  ClassroomPreparedEvidence? evidence;

  String get text =>
      question(submittedText, quotes.isNotEmpty || messageQuotes.isNotEmpty);
  static String question(String input, bool quoted) =>
      input.trim().isEmpty && quoted ? '请解释我选中的内容' : input.trim();

  bool permittedBy(ConversationSources sources) {
    if (!sources.classroomEvidenceAvailable(owner, evidence?.binding) ||
        (messageQuotes.isNotEmpty &&
            sources.messageQuoteEvidence(owner, messageQuotes) == null))
      return false;
    if (references.isEmpty) return true;
    final allowed = sources.policyFor(owner).allowedWorkspaceIds;
    return references.every((file) => allowed.contains(file.id));
  }

  bool ownsDraft(
    String text,
    List<PlatformFile> currentFiles,
    List<WorkspaceFile> currentReferences,
    List<DraftClassroomQuote> currentQuotes,
    List<MessageQuote> currentMessages, {
    bool trimText = false,
  }) =>
      (trimText
          ? submittedText.trim() == text.trim()
          : submittedText == text) &&
      listEquals(files, currentFiles) &&
      listEquals(references, currentReferences) &&
      listEquals(quotes, currentQuotes) &&
      listEquals(messageQuotes, currentMessages);

  /// No await may separate this final check from the owner-specific append.
  /// A changed draft prevents consumption but does not retarget the message.
  ChatMessage? commit(
    AttachmentTransfer? transfer, {
    required bool Function() authorized,
    required void Function() consume,
  }) {
    if (!authorized()) {
      transfer?.discardFallbackPreviews();
      return null;
    }
    consume();
    final message = _message(transfer);
    owner.messages.add(message);
    return message;
  }

  ChatMessage _message(AttachmentTransfer? transfer) => ChatMessage(
    id: id,
    excludedContext: excluded,
    messageQuotes: messageQuotes,
    requestEvidence: messageQuotes.isEmpty ? null : quoteEvidence,
    classroomEvidence: evidence?.wire,
    classroomInput: evidence?.binding,
    classroomCoverage: evidence?.coverage,
    classroomManifest: evidence?.manifest,
    classroomQuotes: quotes,
    isolatedFromClassroom: evidence == null,
    role: 'user',
    content: text,
    blocks: [
      ...?transfer?.blocks,
      if (transfer != null && text.isNotEmpty) {'type': 'text', 'text': text},
    ],
    attachments: transfer?.names,
    attachmentImages: transfer?.pictures,
    sentAttachments: transfer?.sentAttachments,
  );
}

/// Owns the undo window and authenticated transfers until staging is released.
/// Finishing in the release callback keeps commit ahead of queued navigation.
final class SendQueue {
  final _uploads = <String, UploadRun>{};
  final _deferred = <String, DeferredSend>{};
  UploadRun? uploadFor(String id) => _uploads[id];
  DeferredSend? deferredFor(String id) => _deferred[id];
  int get count => _uploads.length + _deferred.length;
  bool get holdsClassroom =>
      _deferred.values.any((task) => task.owner.classroomMode);

  bool revokeIfUnauthorized(
    ChatSession owner,
    String? key,
    Set<String> allowed,
  ) {
    final upload = _uploads[owner.id];
    if (upload == null || upload.abort.isCompleted) return false;
    if (upload.scope.matches(key) &&
        allowed.containsAll(upload.workspaceIds) &&
        upload.scope.sources.classroomEvidenceAvailable(
          owner,
          upload.classroom,
        ))
      return false;
    upload.abort.complete();
    return true;
  }

  void revokeDeferred() {
    for (final task in _deferred.values) {
      task.revoke();
    }
  }

  void dispose() {
    revokeDeferred();
    for (final upload in _uploads.values) {
      if (!upload.abort.isCompleted) upload.abort.complete();
      upload.client.close();
    }
  }

  Future<bool> defer(SendSubmission submission, void Function() started) async {
    final id = submission.owner.id;
    final wait = DeferredSend(submission.id, submission.owner);
    _deferred[id] = wait;
    try {
      started();
      return await wait.completion.future;
    } finally {
      if (identical(_deferred[id], wait)) _deferred.remove(id);
      wait.dispose();
    }
  }

  Future<void> upload(
    SendSubmission submission,
    AttachmentTransfer work, {
    required DeepSeekClient client,
    required RequestScope scope,
    required Future<void> Function() save,
    required bool Function() authorized,
    required bool Function() alive,
    required Future<void>? Function() pendingMutation,
    required void Function(ChatSession) changed,
    required void Function(ChatSession, String) report,
    required void Function() drainNavigation,
    required Future<void> Function(AttachmentTransfer) finishSend,
  }) async {
    final sendingSession = submission.owner;
    final upload = UploadRun(
      submission.id,
      client,
      scope: scope,
      workspaceIds: submission.references.map((file) => file.id).toSet(),
      classroom: submission.evidence?.binding,
    );

    final abort = upload.abort;

    _uploads[sendingSession.id] = upload;
    changed(sendingSession);
    bool keepUploading() =>
        authorized() &&
        _uploads[sendingSession.id]?.id == submission.id &&
        !abort.isCompleted;
    await work.run(
      client: client,
      credential: scope.key,
      abort: abort.future,
      persistDraft: save,
      canContinue: keepUploading,
      onProgress: (progress) {
        upload.progress = progress;
        changed(sendingSession);
      },
      onProcessing: () {
        upload.processing = true;
        changed(sendingSession);
      },
      onFailure: (error, persistedDraft) {
        if (!abort.isCompleted) {
          final denied = !authorized();
          report(
            sendingSession,
            denied
                ? '设置或资料权限已变化，请重新发送'
                : !persistedDraft
                ? '无法保存草稿，未开始上传'
                : error is DraftAssetException
                ? error.message
                : '附件上传失败，请重试',
          );
        }
      },
      onStagingReleased: (canFinishNormally) async {
        client.close();
        while (true) {
          final pending = pendingMutation();
          if (!alive() || pending == null) break;
          await pending;
        }
        if (identical(_uploads[sendingSession.id], upload)) {
          _uploads.remove(sendingSession.id);
          if (alive()) changed(sendingSession);
        }
        if (alive()) scheduleMicrotask(drainNavigation);
        if (!canFinishNormally) return;
        if (!work.uploaded || !alive() || abort.isCompleted) {
          work.discardFallbackPreviews();
          return;
        }
        // Keep the final permission check and draft commit before queued
        // navigation gets its microtask, as in a send without staging.
        await finishSend(work);
      },
    );
  }
}

class DeferredSend {
  DeferredSend(this.id, this.owner) {
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (seconds.value <= 1) {
        _timer.cancel();
        if (!completion.isCompleted) completion.complete(true);
      } else {
        seconds.value--;
      }
    });
  }

  final String id;
  final ChatSession owner;
  final seconds = ValueNotifier<int>(3);
  final completion = Completer<bool>();
  late final Timer _timer;

  void revoke() {
    _timer.cancel();
    if (!completion.isCompleted) completion.complete(false);
  }

  void dispose() {
    _timer.cancel();
    seconds.dispose();
  }
}

class UploadRun {
  UploadRun(
    this.id,
    this.client, {
    required this.scope,
    required this.workspaceIds,
    required this.classroom,
  });
  final String id;
  final RequestScope scope;
  final Set<String> workspaceIds;
  final ClassroomEvidenceBinding? classroom;
  final DeepSeekClient client;
  final abort = Completer<void>();
  double progress = 0;
  bool processing = false;
}

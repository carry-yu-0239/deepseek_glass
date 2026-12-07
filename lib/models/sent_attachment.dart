import 'draft_snapshot.dart';

/// A stable local attachment reference. The visible label is kept outside this
/// record because two inputs may have the same original filename.
class SentAttachmentReference {
  const SentAttachmentReference.local({
    required String ownerId,
    required DraftAttachment attachment,
  }) : ownerId = ownerId,
       local = attachment,
       workspaceFileId = null;

  const SentAttachmentReference.workspace(String fileId)
    : workspaceFileId = fileId,
      ownerId = null,
      local = null;

  final String? ownerId;
  final DraftAttachment? local;
  final String? workspaceFileId;

  /// Ownership identity, not display name or filename.
  (String, String)? get localKey =>
      ownerId == null || local == null ? null : (ownerId!, local!.assetId);

  factory SentAttachmentReference.fromJson(Map value) {
    if (value['local'] case final Map metadata) {
      final owner = value['owner'] as String;
      if (owner.isEmpty)
        throw const FormatException('Missing attachment owner');
      return SentAttachmentReference.local(
        ownerId: owner,
        attachment: DraftAttachment.fromJson(metadata),
      );
    }
    final id = value['workspace'] as String;
    if (id.isEmpty) throw const FormatException('Missing workspace attachment');
    return SentAttachmentReference.workspace(id);
  }

  Map<String, Object?> toJson() => {
    if (local case final attachment?) ...{
      'owner': ownerId,
      'local': attachment.toJson(),
    },
    if (workspaceFileId case final id?) 'workspace': id,
  };
}

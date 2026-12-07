import 'chat_message.dart';

/// A journal receipt removes project-scoped replay handles without changing
/// the visible text, filenames, attachments belonging to another scope, or
/// assistant output. Old records with no source mapping are handled locally.
ChatMessage revokeProjectAttachments(
  ChatMessage question, {
  required Set<String> deletedFiles,
  required bool migratingProject,
}) {
  if (!question.isUser || question.blocks.isEmpty) return question;
  final assetIndices = [
    for (final (index, block) in question.blocks.indexed)
      if (const {'document', 'image'}.contains(block['type'])) index,
  ];
  if (assetIndices.isEmpty) return question;
  final labels = question.attachmentBlockLabels ?? question.attachments;
  final mapped = assetIndices.length == labels.length;
  final hasRevokedSource = question.sentAttachments.values.any(
    (reference) => deletedFiles.contains(reference.workspaceFileId),
  );
  final revoke = <int>{};
  for (final (position, index) in assetIndices.indexed) {
    final reference = mapped
        ? question.sentAttachments[labels[position]]
        : null;
    if (reference == null
        ? migratingProject || !mapped && hasRevokedSource
        : deletedFiles.contains(reference.workspaceFileId)) {
      revoke.add(index);
    }
  }
  if (revoke.isEmpty) return question;
  return ChatMessage(
    id: question.id,
    versionId: question.versionId,
    role: question.role,
    content: question.content,
    createdAt: question.createdAt,
    status: question.status,
    stopReason: question.stopReason,
    generation: question.generation,
    usage: question.usage,
    classroomEvidence: question.classroomEvidence,
    classroomInput: question.classroomInput,
    classroomCoverage: question.classroomCoverage,
    classroomManifest: question.classroomManifest,
    classroomQuotes: question.classroomQuotes,
    workspaceSourceRevoked: true,
    isolatedFromClassroom: question.isolatedFromClassroom,
    attachments: question.attachments,
    attachmentImages: question.attachmentImages,
    sentAttachments: {
      for (final entry in question.sentAttachments.entries)
        if (!deletedFiles.contains(entry.value.workspaceFileId))
          entry.key: entry.value,
    },
    attachmentBlockLabels: mapped
        ? [
            for (final (position, index) in assetIndices.indexed)
              if (!revoke.contains(index)) labels[position],
          ]
        : null,
    blocks: [
      for (final (index, block) in question.blocks.indexed)
        if (!revoke.contains(index)) block,
    ],
  );
}

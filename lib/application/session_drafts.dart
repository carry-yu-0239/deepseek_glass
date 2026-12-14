import 'package:file_picker/file_picker.dart';

import '../models/draft_snapshot.dart';
import '../models/message_quote.dart';
import '../models/reading_anchor.dart';
import '../models/workspace.dart';
import '../storage/draft_asset_store.dart';
import 'send_queue.dart';

/// Editor controllers belong to the view. These values survive switching
/// editors and are the single source for persistence and send completion.
final class SessionDrafts {
  final _byId = <String, SessionDraft>{};

  SessionDraft operator [](String id) =>
      _byId.putIfAbsent(id, SessionDraft.new);
  void remove(String id) => _byId.remove(id);
  void clear() => _byId.clear();

  bool consume(SendSubmission submission) {
    final id = submission.owner.id;
    final draft = this[id];
    if (!submission.ownsDraft(
      draft.text,
      draft.files,
      draft.references.values.toList(),
      draft.quotes,
      draft.messageQuotes,
    ))
      return false;
    remove(id);
    return true;
  }

  bool referencesAny(Set<String> ids) => _byId.values.any(
    (draft) =>
        draft.missing.any(ids.contains) ||
        draft.references.keys.any(ids.contains),
  );

  void prune(bool Function(String) unavailable, {bool includeMissing = false}) {
    for (final draft in _byId.values) {
      draft._references.removeWhere((id, _) => unavailable(id));
      if (includeMissing) {
        draft.missing = draft.missing.where((id) => !unavailable(id)).toList();
      }
    }
  }
}

final class SessionDraft {
  String _text = '';
  List<PlatformFile> _files = const [];
  final _references = <String, WorkspaceFile>{};
  String get text => _text;
  List<PlatformFile> get files => _files;
  Map<String, WorkspaceFile> get references => _references;
  List<String> missing = const [];
  List<MessageQuote> messageQuotes = const [];
  List<DraftClassroomQuote> quotes = const [];
  DateTime? updatedAt;

  bool get isEmpty =>
      text.isEmpty &&
      files.isEmpty &&
      references.isEmpty &&
      missing.isEmpty &&
      quotes.isEmpty &&
      messageQuotes.isEmpty;

  void remember(
    String text,
    List<PlatformFile> files,
    Map<String, WorkspaceFile> references,
  ) {
    _text = text;
    _files = List.unmodifiable(files);
    _references
      ..clear()
      ..addAll(references);
  }

  void appendDictation(String value) {
    _text = _text.isEmpty ? value : '$_text $value';
  }

  void restore(DraftSnapshot snapshot, Iterable<PlatformFile> files) {
    _text = snapshot.text;
    _files = List.unmodifiable(files);
    _references.clear();
    missing = snapshot.references;
    updatedAt = snapshot.updatedAt;
    quotes = snapshot.quotes;
    messageQuotes = snapshot.messageQuotes;
  }

  Map<String, WorkspaceFile> resolve(Iterable<WorkspaceFile> allowed) {
    if (missing.isEmpty) return const {};
    final lookup = {for (final file in allowed) file.id: file};
    final resolved = {
      for (final id in missing)
        if (lookup[id] case final file?) id: file,
    };
    _references.addAll(resolved);
    missing = missing.where((id) => !resolved.containsKey(id)).toList();
    return resolved;
  }

  DraftSnapshot snapshot({
    ReadingAnchor? readingAnchor,
    Set<String> omitReferences = const {},
  }) => DraftSnapshot(
    text: text,
    attachments: [
      for (final file in files)
        if (DraftAssetStore.metadata(file) case final asset?) asset,
    ],
    references: {
      ...references.keys,
      ...missing,
    }.where((id) => !omitReferences.contains(id)),
    quotes: quotes,
    updatedAt: updatedAt,
    readingAnchor: readingAnchor,
    messageQuotes: messageQuotes,
  );
}

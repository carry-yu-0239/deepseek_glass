part of 'classroom_store.dart';

class _RecordRef {
  const _RecordRef(this.id, this.bytes);
  final String id;
  final int bytes;

  static final idPattern = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );

  factory _RecordRef.fromJson(Map source) {
    final id = source['id'] as String, bytes = source['bytes'] as int;
    if (!idPattern.hasMatch(id) ||
        bytes < 28 ||
        bytes > ClassroomStore._maxRecordBytes) {
      throw const FormatException('Classroom record reference');
    }
    return _RecordRef(id, bytes);
  }

  Map<String, Object> toJson() => {'id': id, 'bytes': bytes};
}

class _ClassroomRead {
  const _ClassroomRead(
    this.snapshot, {
    this.revision,
    this.raw = const [],
    this.documents = const {},
  });
  final ClassroomSnapshot snapshot;
  final String? revision;
  final List<_RecordRef> raw;
  final Map<String, _RecordRef> documents;
}

extension _ClassroomRecordIo on ClassroomStore {
  static const maxIndexBytes = 1024 * 1024;
  static const maxRoomBytes = 7 * 1024 * 1024;
  static const maxCachedRooms = 3;

  Directory _recordsFor(File target) => Directory('${target.path}.data');

  File _recordFor(File target, String id) =>
      File('${_recordsFor(target).path}${Platform.pathSeparator}$id.record');

  List<int> _objectAad(String room, String kind, String id) =>
      utf8.encode('classroom-record-v2:${jsonEncode([room, kind, id, 1])}');

  Future<Map<String, dynamic>> _openRecord(
    File file,
    SecretKey key,
    List<int> aad, {
    int cap = ClassroomStore._maxRecordBytes,
    int? expectedSize,
  }) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file)
      throw const FormatException();
    final size = await file.length();
    if (size < 28 ||
        size > cap ||
        (expectedSize != null && size != expectedSize)) {
      throw const FormatException();
    }
    final bytes = await file.readAsBytes();
    if (bytes.length != size) throw const FormatException();
    final raw = await _cipher.decrypt(
      SecretBox.fromConcatenation(bytes, nonceLength: 12, macLength: 16),
      secretKey: key,
      aad: aad,
    );
    return jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
  }

  Future<void> _publishSealed(File target, List<int> sealed) async {
    await target.parent.create(recursive: true);
    final staged = File('${target.path}.${ClassroomStore._uuid.v4()}.part');
    try {
      await staged.writeAsBytes(sealed, flush: true);
      await staged.rename(target.path);
    } finally {
      await _cleanOwnedFile(staged);
    }
  }

  Future<void> _cleanOwnedFile(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      // Only unreachable ciphertext (never clear text) may need another pass.
    }
  }

  void _remember(String path, _ClassroomRead current) {
    _readCache.remove(path);
    _readCache[path] = current;
    if (_readCache.length > maxCachedRooms)
      _readCache.remove(_readCache.keys.first);
  }

  Future<_ClassroomRead> _openIndex(
    File target,
    String room,
    SecretKey key,
    Map<String, dynamic> index,
  ) async {
    final revision = index['revision'] as String;
    if (!_RecordRef.idPattern.hasMatch(revision)) throw const FormatException();
    final cached = _readCache[target.path];
    if (cached?.revision == revision) {
      _remember(target.path, cached!);
      return cached;
    }
    final raw = (index['audio'] as List)
        .cast<Map>()
        .map(_RecordRef.fromJson)
        .toList();
    final docs = (index['docs'] as Map).map(
      (id, value) => MapEntry(id as String, _RecordRef.fromJson(value as Map)),
    );
    final order = (index['cueOrder'] as List).cast<String>();
    if (raw.length >
            ClassroomStore.maxSegments + ClassroomStore._maxAudioReceipts ||
        docs.length > ClassroomStore.maxDocuments ||
        order.length > ClassroomStore.maxSegments ||
        !docs.keys.every(ClassroomStore._safeDocument.hasMatch))
      throw const FormatException();
    final refs = [...raw, ...docs.values];
    final storedBytes =
        await target.length() +
        refs.fold<int>(0, (sum, ref) => sum + ref.bytes);
    if (refs.map((ref) => ref.id).toSet().length != refs.length ||
        storedBytes > maxRoomBytes) {
      throw const FormatException();
    }
    final blocks = <String, dynamic>{};
    final receipts = <Object?>[];
    Future<Map<String, dynamic>> open(_RecordRef ref, String kind) async {
      final value = await _openRecord(
        _recordFor(target, ref.id),
        key,
        _objectAad(room, kind, ref.id),
        expectedSize: ref.bytes,
      );
      if (value['version'] != 1) throw const FormatException();
      return value;
    }

    // Bounded parallel I/O during cold recovery. Preserve commit order when
    // collecting receipts, independently of completion order.
    for (var i = 0; i < raw.length; i += 8) {
      final batch = await Future.wait(
        raw.skip(i).take(8).map((ref) => open(ref, 'raw')),
      );
      for (final value in batch) {
        for (final item in (value['segments'] as List).cast<Map>()) {
          final id = item['id'] as String;
          if (blocks.containsKey(id)) throw const FormatException();
          blocks[id] = item;
        }
        receipts.addAll(value['audioReceipts'] as List);
        if (blocks.length > ClassroomStore.maxSegments ||
            receipts.length > ClassroomStore._maxAudioReceipts)
          throw const FormatException();
      }
    }
    if (order.length != blocks.length ||
        order.toSet().length != order.length ||
        !order.every(blocks.containsKey))
      throw const FormatException();
    final documents = <Object?>[];
    for (final (id: id, ref: ref) in docs.entries.map(
      (entry) => (id: entry.key, ref: entry.value),
    )) {
      final row = await open(ref, 'document');
      final value = row['document'] as Map;
      if (value['id'] != id) throw const FormatException();
      documents.add(value);
    }
    final snapshot = _decodeSnapshot({
      'nextSegment': index['nextSegment'],
      'nextDocument': index['nextDocument'],
      'segments': [for (final id in order) blocks[id]],
      'documents': documents,
      'audioReceipts': receipts,
    }).withStorage(storedBytes, maxRoomBytes);
    final current = _ClassroomRead(
      snapshot,
      revision: revision,
      raw: raw,
      documents: docs,
    );
    await _discardOrphans(target, refs.map((ref) => ref.id).toSet());
    _remember(target.path, current);
    return current;
  }

  Future<void> _discardOrphans(File target, Set<String> keep) async {
    final dir = _recordsFor(target);
    try {
      if (!await dir.exists()) return;
      await for (final entry in dir.list(followLinks: false)) {
        if (entry is! File) continue;
        final name = entry.uri.pathSegments.last;
        final marker = name.indexOf('.record');
        if (marker < 0) continue;
        final id = name.substring(0, marker);
        if (!_RecordRef.idPattern.hasMatch(id)) continue;
        if (name.endsWith('.part') || !keep.contains(id))
          await _cleanOwnedFile(entry);
      }
    } on FileSystemException {
      // A valid committed index remains readable if cleanup is not possible.
    }
  }

  Future<ClassroomSnapshot> _commitIndex(
    File? target,
    String room,
    _ClassroomRead previous,
    ClassroomSnapshot state,
  ) async {
    // Web has no dart:io support directory. Store the same scoped model
    // in the app's encrypted browser store, including monotonic IDs.
    if (target == null) {
      final data = jsonEncode({
        'documents': [for (final doc in state.documents) doc.toJson()],
        'segments': [for (final cue in state.segments) cue.toJson()],
        'audioReceipts': [
          for (final receipt in state.audioReceipts) receipt.toJson(),
        ],
        'nextSegment': state.nextSegment,
        'nextDocument': state.nextDocument,
      });
      if (utf8.encode(data).length > ClassroomStore._maxRecordBytes)
        throw const ClassroomException('浏览器课堂记录过大');
      await _secure.write(key: _browserKey(room), value: data);
      return state;
    }
    final key = await _key(
      create: !await target.exists(),
      parent: target.parent,
    );
    final prior = previous.snapshot;
    final migrated = previous.revision != null;
    final existingCues = migrated
        ? {for (final cue in prior.segments) cue.id: cue}
        : const <String, ClassroomSegment>{};
    final existingAudio = migrated
        ? {for (final receipt in prior.audioReceipts) receipt.chunkId: receipt}
        : const <String, ClassroomAudioReceipt>{};
    // Raw events are append-only. No operation can replace a committed ID
    // with another value or shrink the counters after deleting a document.
    final currentCueIds = state.segments.map((entry) => entry.id).toSet();
    final currentAudioIds = state.audioReceipts
        .map((entry) => entry.chunkId)
        .toSet();
    final priorDocuments = {for (final doc in prior.documents) doc.id: doc};
    if (migrated &&
        (state.nextSegment < prior.nextSegment ||
            state.nextDocument < prior.nextDocument ||
            !currentCueIds.containsAll(existingCues.keys) ||
            !currentAudioIds.containsAll(existingAudio.keys) ||
            state.documents.any(
              (doc) =>
                  priorDocuments.containsKey(doc.id) &&
                  !identical(priorDocuments[doc.id], doc),
            ) ||
            state.segments.any(
              (cue) =>
                  existingCues.containsKey(cue.id) &&
                  !identical(existingCues[cue.id], cue),
            ) ||
            state.audioReceipts.any(
              (receipt) =>
                  existingAudio.containsKey(receipt.chunkId) &&
                  !identical(existingAudio[receipt.chunkId], receipt),
            ))) {
      throw const ClassroomException('原课堂记录不能被替换');
    }
    final batch = state.segments.where(
      (cue) => !existingCues.containsKey(cue.id),
    );
    final receipts = state.audioReceipts.where(
      (item) => !existingAudio.containsKey(item.chunkId),
    );
    final aliveDocs = state.documents.map((doc) => doc.id).toSet();
    final retired = previous.documents.entries
        .where((entry) => !aliveDocs.contains(entry.key))
        .toList();
    final rawRefs = [...previous.raw];
    final docRefs = <String, _RecordRef>{};
    final allocated = <_RecordRef>[];
    var total = [
      ...rawRefs,
      for (final entry in previous.documents.entries)
        if (aliveDocs.contains(entry.key)) entry.value,
    ].fold<int>(0, (sum, ref) => sum + ref.bytes);
    var published = false;
    Future<_RecordRef> stage(String kind, Map<String, Object?> payload) async {
      final bytes = utf8.encode(jsonEncode({'version': 1, ...payload}));
      final size = bytes.length + 28;
      if (size > ClassroomStore._maxRecordBytes ||
          total + size > maxRoomBytes) {
        throw const ClassroomException('当前课堂资料已达上限');
      }
      final ref = _RecordRef(ClassroomStore._uuid.v4(), size);
      final box = await _cipher.encrypt(
        bytes,
        secretKey: key,
        aad: _objectAad(room, kind, ref.id),
      );
      await _publishSealed(_recordFor(target, ref.id), box.concatenation());
      allocated.add(ref);
      total += size;
      return ref;
    }

    try {
      if (batch.isNotEmpty || receipts.isNotEmpty) {
        rawRefs.add(
          await stage('raw', {
            'segments': [for (final cue in batch) cue.toJson()],
            'audioReceipts': [for (final receipt in receipts) receipt.toJson()],
          }),
        );
      }
      for (final doc in state.documents) {
        docRefs[doc.id] =
            previous.documents[doc.id] ??
            await stage('document', {'document': doc.toJson()});
      }
      final revision = ClassroomStore._uuid.v4();
      final bytes = utf8.encode(
        jsonEncode({
          'version': 2,
          'revision': revision,
          'nextSegment': state.nextSegment,
          'nextDocument': state.nextDocument,
          'cueOrder': state.segments.map((cue) => cue.id).toList(),
          'audio': rawRefs.map((ref) => ref.toJson()).toList(),
          'docs': docRefs.map((id, ref) => MapEntry(id, ref.toJson())),
        }),
      );
      if (bytes.length + 28 > maxIndexBytes ||
          total + bytes.length + 28 > maxRoomBytes) {
        throw const ClassroomException('当前课堂资料已达上限');
      }
      final box = await _cipher.encrypt(
        bytes,
        secretKey: key,
        aad: ClassroomStore._aad(room),
      );
      await _beforePublishIndex?.call(room);
      await _publishSealed(target, box.concatenation());
      published = true;
      final committed = state.withStorage(
        total + bytes.length + 28,
        maxRoomBytes,
      );
      final current = _ClassroomRead(
        committed,
        revision: revision,
        raw: rawRefs,
        documents: docRefs,
      );
      _remember(target.path, current);
      for (final entry in retired) {
        await _cleanOwnedFile(_recordFor(target, entry.value.id));
      }
      if (!migrated) {
        await _discardOrphans(target, {
          ...rawRefs.map((ref) => ref.id),
          ...docRefs.values.map((ref) => ref.id),
        });
      }
      return committed;
    } finally {
      if (!published) {
        for (final ref in allocated)
          await _cleanOwnedFile(_recordFor(target, ref.id));
      }
    }
  }
}

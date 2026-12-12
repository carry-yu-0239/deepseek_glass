import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:cryptography/cryptography.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute, kIsWeb;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:html/parser.dart' as html;
import 'package:html/dom.dart' as dom;
import 'package:uuid/uuid.dart';
import 'package:xml/xml.dart';

import '../models/classroom.dart';
import '../models/document_location.dart';
import '../models/classroom_audio_job.dart';

part 'classroom_record_codec.dart';

class ClassroomException implements Exception {
  const ClassroomException(this.message);
  final String message;
  @override
  String toString() => message;
}

class ClassroomStore {
  ClassroomStore({
    Future<Directory> Function()? supportDirectory,
    FlutterSecureStorage secureStorage = const FlutterSecureStorage(),
    Future<String> Function(PlatformFile)? pdfText,
    Future<List<String>> Function(PlatformFile)? pdfPages,
    Future<void> Function(String room)? beforePublishIndex,
  }) : _supportDirectory = supportDirectory ?? getApplicationSupportDirectory,
       _secure = secureStorage,
       _pdfText = pdfText,
       _pdfPages = pdfPages,
       _beforePublishIndex = beforePublishIndex;

  final Future<Directory> Function() _supportDirectory;
  final FlutterSecureStorage _secure;
  final Future<String> Function(PlatformFile)? _pdfText;
  final Future<List<String>> Function(PlatformFile)? _pdfPages;
  final Future<void> Function(String room)? _beforePublishIndex;
  final _readCache = LinkedHashMap<String, _ClassroomRead>();
  final _cipher = AesGcm.with256bits();
  final _sha = Sha256();
  static const _uuid = Uuid();
  static const _keyName = 'glassseek_classroom_aes_key_v1';
  static const _directoryName = 'glassseek-classroom-v1';
  static const _maxRecordBytes = 6 * 1024 * 1024;
  static const _maxPlainBytes = 1024 * 1024;
  static const maxImportBytes = 12 * 1024 * 1024;
  static const maxDocumentRunes = 24000;
  static const maxSegments = 1600;
  static const _maxAudioReceipts = 4096;
  static const maxDocuments = 12;
  static const _maxChunksPerDocument = 240;
  static const _maxCaptureRunes = 12000;
  static const _chunkRunes = 320;
  static final _roomWriters = <String, Future<void>>{};
  static Future<void> _keyWriter = Future.value();

  static const supportedExtensions = {
    'pdf',
    'docx',
    'pptx',
    'txt',
    'md',
    'markdown',
    'mdx',
    'csv',
    'tsv',
    'json',
    'jsonl',
    'srt',
    'vtt',
    'xml',
    'htm',
    'html',
    'yml',
    'yaml',
    'py',
    'dart',
    'js',
  };

  static final _controls = RegExp(r'[\x00-\x08\x0b\x0e-\x1f\x7f]');
  static final _safeCue = RegExp(r'^C[1-9][0-9]{0,8}$');
  static final _safeDocument = RegExp(r'^D[1-9][0-9]{0,8}$');

  Future<T> _enqueue<T>(String room, Future<T> Function(File?) action) async {
    final path = kIsWeb ? null : await _path(room);
    final key = path?.absolute.path ?? _browserKey(room);
    final before = _roomWriters[key] ?? Future<void>.value();
    final run = before.then((_) => action(path));
    final fence = run.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _roomWriters[key] = fence;
    try {
      return await run;
    } finally {
      if (identical(_roomWriters[key], fence)) _roomWriters.remove(key);
    }
  }

  Future<File> _path(String chatId) async {
    if (chatId.trim().isEmpty || chatId.length > 160) {
      throw const ClassroomException('无效的课堂会话');
    }
    final base = (await _supportDirectory()).path;
    final hash = await _sha.hash(utf8.encode(chatId));
    final name = hash.bytes
        .map((v) => v.toRadixString(16).padLeft(2, '0'))
        .join();
    final sep = Platform.pathSeparator;
    return File('$base$sep$_directoryName$sep$name.bin');
  }

  Future<SecretKey> _key({required bool create, Directory? parent}) async {
    SecretKey? parse(String? saved) {
      if (saved == null) return null;
      try {
        final bytes = base64Decode(saved);
        if (bytes.length == 32) return SecretKey(bytes);
      } on FormatException {
        // Leave an unreadable key untouched.
      }
      throw const ClassroomException('无法读取课堂密钥');
    }

    final first = parse(await _secure.read(key: _keyName));
    if (first != null) return first;
    if (!create) throw const ClassroomException('课堂密钥已丢失');
    final run = _keyWriter.then((_) async {
      final concurrent = parse(await _secure.read(key: _keyName));
      if (concurrent != null) return concurrent;
      if (parent != null && await parent.exists()) {
        await for (final item in parent.list(followLinks: false)) {
          if (item is File && item.path.endsWith('.bin'))
            throw const ClassroomException('课堂密钥已丢失');
        }
      }
      final key = await _cipher.newSecretKey();
      await _secure.write(
        key: _keyName,
        value: base64Encode(await key.extractBytes()),
      );
      return key;
    });
    _keyWriter = run.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return run;
  }

  static List<int> _aad(String chatId) => utf8.encode('classroom-v1:$chatId');

  Future<ClassroomSnapshot> read(String chatId) =>
      _enqueue(chatId, (file) async => (await _read(file, chatId)).snapshot);

  String _browserKey(String room) => 'glassseek.lesson.v1.$room';

  Future<_ClassroomRead> _read(File? source, String chatId) async {
    if (source == null) {
      final data = await _secure.read(key: _browserKey(chatId));
      if (data == null) return const _ClassroomRead(ClassroomSnapshot());
      return _ClassroomRead(_decodeSnapshot(jsonDecode(data)));
    }
    if (!await source.exists()) {
      // A crash before the first manifest swap (or just after deleting a
      // room) can leave encrypted objects that nobody can read. The scoped
      // writer lock makes it safe to remove them when this room reopens.
      await _discardOrphans(source, const {});
      return const _ClassroomRead(ClassroomSnapshot());
    }
    try {
      final key = await _key(create: false);
      final json = await _openRecord(source, key, _aad(chatId));
      if (json['version'] == 2)
        return await _openIndex(source, chatId, key, json);
      if (json['version'] != 1) throw const FormatException();
      return _ClassroomRead(
        _decodeSnapshot(
          json,
        ).withStorage(await source.length(), _ClassroomRecordIo.maxRoomBytes),
      );
    } on ClassroomException {
      rethrow;
    } on Object {
      throw const ClassroomException('无法读取课堂记录');
    }
  }

  ClassroomSnapshot _decodeSnapshot(Map<String, dynamic> json) {
    final segments = (json['segments'] as List)
        .map(
          (value) => ClassroomSegment.fromJson(
            Map<String, dynamic>.from(value as Map),
          ),
        )
        .toList();
    final documents = (json['documents'] as List)
        .map(
          (value) => ClassroomDocument.fromJson(
            Map<String, dynamic>.from(value as Map),
          ),
        )
        .toList();
    final receipts = (json['audioReceipts'] as List? ?? const [])
        .map(
          (item) => ClassroomAudioReceipt.fromJson(
            Map<String, dynamic>.from(item as Map),
          ),
        )
        .toList();
    final segmentIds = {for (final part in segments) part.id};
    final projectedIds = [
      for (final receipt in receipts) ...receipt.segmentIds,
    ];
    final nextC = json['nextSegment'] as int;
    final nextD = json['nextDocument'] as int;
    if (segments.length > maxSegments ||
        documents.length > maxDocuments ||
        receipts.length > _maxAudioReceipts ||
        {for (final receipt in receipts) receipt.chunkId}.length !=
            receipts.length ||
        projectedIds.toSet().length != projectedIds.length ||
        !segmentIds.containsAll(projectedIds) ||
        receipts.any(
          (receipt) =>
              (receipt.rawText?.runes.length ?? 0) > _maxCaptureRunes ||
              (receipt.gapReason != null && receipt.segmentIds.isNotEmpty),
        ) ||
        nextC < 1 ||
        nextC > 999999999 ||
        nextD < 1 ||
        nextD > 999999999 ||
        {for (final item in segments) item.id}.length != segments.length ||
        {for (final item in documents) item.id}.length != documents.length ||
        segments.any(
          (part) =>
              !_safeCue.hasMatch(part.id) ||
              int.parse(part.id.substring(1)) >= nextC ||
              part.text.trim().isEmpty ||
              part.text.runes.length > _chunkRunes ||
              part.endedAt.isBefore(part.startedAt),
        ) ||
        documents.any(
          (doc) =>
              !_safeDocument.hasMatch(doc.id) ||
              int.parse(doc.id.substring(1)) >= nextD ||
              doc.name.trim().isEmpty ||
              doc.chunks.isEmpty ||
              doc.chunks.length > _maxChunksPerDocument ||
              (doc.locations.isNotEmpty &&
                  doc.locations.length != doc.chunks.length) ||
              doc.unavailablePages.any((page) => page < 1 || page > 300) ||
              doc.chunks.any(
                (part) =>
                    part.trim().isEmpty || part.runes.length > _chunkRunes,
              ) ||
              doc.chunks.fold<int>(
                    0,
                    (chars, part) => chars + part.runes.length,
                  ) >
                  maxDocumentRunes,
        )) {
      throw const FormatException();
    }
    return ClassroomSnapshot(
      segments: List.unmodifiable(segments),
      documents: List.unmodifiable(documents),
      audioReceipts: List.unmodifiable(receipts),
      nextSegment: nextC,
      nextDocument: nextD,
    );
  }

  /// Records a result or durable gap and its immutable capture identity in the
  /// same atomic write. If the worker crashes before releasing the audio,
  /// reapplying the job cannot allocate new citation IDs.
  Future<ClassroomSnapshot> commitAudioJob(AudioJob job) =>
      commitAudioJobForResource(job.classroomId, job);

  // The queue remains keyed to the capture-owning conversation. Authentication
  // of evidence bytes is bound to the shared classroom resource instead.
  Future<ClassroomSnapshot> commitAudioJobForResource(
    String resourceId,
    AudioJob job,
  ) => _enqueue(resourceId, (target) async {
    final current = await _read(target, resourceId);
    final state = current.snapshot;
    final previous = state.audioReceipts
        .where((r) => r.chunkId == job.chunkId)
        .firstOrNull;
    if (previous != null) {
      if (previous.captureEpoch != job.captureEpoch ||
          previous.captureSeq != job.captureSeq ||
          previous.sampleStart != job.sampleStart ||
          previous.sampleEnd != job.sampleEnd ||
          !previous.startedAt.isAtSameMomentAs(job.startedAt) ||
          !previous.endedAt.isAtSameMomentAs(job.endedAt) ||
          previous.rawText != job.transcript ||
          previous.gapReason != job.gapReason) {
        throw const ClassroomException('课堂录音分片标识冲突');
      }
      return state;
    }
    final raw = job.transcript;
    if (raw == null && job.gapReason == null) {
      throw const ClassroomException('课堂录音尚未取得识别结果');
    }
    if (state.audioReceipts.length >= _maxAudioReceipts) {
      throw const ClassroomException('课堂录音记录已达上限');
    }
    if (raw != null && raw.runes.length > _maxCaptureRunes) {
      throw const ClassroomException('单段转写过长');
    }
    final normalized = _normalize(raw ?? '');
    final parts = _split(normalized);
    if (state.segments.length + parts.length > maxSegments ||
        state.nextSegment + parts.length > 999999999) {
      throw const ClassroomException('本课堂转写已达上限');
    }
    var next = state.nextSegment;
    final fresh = [
      for (final part in parts)
        ClassroomSegment(
          id: 'C${next++}',
          text: part.text,
          // The provider only returned whole-chunk text. Keep its real bounds
          // for every projection rather than inventing per-sentence times.
          startedAt: job.startedAt.toUtc(),
          endedAt: job.endedAt.toUtc(),
          timePrecision: ClassroomTimePrecision.capturedChunk,
        ),
    ];
    final receipt = ClassroomAudioReceipt(
      chunkId: job.chunkId,
      captureEpoch: job.captureEpoch,
      captureSeq: job.captureSeq,
      sampleStart: job.sampleStart,
      sampleEnd: job.sampleEnd,
      startedAt: job.startedAt,
      endedAt: job.endedAt,
      segmentIds: fresh.map((part) => part.id),
      rawText: raw,
      gapReason: job.gapReason,
    );
    final segments = [...state.segments, ...fresh]
      ..sort((a, b) {
        final time = a.startedAt.compareTo(b.startedAt);
        return time != 0
            ? time
            : int.parse(
                a.id.substring(1),
              ).compareTo(int.parse(b.id.substring(1)));
      });
    return _commitIndex(
      target,
      resourceId,
      current,
      ClassroomSnapshot(
        segments: List.unmodifiable(segments),
        documents: state.documents,
        audioReceipts: List.unmodifiable([...state.audioReceipts, receipt]),
        nextSegment: next,
        nextDocument: state.nextDocument,
      ),
    );
  });

  Future<ClassroomSnapshot> appendTranscript(
    String chatId,
    String text, {
    required DateTime startedAt,
    DateTime? endedAt,
  }) => _enqueue(chatId, (target) async {
    final current = await _read(target, chatId);
    final state = current.snapshot;
    final clean = _normalize(text);
    if (clean.isEmpty) return state;
    if (clean.runes.length > _maxCaptureRunes) {
      throw const ClassroomException('单段转写过长');
    }
    final parts = _split(clean);
    if (state.segments.length + parts.length > maxSegments ||
        state.nextSegment + parts.length > 999999999) {
      throw const ClassroomException('本课堂转写已达上限');
    }
    final start = startedAt.toUtc();
    final end = endedAt?.toUtc() ?? start;
    final duration = end.isBefore(start)
        ? Duration.zero
        : end.difference(start);
    final fresh = <ClassroomSegment>[];
    var next = state.nextSegment;
    final total = clean.runes.length;
    for (final part in parts) {
      final from = start.add(
        Duration(microseconds: duration.inMicroseconds * part.start ~/ total),
      );
      final to = start.add(
        Duration(microseconds: duration.inMicroseconds * part.end ~/ total),
      );
      final last = fresh.lastOrNull ?? state.segments.lastOrNull;
      if (last != null && last.text == part.text && last.startedAt == from)
        continue;
      fresh.add(
        ClassroomSegment(
          id: 'C${next++}',
          text: part.text,
          startedAt: from,
          endedAt: to,
        ),
      );
    }
    if (fresh.isEmpty) return state;
    return _commitIndex(
      target,
      chatId,
      current,
      ClassroomSnapshot(
        segments: List.unmodifiable([...state.segments, ...fresh]),
        documents: state.documents,
        audioReceipts: state.audioReceipts,
        nextSegment: next,
        nextDocument: state.nextDocument,
      ),
    );
  });

  static bool supportsDocumentExtraction(String extension, int bytes) {
    final limit = const {'pdf', 'docx', 'pptx'}.contains(extension)
        ? maxImportBytes
        : _maxPlainBytes;
    return supportedExtensions.contains(extension) &&
        bytes > 0 &&
        bytes <= limit;
  }

  /// Uses the same parser and size/ZIP guards without creating a classroom
  /// record. Authorized project indexing can use the result in memory.
  Future<ParsedDocument> parseDocument(PlatformFile source) async {
    final name = source.name
        .split(RegExp(r'[/\\]'))
        .last
        .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ')
        .trim();
    final extension = name.split('.').last.toLowerCase();
    if (!name.contains('.') || !supportedExtensions.contains(extension)) {
      throw const ClassroomException('请选择 PDF、DOCX、PPTX 或文本资料');
    }
    final limit = const {'pdf', 'docx', 'pptx'}.contains(extension)
        ? maxImportBytes
        : _maxPlainBytes;
    if (source.size <= 0 || source.size > limit) {
      throw const ClassroomException('文件为空或超出课堂资料大小上限');
    }
    final _DocumentExtraction extracted;
    if (extension == 'pdf') {
      final readPages = _pdfPages;
      final readLegacy = _pdfText;
      if (readPages != null) {
        final pages = await readPages(source);
        if (pages.length > 300)
          throw const ClassroomException('PDF 页数过多，请拆分后再导入');
        final blanks = <int>[], blocks = <_RawBlock>[];
        for (final (index, text) in pages.indexed) {
          final page = index + 1;
          if (_normalizeDocumentText(text).trim().isEmpty) {
            blanks.add(page);
            continue;
          }
          blocks.add(
            _RawBlock(text, DocumentLocation(page: page, kind: 'pdf')),
          );
        }
        if (blocks.isEmpty) {
          throw const ClassroomException('PDF 没有可提取文字，当前不支持扫描图片 OCR');
        }
        extracted = _DocumentExtraction(blocks, unavailablePages: blanks);
      } else if (readLegacy != null) {
        final text = await readLegacy(source);
        if (text.trim().isEmpty) {
          throw const ClassroomException('PDF 没有可提取文字，当前不支持扫描图片 OCR');
        }
        extracted = _DocumentExtraction([
          _RawBlock(text, const DocumentLocation()),
        ], paginationPartial: true);
      } else {
        throw const ClassroomException('当前设备无法提取 PDF 文本');
      }
    } else {
      final bytes = await _readInput(source, limit);
      try {
        extracted = await compute(_extractDocument, (extension, bytes));
      } on ClassroomException {
        rethrow;
      } on Object {
        throw const ClassroomException('无法读取这份资料的文字');
      }
    }
    final chunks = <String>[], locations = <DocumentLocation>[];
    var count = 0;
    for (final block in extracted.blocks) {
      final clean = _normalizeDocumentText(block.text);
      if (clean.trim().isEmpty) continue;
      final runes = clean.runes.toList();
      count += runes.length;
      if (count > maxDocumentRunes) {
        throw const ClassroomException('资料文字过长，请分成几个文件后再导入');
      }
      final lineAt = <int>[block.location.lineFrom ?? 1];
      for (final rune in runes) {
        lineAt.add(lineAt.last + (rune == 10 ? 1 : 0));
      }
      for (final part in _split(clean, preserveIndent: true)) {
        chunks.add(part.text);
        final locator = block.location;
        locations.add(
          DocumentLocation(
            page: locator.page,
            heading: locator.heading,
            paragraph: locator.paragraph,
            kind: locator.kind,
            timeFrom: locator.timeFrom,
            timeThrough: locator.timeThrough,
            lineFrom: locator.lineFrom == null ? null : lineAt[part.start],
            lineThrough: locator.lineFrom == null ? null : lineAt[part.end - 1],
          ),
        );
        if (chunks.length > _maxChunksPerDocument) {
          throw const ClassroomException('资料段落过多，请拆分后再导入');
        }
      }
    }
    if (chunks.isEmpty) throw const ClassroomException('资料没有可用文字');
    return ParsedDocument(
      name: name,
      chunks: List.unmodifiable(chunks),
      locations: List.unmodifiable(locations),
      unavailablePages: List.unmodifiable(extracted.unavailablePages),
      paginationPartial: extracted.paginationPartial,
    );
  }

  Future<ClassroomSnapshot> importDocument(
    String chatId,
    PlatformFile source,
  ) async {
    final parsed = await parseDocument(source);
    final name = parsed.name, chunks = parsed.chunks;
    return _enqueue(chatId, (target) async {
      final current = await _read(target, chatId);
      final state = current.snapshot;
      if (state.documents.length >= maxDocuments ||
          state.nextDocument >= 999999999) {
        throw const ClassroomException('课堂资料数量已达上限');
      }
      final safeName = String.fromCharCodes(name.runes.take(96));
      if (state.documents.any(
        (doc) =>
            doc.name == safeName &&
            doc.locations.isNotEmpty &&
            _same(doc.chunks, chunks),
      ))
        return state;
      final doc = ClassroomDocument(
        id: 'D${state.nextDocument}',
        name: safeName,
        addedAt: DateTime.now().toUtc(),
        chunks: List.unmodifiable(chunks),
        locations: parsed.locations,
        unavailablePages: parsed.unavailablePages,
        paginationPartial: parsed.paginationPartial,
      );
      return _commitIndex(
        target,
        chatId,
        current,
        ClassroomSnapshot(
          segments: state.segments,
          documents: List.unmodifiable([...state.documents, doc]),
          audioReceipts: state.audioReceipts,
          nextSegment: state.nextSegment,
          nextDocument: state.nextDocument + 1,
        ),
      );
    });
  }

  Future<ClassroomSnapshot> removeDocument(String chatId, String id) =>
      _enqueue(chatId, (target) async {
        final current = await _read(target, chatId);
        final state = current.snapshot;
        if (!state.documents.any((doc) => doc.id == id)) return state;
        return _commitIndex(
          target,
          chatId,
          current,
          ClassroomSnapshot(
            segments: state.segments,
            documents: List.unmodifiable(
              state.documents.where((doc) => doc.id != id),
            ),
            audioReceipts: state.audioReceipts,
            nextSegment: state.nextSegment,
            nextDocument: state.nextDocument,
          ),
        );
      });

  Future<void> delete(String chatId) => _enqueue(chatId, (target) async {
    if (target == null) return _secure.delete(key: _browserKey(chatId));
    _readCache.remove(target.path);
    if (await target.exists()) await target.delete();
    final objects = _recordsFor(target);
    if (await objects.exists()) await objects.delete(recursive: true);
    if (!await target.parent.exists()) return;
    await for (final file in target.parent.list(followLinks: false)) {
      if (file is File &&
          file.path.startsWith('${target.path}.') &&
          file.path.endsWith('.part')) {
        await file.delete();
      }
    }
  });

  static bool _same(List<String> a, List<String> b) =>
      a.length == b.length &&
      Iterable<int>.generate(a.length).every((i) => a[i] == b[i]);

  static String _normalize(String text) => text
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll(_controls, '')
      .trim();

  static String _normalizeDocumentText(String text) => text
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll(_controls, '');

  static List<({String text, int start, int end})> _split(
    String input, {
    bool preserveIndent = false,
  }) {
    final runes = input.runes.toList();
    final result = <({String text, int start, int end})>[];
    for (var start = 0; start < runes.length;) {
      var end = start + _chunkRunes;
      if (end >= runes.length) {
        end = runes.length;
      } else {
        for (var i = end - 1; i >= start + _chunkRunes ~/ 2; i--) {
          if (const {
            10,
            32,
            46,
            33,
            63,
            0x3002,
            0xff01,
            0xff1f,
          }.contains(runes[i])) {
            end = i + 1;
            break;
          }
        }
      }
      final slice = String.fromCharCodes(runes.getRange(start, end));
      final text = preserveIndent ? slice.trimRight() : slice.trim();
      if (text.trim().isNotEmpty)
        result.add((
          text: text,
          start: start,
          end: preserveIndent ? start + text.runes.length : end,
        ));
      start = end;
    }
    return result;
  }

  static Future<Uint8List> _readInput(PlatformFile source, int limit) async {
    if (source.bytes case final bytes?) {
      if (bytes.length != source.size || bytes.length > limit) {
        throw const ClassroomException('资料大小已变化，请重新选择');
      }
      return bytes;
    }
    final Stream<List<int>> data;
    if (source.readStream case final stream?) {
      data = stream;
    } else if (source.path case final path?) {
      data = File(path).openRead();
    } else {
      throw const ClassroomException('本地资料已不可用');
    }
    final output = BytesBuilder(copy: false);
    try {
      await for (final bytes in data) {
        if (bytes.length > limit - output.length) {
          throw const ClassroomException('资料超出课堂大小上限');
        }
        output.add(bytes);
      }
    } on FileSystemException {
      throw const ClassroomException('本地资料已不可用');
    }
    if (output.length != source.size) {
      throw const ClassroomException('资料大小已变化，请重新选择');
    }
    return output.takeBytes();
  }
}

class _RawBlock {
  const _RawBlock(this.text, this.location);
  final String text;
  final DocumentLocation location;
}

class _DocumentExtraction {
  const _DocumentExtraction(
    this.blocks, {
    this.unavailablePages = const [],
    this.paginationPartial = false,
  });
  final List<_RawBlock> blocks;
  final List<int> unavailablePages;
  final bool paginationPartial;
}

Future<_DocumentExtraction> _extractDocument((String, Uint8List) input) async {
  final (ext, bytes) = input;
  if (ext == 'docx' || ext == 'pptx') return _extractOffice(ext, bytes);
  final raw = _decodeText(
    bytes,
  ).replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (ext == 'html' || ext == 'htm') {
    return _htmlBody(raw);
  }
  if (ext == 'srt' || ext == 'vtt') {
    final blocks = <_RawBlock>[];
    final timing = RegExp(
      r'^((?:[0-9]{1,3}:)?[0-5][0-9]:[0-5][0-9][.,][0-9]{3})\s*-->\s*'
      r'((?:[0-9]{1,3}:)?[0-5][0-9]:[0-5][0-9][.,][0-9]{3})',
    );
    for (final item in raw.split(RegExp(r'\n\s*\n'))) {
      final lines = item.split('\n');
      final index = lines.indexWhere((line) => timing.hasMatch(line.trim()));
      if (index < 0 || lines.first.trimLeft().startsWith('NOTE')) continue;
      final range = timing.firstMatch(lines[index].trim())!;
      final text = lines.skip(index + 1).join('\n').trim();
      if (text.isNotEmpty)
        blocks.add(
          _RawBlock(
            text,
            DocumentLocation(
              kind: 'subtitle',
              timeFrom: range[1],
              timeThrough: range[2],
            ),
          ),
        );
    }
    return _DocumentExtraction(blocks);
  }
  if (ext == 'csv' || ext == 'tsv') {
    return _extractDelimited(raw, separator: ext == 'csv' ? 44 : 9);
  }
  if (const {'md', 'markdown', 'mdx'}.contains(ext)) {
    final blocks = <_RawBlock>[];
    final headings = <(int, String)>[];
    final lines = raw.split('\n');
    var from = 0;
    String? fence;
    final title = RegExp(r'^ {0,3}(#{1,6})[ 	]+(.+?)\s*#*\s*$');
    final marker = RegExp(r'^ {0,3}(`{3,}|~{3,})');
    void flush(int end) {
      if (end <= from) return;
      blocks.add(
        _RawBlock(
          lines.getRange(from, end).join('\n'),
          DocumentLocation(
            lineFrom: from + 1,
            heading: headings.isEmpty
                ? null
                : headings.map((item) => item.$2).join(' › '),
          ),
        ),
      );
    }

    for (var i = 0; i < lines.length; i++) {
      if (marker.firstMatch(lines[i])?[1] case final delimiter?) {
        if (fence == null ||
            (fence[0] == delimiter[0] && delimiter.length >= fence.length)) {
          fence = fence == null ? delimiter : null;
        }
        continue;
      }
      if (fence != null) continue;
      final heading = title.firstMatch(lines[i]);
      if (heading == null) continue;
      flush(i);
      from = i;
      final level = heading[1]!.length;
      while (headings.isNotEmpty && headings.last.$1 >= level)
        headings.removeLast();
      headings.add((
        level,
        String.fromCharCodes(heading[2]!.trim().runes.take(80)),
      ));
    }
    flush(lines.length);
    return _DocumentExtraction(blocks);
  }
  return _DocumentExtraction([
    _RawBlock(raw, const DocumentLocation(lineFrom: 1)),
  ]);
}

_DocumentExtraction _extractDelimited(String raw, {required int separator}) {
  final rows = <(int, String)>[];
  var line = 1, rowLine = 1, rowStart = 0;
  var quoted = false, atFieldStart = true;
  for (var i = 0; i < raw.length; i++) {
    final char = raw.codeUnitAt(i);
    if (char == 34 && (atFieldStart || quoted)) {
      if (quoted && i + 1 < raw.length && raw.codeUnitAt(i + 1) == 34) {
        i++; // RFC 4180 doubled quote inside a quoted field.
      } else {
        quoted = !quoted;
      }
      atFieldStart = false;
    } else if (char == 10) {
      line++;
      if (!quoted) {
        rows.add((rowLine, raw.substring(rowStart, i)));
        if (rows.length > 2400) {
          throw const ClassroomException('资料行过多，请拆分后再导入');
        }
        rowLine = line;
        rowStart = i + 1;
        atFieldStart = true;
      }
    } else {
      atFieldStart = !quoted && char == separator;
    }
  }
  if (quoted) throw const ClassroomException('表格资料的引号未闭合');
  if (rowStart < raw.length) rows.add((rowLine, raw.substring(rowStart)));
  final content = rows.where((row) => row.$2.trim().isNotEmpty).toList();
  final header = content.firstOrNull?.$2.replaceAll('\n', ' ');
  final heading = header == null
      ? null
      : String.fromCharCodes(header.runes.take(80));
  final blocks = <_RawBlock>[];
  var start = 0;
  while (start < content.length) {
    var end = start + 1;
    var current = content[start].$2.runes.length;
    while (end < content.length &&
        content[end].$1 ==
            content[end - 1].$1 + content[end - 1].$2.split('\n').length &&
        current + 1 + content[end].$2.runes.length <= 300) {
      current += 1 + content[end].$2.runes.length;
      end++;
    }
    blocks.add(
      _RawBlock(
        content.getRange(start, end).map((row) => row.$2).join('\n'),
        DocumentLocation(
          lineFrom: content[start].$1,
          kind: 'table_rows',
          heading: heading,
        ),
      ),
    );
    start = end;
  }
  return _DocumentExtraction(blocks);
}

String _decodeText(Uint8List bytes) {
  // UTF-8 and Unicode text exported from Office/Notepad.
  if (bytes.length >= 2 &&
      ((bytes[0] == 0xff && bytes[1] == 0xfe) ||
          (bytes[0] == 0xfe && bytes[1] == 0xff))) {
    if (bytes.length.isOdd) throw const FormatException();
    final endian = bytes[0] == 0xff ? Endian.little : Endian.big;
    final data = ByteData.sublistView(bytes);
    return String.fromCharCodes([
      for (var i = 2; i < bytes.length; i += 2) data.getUint16(i, endian),
    ]);
  }
  final result = utf8.decode(bytes);
  if (result.contains('\u0000')) throw const FormatException();
  return result;
}

// Pure Dart HTML5 parser. Never mounts nodes, runs scripts or loads resources.
_DocumentExtraction _htmlBody(String raw) {
  final page = html.parse(raw);
  final out = StringBuffer();
  final dynamicPage = page.querySelector('script,canvas,iframe') != null;
  const ignored = {
    'script',
    'style',
    'template',
    'noscript',
    'iframe',
    'canvas',
    'title',
    'head',
    'object',
    'svg',
  };
  const blocks = {
    'p',
    'div',
    'li',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'article',
    'section',
    'tr',
    'br',
    'pre',
    'hr',
    'blockquote',
    'main',
  };
  final invisible = RegExp(
    r'(?:^|;)\s*(?:display\s*:\s*none|visibility\s*:\s*hidden)\s*(?:!important)?\s*(?:;|$)',
    caseSensitive: false,
  );
  void visit(dom.Node node, int depth) {
    if (depth > 180) throw const ClassroomException('网页嵌套过深，无法安全提取正文');
    if (node is dom.Text) {
      out.write(node.data);
      return;
    }
    if (node is! dom.Element) return;
    final tag = node.localName;
    if (ignored.contains(tag) ||
        node.attributes.containsKey('hidden') ||
        invisible.hasMatch(node.attributes['style'] ?? ''))
      return;
    if (blocks.contains(tag)) out.writeln();
    for (final child in node.nodes) {
      visit(child, depth + 1);
    }
    if (blocks.contains(tag)) out.writeln();
    if (tag == 'td' || tag == 'th') out.write(' ');
  }

  if (page.body case final body?) visit(body, 0);
  final text = out
      .toString()
      .replaceAll(RegExp(r'\n(?:[ \t]*\n)+'), '\n')
      .trim();
  if (text.isEmpty)
    throw ClassroomException(
      dynamicPage ? '没有静态正文，课堂不会运行脚本或加载嵌入页面' : '网页没有可提取的正文，未识别图片文字',
    );
  return _DocumentExtraction([
    _RawBlock(
      text,
      DocumentLocation(
        kind: dynamicPage ? 'html-static' : 'html',
        heading: '网页正文节选',
      ),
    ),
  ]);
}

Future<_DocumentExtraction> _extractOffice(
  String extension,
  Uint8List bytes,
) async {
  final archive = _OfficeZip(bytes);
  if (extension == 'docx') {
    final main = await archive.xml('word/document.xml');
    if (main == null) throw const FormatException();
    final blocks = <_RawBlock>[];
    final headings = <(int, String)>[];
    var ordinal = 0;
    for (final paragraph in main.descendants.whereType<XmlElement>()) {
      if (paragraph.name.local != 'p') continue;
      ordinal++;
      final text = _paragraphText(paragraph);
      if (text.isEmpty) continue;
      final style = paragraph.descendants
          .whereType<XmlElement>()
          .where((node) => node.name.local == 'pStyle')
          .firstOrNull;
      final styleName = style?.attributes
          .where((item) => item.name.local == 'val')
          .firstOrNull
          ?.value;
      final level = styleName == null
          ? null
          : int.tryParse(
              RegExp(
                    r'^(?:Heading|标题)([1-9])$',
                    caseSensitive: false,
                  ).firstMatch(styleName)?[1] ??
                  '',
            );
      if (level != null) {
        while (headings.isNotEmpty && headings.last.$1 >= level)
          headings.removeLast();
        headings.add((level, String.fromCharCodes(text.runes.take(80))));
      }
      var table = false;
      for (
        XmlNode? parent = paragraph.parent;
        parent != null;
        parent = parent.parent
      ) {
        if (parent is XmlElement && parent.name.local == 'tc') {
          table = true;
          break;
        }
      }
      blocks.add(
        _RawBlock(
          text,
          DocumentLocation(
            paragraph: ordinal,
            heading: headings.isEmpty
                ? null
                : headings.map((item) => item.$2).join(' › '),
            kind: level != null
                ? 'heading'
                : table
                ? 'table_cell'
                : 'paragraph',
          ),
        ),
      );
    }
    return _DocumentExtraction(blocks);
  }
  final slides = archive.names
      .where((name) => _slidePath.hasMatch(name))
      .toList();
  if (slides.length > 160) throw const ClassroomException('PPT 页数过多，请拆分后再导入');
  if (slides.isEmpty) throw const FormatException();
  slides.sort(
    (a, b) => int.parse(
      _slidePath.firstMatch(a)!.group(1)!,
    ).compareTo(int.parse(_slidePath.firstMatch(b)!.group(1)!)),
  );
  final order = <String>[];
  var declaredCount = 0;
  final presentation = await archive.xml('ppt/presentation.xml');
  final relationships = await archive.xml('ppt/_rels/presentation.xml.rels');
  if (presentation != null && relationships != null) {
    final paths = <String, String>{};
    for (final relation in relationships.descendants.whereType<XmlElement>()) {
      if (relation.name.local != 'Relationship') continue;
      final id = relation.getAttribute('Id');
      final target = relation.getAttribute('Target');
      if (id == null || target == null) continue;
      final path = target.startsWith('/') ? target.substring(1) : 'ppt/$target';
      if (_slidePath.hasMatch(path) && slides.contains(path)) paths[id] = path;
    }
    for (final slide in presentation.descendants.whereType<XmlElement>()) {
      if (slide.name.local != 'sldId') continue;
      declaredCount++;
      final id = slide.attributes
          .where((a) => a.name.local == 'id' && paths.containsKey(a.value))
          .firstOrNull;
      final path = id == null ? null : paths[id.value];
      if (path != null && !order.contains(path)) order.add(path);
    }
  }
  final reliableOrder =
      order.isNotEmpty &&
      order.length == slides.length &&
      order.length == declaredCount;
  if (!reliableOrder) {
    order.addAll(slides.where((path) => !order.contains(path)).toList());
  }
  final blocks = <_RawBlock>[];
  final unavailable = <int>[];
  for (final (index, path) in order.indexed) {
    final page = reliableOrder ? index + 1 : null;
    final slide = await archive.xml(path);
    final entries = slide == null ? const <String>[] : _paragraphs(slide);
    if (entries.isEmpty) {
      if (page != null) unavailable.add(page);
    } else {
      blocks.add(
        _RawBlock(
          entries.join('\n'),
          DocumentLocation(page: page, kind: 'slide'),
        ),
      );
    }
    final notes = await _pptNotes(archive, path);
    if (notes.isNotEmpty) {
      blocks.add(
        _RawBlock(notes.join('\n'), DocumentLocation(page: page, kind: 'note')),
      );
    }
  }
  return _DocumentExtraction(
    blocks,
    unavailablePages: unavailable,
    paginationPartial: !reliableOrder,
  );
}

Future<List<String>> _pptNotes(_OfficeZip archive, String slide) async {
  final leaf = slide.split('/').last;
  final relationships = await archive.xml('ppt/slides/_rels/$leaf.rels');
  if (relationships == null) return const [];
  final targetPattern = RegExp(
    r'^(?:\.\./|/ppt/)notesSlides/(notesSlide[1-9][0-9]{0,5}\.xml)$',
  );
  for (final node in relationships.descendants.whereType<XmlElement>()) {
    if (node.name.local != 'Relationship' ||
        node.getAttribute('TargetMode') == 'External' ||
        !const {
          'http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesSlide',
          'http://purl.oclc.org/ooxml/officeDocument/relationships/notesSlide',
        }.contains(node.getAttribute('Type')))
      continue;
    final path = targetPattern.firstMatch(
      node.getAttribute('Target') ?? '',
    )?[1];
    if (path == null) continue;
    final notes = await archive.xml('ppt/notesSlides/$path');
    if (notes == null) continue;
    return [
      for (final shape in notes.descendants.whereType<XmlElement>())
        if (shape.name.local == 'sp' &&
            shape.descendants.whereType<XmlElement>().any(
              (item) =>
                  item.name.local == 'ph' &&
                  item.getAttribute('type') == 'body',
            ))
          for (final line in shape.descendants.whereType<XmlElement>())
            if (line.name.local == 'p')
              if (_paragraphText(line) case final body when body.isNotEmpty)
                body,
    ];
  }
  return const [];
}

final _slidePath = RegExp(r'^ppt/slides/slide([1-9][0-9]{0,5})\.xml$');
final _notesPath = RegExp(r'^ppt/notesSlides/notesSlide[1-9][0-9]{0,5}\.xml$');
final _slideRelsPath = RegExp(
  r'^ppt/slides/_rels/slide[1-9][0-9]{0,5}\.xml\.rels$',
);

String _paragraphText(XmlElement paragraph) => paragraph.descendants
    .whereType<XmlElement>()
    .where((child) => child.name.local == 't')
    .map((child) => child.innerText)
    .join()
    .trim();

List<String> _paragraphs(XmlDocument source) => [
  for (final paragraph in source.descendants.whereType<XmlElement>())
    if (paragraph.name.local == 'p')
      if (_paragraphText(paragraph) case final text when text.isNotEmpty) text,
];

/// A bounded reader for the few OOXML parts we actually need. Central
/// directory entries are never written to paths; compressed bytes are decoded
/// in small pieces with an output budget enforced independently of ZIP sizes.
class _OfficeZip {
  _OfficeZip(this.bytes) : data = ByteData.sublistView(bytes) {
    if (data.lengthInBytes < 22) throw const FormatException();
    final floor = bytes.length > 65557 ? bytes.length - 65557 : 0;
    var end = bytes.length - 22;
    while (end >= floor) {
      if (_u32(end) == 0x06054b50 && end + 22 + _u16(end + 20) == bytes.length)
        break;
      end--;
    }
    if (end < floor || _u16(end + 4) != 0 || _u16(end + 6) != 0)
      throw const FormatException();
    final count = _u16(end + 10);
    final size = _u32(end + 12);
    final start = _u32(end + 16);
    if (count > 2000 || _u16(end + 8) != count || start + size > end)
      throw const FormatException();
    _central = start;
    var cursor = start;
    for (var i = 0; i < count; i++) {
      if (cursor + 46 > start + size || _u32(cursor) != 0x02014b50)
        throw const FormatException();
      final nameLength = _u16(cursor + 28);
      final extraLength = _u16(cursor + 30);
      final commentLength = _u16(cursor + 32);
      final next = cursor + 46 + nameLength + extraLength + commentLength;
      if (next > start + size || nameLength > 2048)
        throw const FormatException();
      final name = utf8.decode(
        Uint8List.sublistView(bytes, cursor + 46, cursor + 46 + nameLength),
      );
      if (name == 'word/document.xml' ||
          name == 'ppt/presentation.xml' ||
          name == 'ppt/_rels/presentation.xml.rels' ||
          _slidePath.hasMatch(name) ||
          _notesPath.hasMatch(name) ||
          _slideRelsPath.hasMatch(name)) {
        if (_entries.containsKey(name)) throw const FormatException();
        _entries[name] = (
          method: _u16(cursor + 10),
          flags: _u16(cursor + 8),
          crc: _u32(cursor + 16),
          zipped: _u32(cursor + 20),
          plain: _u32(cursor + 24),
          offset: _u32(cursor + 42),
        );
      }
      cursor = next;
    }
  }

  final Uint8List bytes;
  final ByteData data;
  final _entries =
      <
        String,
        ({int method, int flags, int crc, int zipped, int plain, int offset})
      >{};
  late final int _central;
  var _processed = 0;
  static const _partLimit = 1536 * 1024;
  static const _workLimit = 8 * 1024 * 1024;

  Iterable<String> get names => _entries.keys;
  int _u16(int offset) => data.getUint16(offset, Endian.little);
  int _u32(int offset) => data.getUint32(offset, Endian.little);

  Future<XmlDocument?> xml(String name) async {
    final entry = _entries[name];
    if (entry == null) return null;
    final offset = entry.offset;
    if (entry.flags & 1 != 0 ||
        entry.plain > _partLimit ||
        _processed + entry.plain > _workLimit ||
        offset + 30 > _central ||
        _u32(offset) != 0x04034b50 ||
        _u16(offset + 6) & 1 != 0 ||
        _u16(offset + 8) != entry.method)
      throw const FormatException();
    final nameSize = _u16(offset + 26);
    final start = offset + 30 + nameSize + _u16(offset + 28);
    final end = start + entry.zipped;
    if (end > _central ||
        utf8.decode(
              Uint8List.sublistView(bytes, offset + 30, offset + 30 + nameSize),
            ) !=
            name) {
      throw const FormatException();
    }
    final Uint8List contents;
    if (entry.method == 0) {
      if (entry.zipped != entry.plain) throw const FormatException();
      contents = Uint8List.sublistView(bytes, start, end);
    } else if (entry.method == 8) {
      final output = BytesBuilder(copy: false);
      Iterable<List<int>> compressed() sync* {
        for (var cursor = start; cursor < end; cursor += 4096) {
          final limit = cursor + 4096 < end ? cursor + 4096 : end;
          yield Uint8List.sublistView(bytes, cursor, limit);
        }
      }

      await for (final chunk in ZLibCodec(
        raw: true,
      ).decoder.bind(Stream.fromIterable(compressed()))) {
        if (chunk.length > entry.plain - output.length)
          throw const FormatException();
        output.add(chunk);
      }
      contents = output.takeBytes();
    } else {
      throw const FormatException();
    }
    if (contents.length != entry.plain || getCrc32(contents) != entry.crc) {
      throw const FormatException();
    }
    _processed += contents.length;
    final source = _decodeText(contents);
    if (source.toUpperCase().contains('<!DOCTYPE') ||
        source.toUpperCase().contains('<!ENTITY')) {
      throw const FormatException();
    }
    return XmlDocument.parse(source);
  }
}

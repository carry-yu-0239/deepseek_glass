import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

import 'profile_directory.dart';
import 'storage_profile.dart';

import '../models/classroom_audio_job.dart';
import 'encrypted_file_blob.dart';

class AudioQueueFull implements Exception {
  const AudioQueueFull();
}

class AudioQueueException implements Exception {
  const AudioQueueException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Bounded encrypted job spool. The native owner is not released by retain;
/// its caller must ACK only after retain completes. Likewise release is for
/// a caller that has already committed a transcript or an explicit gap.
class ClassroomAudioJobStore {
  ClassroomAudioJobStore({
    this.profile = StorageProfile.original,
    Future<Directory> Function()? supportDirectory,
    FlutterSecureStorage secureStorage = const FlutterSecureStorage(),
    this.maxBytes = 8 * 1024 * 1024,
    this.maxAudio = const Duration(seconds: 180),
  }) : _supportDirectory =
           supportDirectory ?? (() => profileDirectory(profile)),
       _secure = secureStorage;

  final StorageProfile profile;
  final Future<Directory> Function() _supportDirectory;
  final FlutterSecureStorage _secure;
  final int maxBytes;
  final Duration maxAudio;
  final _cipher = AesGcm.with256bits();
  final _sha = Sha256();
  static const _keyName = 'glassseek_classroom_audio_jobs_key_v1';
  static const _maxMetadataBytes = 128 * 1024;
  static const _sampleRate = 16000;
  static const _uuid = Uuid();
  static final _tails = <String, Future<void>>{};
  static final _validName = RegExp(r'^[a-zA-Z0-9_-]{43}\.job$');

  Future<Directory> _directory() async => Directory(
    '${(await _supportDirectory()).path}${Platform.pathSeparator}glassseek-classroom-audio-v1',
  );

  Future<T> _locked<T>(Future<T> Function(Directory) action) async {
    final directory = await _directory();
    final previous = _tails[directory.path] ?? Future<void>.value();
    final operation = previous.then((_) => action(directory));
    final tail = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _tails[directory.path] = tail;
    try {
      return await operation;
    } finally {
      if (identical(_tails[directory.path], tail))
        _tails.remove(directory.path);
    }
  }

  static String _child(Directory directory, String name) =>
      '${directory.path}${Platform.pathSeparator}$name';

  Future<String> _id(AudioJob job) async => base64UrlEncode(
    (await _sha.hash(
      utf8.encode(jsonEncode([job.classroomId, job.chunkId])),
    )).bytes,
  ).replaceAll('=', '');

  File _metadata(Directory directory, String id) =>
      File(_child(directory, '$id.job'));
  File _audio(Directory directory, String id) =>
      File(_child(directory, '$id.wav.enc'));
  List<int> _metadataAad(String id) =>
      utf8.encode('classroom-audio-job-v1:$id');
  BlobAssociatedData _wavAad(String id, AudioJob job) =>
      (chunk, bytes) => utf8.encode(
        jsonEncode([
          'classroom-audio-wav-v1',
          id,
          job.captureEpoch,
          job.captureSeq,
          job.sampleStart,
          job.sampleEnd,
          job.authRevision,
          chunk,
          bytes,
        ]),
      );

  Future<SecretKey> _key({bool create = false}) async {
    final existing = await _secure.read(key: profile.key(_keyName));
    if (existing != null) {
      try {
        final bytes = base64Decode(existing);
        if (bytes.length == 32) return SecretKey(bytes);
      } on FormatException {
        // Never overwrite a key that existing ciphertext may need.
      }
      throw const AudioQueueException('无法读取课堂录音队列密钥');
    }
    if (!create) throw const AudioQueueException('课堂录音队列密钥已丢失');
    final key = await _cipher.newSecretKey();
    await _secure.write(
      key: profile.key(_keyName),
      value: base64Encode(await key.extractBytes()),
    );
    return key;
  }

  Future<AudioJob> _readMetadata(File file, String id, SecretKey key) async {
    final size = await file.length();
    if (size <= 28 || size > _maxMetadataBytes) {
      throw const AudioQueueException('课堂录音队列记录已损坏');
    }
    try {
      final plain = await _cipher.decrypt(
        SecretBox.fromConcatenation(
          await file.readAsBytes(),
          nonceLength: 12,
          macLength: 16,
        ),
        secretKey: key,
        aad: _metadataAad(id),
      );
      final job = AudioJob.fromJson(
        jsonDecode(utf8.decode(plain)) as Map<String, dynamic>,
      );
      if (await _id(job) != id)
        throw const FormatException('Audio job ID mismatch');
      return job;
    } on Object {
      throw const AudioQueueException('课堂录音队列记录已损坏');
    }
  }

  Future<void> _writeMetadata(
    Directory directory,
    String id,
    AudioJob job,
    SecretKey key,
  ) async {
    final plain = utf8.encode(jsonEncode(job.toJson()));
    if (plain.length + 28 > _maxMetadataBytes) {
      throw const AudioQueueException('课堂录音队列记录超出容量');
    }
    final box = await _cipher.encrypt(
      plain,
      secretKey: key,
      aad: _metadataAad(id),
    );
    final target = _metadata(directory, id);
    final temporary = File('${target.path}.${_uuid.v4()}.tmp');
    try {
      await temporary.writeAsBytes(box.concatenation(), flush: true);
      await temporary.rename(target.path);
    } finally {
      await _delete(temporary);
    }
  }

  Future<List<File>> _metadataFiles(Directory directory) async {
    if (!await directory.exists()) return [];
    return directory
        .list(followLinks: false)
        .where(
          (entry) =>
              entry is File &&
              _validName.hasMatch(
                entry.path.split(Platform.pathSeparator).last,
              ),
        )
        .cast<File>()
        .toList();
  }

  String _fileId(File source) =>
      source.path.split(Platform.pathSeparator).last.split('.').first;

  Future<AudioJob> retain(AudioJob job, File sealedWav) {
    Stream<List<int>> source() async* {
      if (await sealedWav.length() != job.byteLength) {
        throw const AudioQueueException('课堂录音分片不完整');
      }
      yield* sealedWav.openRead();
    }

    return retainStream(job, source());
  }

  Future<AudioJob> retainStream(
    AudioJob job,
    Stream<List<int>> audio,
  ) => _locked((directory) async {
    final id = await _id(job);
    final metadata = _metadata(directory, id);
    final existing = await _metadataFiles(directory);
    final payload = _audio(directory, id);
    if (await metadata.exists()) {
      final saved = await _readMetadata(metadata, id, await _key());
      if (!saved.sameCapture(job) || !await payload.exists()) {
        throw const AudioQueueException('课堂录音分片标识冲突');
      }
      return saved;
    }
    var samples = job.sampleEnd - job.sampleStart;
    var bytes = EncryptedFileBlob.encryptedSize(job.byteLength);
    if (existing.isNotEmpty) {
      final key = await _key();
      for (final file in existing) {
        final pending = await _readMetadata(file, _fileId(file), key);
        samples += pending.sampleEnd - pending.sampleStart;
        bytes += EncryptedFileBlob.encryptedSize(pending.byteLength);
      }
    }
    if (bytes > maxBytes ||
        samples * Duration.microsecondsPerSecond >
            maxAudio.inMicroseconds * _sampleRate) {
      throw const AudioQueueFull();
    }
    await directory.create(recursive: true);
    final key = await _key(create: existing.isEmpty && !await payload.exists());
    final temporary = File('${payload.path}.${_uuid.v4()}.tmp');
    var createdPayload = false;
    try {
      await EncryptedFileBlob(_cipher).write(
        source: audio,
        size: job.byteLength,
        key: key,
        file: temporary,
        aad: _wavAad(id, job),
      );
      await temporary.rename(payload.path);
      createdPayload = true;
      await _writeMetadata(directory, id, job, key);
      return job;
    } finally {
      await _delete(temporary);
      if (createdPayload && !await metadata.exists()) await _delete(payload);
    }
  });

  Future<List<AudioJob>> list(String classroomId) => _locked((directory) async {
    final files = await _metadataFiles(directory);
    if (files.isEmpty) return const [];
    final key = await _key();
    final jobs = [
      for (final file in files) await _readMetadata(file, _fileId(file), key),
    ].where((job) => job.classroomId == classroomId).toList();
    jobs.sort((a, b) {
      final time = a.startedAt.compareTo(b.startedAt);
      if (time != 0) return time;
      final epoch = a.captureEpoch.compareTo(b.captureEpoch);
      return epoch != 0 ? epoch : a.captureSeq.compareTo(b.captureSeq);
    });
    return List.unmodifiable(jobs);
  });

  Future<({AudioJob job, File payload, String id, SecretKey key})> _load(
    Directory directory,
    AudioJob job,
  ) async {
    final id = await _id(job);
    final metadata = _metadata(directory, id);
    if (!await metadata.exists()) throw const AudioQueueException('课堂录音分片已移除');
    final key = await _key();
    final saved = await _readMetadata(metadata, id, key);
    if (!saved.sameCapture(job)) throw const AudioQueueException('课堂录音分片标识冲突');
    return (job: saved, payload: _audio(directory, id), id: id, key: key);
  }

  Future<List<AudioJob>> readBackup() => _locked((directory) async {
    final files = await _metadataFiles(directory);
    if (files.isEmpty) return const [];
    final key = await _key();
    return [
      for (final file in files) await _readMetadata(file, _fileId(file), key),
    ];
  });

  Future<Uint8List> readAudio(AudioJob job) => _locked((directory) async {
    final loaded = await _load(directory, job);
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in EncryptedFileBlob(_cipher).read(
      file: loaded.payload,
      size: loaded.job.byteLength,
      key: loaded.key,
      aad: _wavAad(loaded.id, loaded.job),
    )) {
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  });

  Future<AudioJob> update(AudioJob job) => _locked((directory) async {
    final current = await _load(directory, job);
    if (current.job.attempts > job.attempts ||
        (current.job.transcript != null &&
            current.job.transcript != job.transcript) ||
        (current.job.gapReason != null &&
            current.job.gapReason != job.gapReason)) {
      throw const AudioQueueException('课堂录音队列记录已更新');
    }
    // Do not extend retention as a side effect of retry or recognition.
    final next = current.job.progress(
      attempts: job.attempts,
      retryAt: job.retryAt,
      transcript: job.transcript,
      providerRequestId: job.providerRequestId,
      gapReason: job.gapReason,
    );
    await _writeMetadata(directory, current.id, next, current.key);
    return next;
  });

  Future<void> release(AudioJob job) => _locked((directory) async {
    final id = await _id(job);
    if (await _metadata(directory, id).exists()) await _load(directory, job);
    await _delete(_metadata(directory, id));
    await _delete(_audio(directory, id));
  });

  /// Remove only unregistered ciphertext left between the blob and metadata
  /// writes. Native has not received an ACK for any such job.
  Future<void> sweepInterruptedWrites() => _locked((directory) async {
    if (!await directory.exists()) return;
    final idPattern = r'[a-zA-Z0-9_-]{43}';
    final blobPattern = RegExp('^($idPattern)\\.wav\\.enc\$');
    final tempPattern = RegExp(
      '^$idPattern(?:\\.job|\\.wav\\.enc)\\.[a-f0-9-]{36}\\.tmp\$',
    );
    await for (final file in directory.list(followLinks: false)) {
      if (file is! File) continue;
      final name = file.path.split(Platform.pathSeparator).last;
      if (tempPattern.hasMatch(name)) {
        await _delete(file);
        continue;
      }
      final match = blobPattern.firstMatch(name);
      if (match != null &&
          !await _metadata(directory, match.group(1)!).exists()) {
        await _delete(file);
      }
    }
  });

  static Future<void> _delete(File file) async {
    try {
      await file.delete();
    } on PathNotFoundException {
      // Retrying a previously completed cleanup is harmless.
    }
  }
}

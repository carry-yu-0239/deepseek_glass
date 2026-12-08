import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

typedef BackupStream = Stream<List<int>> Function();
typedef BackupAssetReader =
    Future<void> Function(String id, Stream<List<int>> bytes);

class BackupCancelled implements Exception {
  const BackupCancelled();
}

class BackupCancellation {
  bool _cancelled = false;
  void cancel() => _cancelled = true;
  void check() {
    if (_cancelled) throw const BackupCancelled();
  }
}

/// An in-memory unlock for the exact authenticated archive header.
class BackupUnlock {
  BackupUnlock._(this._key, this._header);

  final SecretKey _key;
  final Uint8List _header;

  void dispose() => _key.destroy();
}

class BackupArchive {
  static const formatVersion = 1;
  static const maxMetadata = 64 * 1024 * 1024;
  static const maxAssetBytes = 1200 * 1024 * 1024;
  static const maxFileBytes = maxMetadata + maxAssetBytes + 8 * 1024 * 1024;
  static const _block = 128 * 1024;
  static const _iterations = 600000;
  static const _tag = 16;
  static const _magic = [0x47, 0x4c, 0x41, 0x53, 0x53, 0x53, 0x45, 0x45, 0x4b];
  static const _headerSize = 26;

  static Future<SecretKey> _key(String password, List<int> salt) async {
    final bytes = utf8.encode(password);
    if (bytes.isEmpty || bytes.length > 1024) {
      throw const FormatException('Invalid backup password length');
    }
    return SecretKeyData(
      await compute(_derive, (bytes, salt)),
      overwriteWhenDestroyed: true,
    );
  }

  static Future<List<int>> _derive((List<int>, List<int>) input) async {
    final key = await Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: _iterations,
      bits: 256,
    ).deriveKey(secretKey: SecretKey(input.$1), nonce: input.$2);
    return key.extractBytes();
  }

  static Uint8List _int(int value) =>
      (ByteData(4)..setUint32(0, value)).buffer.asUint8List();

  static Map<String, int> assetSizes(Map<String, dynamic> manifest) {
    final input = manifest['assets'] as Map<String, dynamic>;
    if (input.length > 15000) throw const FormatException('Too many files');
    final sizes = <String, int>{};
    var total = 0;
    for (final MapEntry(:key, :value) in input.entries) {
      if (key.length > 384 || value is! int || value <= 0) {
        throw const FormatException('Invalid backup file size');
      }
      total += value;
      if (total > maxAssetBytes)
        throw const FormatException('Backup too large');
      sizes[key] = value;
    }
    return sizes;
  }

  static Stream<List<int>> encode({
    required Map<String, dynamic> manifest,
    required String password,
    required Map<String, BackupStream> assets,
    required BackupCancellation cancellation,
  }) async* {
    cancellation.check();
    final sizes = assetSizes(manifest);
    if (assets.length != sizes.length ||
        !assets.keys.every(sizes.containsKey)) {
      throw const FormatException('Backup file list mismatch');
    }
    final metadata = utf8.encode(jsonEncode(manifest));
    if (metadata.length > maxMetadata) {
      throw const FormatException('Backup catalog is too large');
    }
    final random = Random.secure();
    final salt = List<int>.generate(16, (_) => random.nextInt(256));
    final header = [..._magic, formatVersion, ...salt];
    final key = await _key(password, salt);
    final cipher = _Frames(key, header);
    try {
      cancellation.check();
      yield header;
      yield await cipher.seal(_int(metadata.length));
      for (var at = 0; at < metadata.length; at += _block) {
        cancellation.check();
        yield await cipher.seal(
          metadata.sublist(at, min(at + _block, metadata.length)),
        );
      }
      for (final MapEntry(key: id, value: size) in sizes.entries) {
        final source = _Bytes(assets[id]!());
        final digest = Sha256().newHashSink();
        try {
          for (var at = 0; at < size; at += _block) {
            cancellation.check();
            final bytes = await source.read(min(_block, size - at));
            digest.add(bytes);
            yield await cipher.seal(bytes);
          }
          if (!await source.done) throw const FormatException('File grew');
        } finally {
          await source.close();
        }
        digest.close();
        yield await cipher.seal((await digest.hash()).bytes);
      }
      cancellation.check();
      yield await cipher.seal(const [0]);
    } finally {
      key.destroy();
    }
  }

  static Future<
    ({Map<String, dynamic> manifest, String fingerprint, BackupUnlock unlock})
  >
  decode({
    required BackupStream source,
    String? password,
    BackupUnlock? unlock,
    required BackupCancellation cancellation,
    void Function(Map<String, dynamic>)? validate,
    BackupAssetReader? readAsset,
    String? expectedFingerprint,
  }) async {
    cancellation.check();
    if ((password == null) == (unlock == null)) {
      throw ArgumentError('Provide one backup unlock method');
    }
    final incoming = _Bytes(source());
    final fingerprint = Sha256().newHashSink();
    BackupUnlock? derived;
    try {
      final header = await incoming.read(_headerSize);
      if (!listEquals(header.sublist(0, _magic.length), _magic)) {
        throw const FormatException('Invalid GlassSeek backup');
      }
      if (header[_magic.length] != formatVersion) {
        throw const FormatException('Unsupported GlassSeek backup version');
      }
      if (unlock != null && !listEquals(header, unlock._header)) {
        throw const FormatException('Backup changed after preview');
      }
      final access =
          unlock ??
          (derived = BackupUnlock._(
            await _key(password!, header.sublist(10)),
            header,
          ));
      final cipher = _Frames(access._key, header);
      Future<Uint8List> read(int size) async {
        cancellation.check();
        return cipher.open(await incoming.read(size + _tag));
      }

      final length = ByteData.sublistView(await read(4)).getUint32(0);
      if (length == 0 || length > maxMetadata) {
        throw const FormatException('Invalid backup catalog size');
      }
      final metadata = BytesBuilder(copy: false);
      for (var at = 0; at < length; at += _block) {
        metadata.add(await read(min(_block, length - at)));
      }
      final raw = metadata.takeBytes();
      fingerprint.add(raw);
      final manifest = jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
      final sizes = assetSizes(manifest);
      validate?.call(manifest);
      for (final MapEntry(key: id, value: size) in sizes.entries) {
        var verified = false;
        Stream<List<int>> bytes() async* {
          final digest = Sha256().newHashSink();
          for (var at = 0; at < size; at += _block) {
            final chunk = await read(min(_block, size - at));
            digest.add(chunk);
            yield chunk;
          }
          digest.close();
          final claimed = await read(32);
          if (!listEquals((await digest.hash()).bytes, claimed)) {
            throw const FormatException('Backup file checksum mismatch');
          }
          fingerprint.add(claimed);
          verified = true;
        }

        if (readAsset == null) {
          await bytes().drain<void>();
        } else {
          await readAsset(id, bytes());
        }
        if (!verified) throw const FormatException('Backup file not verified');
      }
      if ((await read(1)).single != 0 || !await incoming.done) {
        throw const FormatException('Inconsistent end of backup');
      }
      fingerprint.close();
      final hash = (await fingerprint.hash()).toString();
      if (expectedFingerprint != null && hash != expectedFingerprint) {
        throw const FormatException('Backup changed after preview');
      }
      return (manifest: manifest, fingerprint: hash, unlock: access);
    } catch (_) {
      derived?.dispose();
      rethrow;
    } finally {
      await incoming.close();
    }
  }
}

class _Frames {
  _Frames(this.key, this.header);
  final SecretKey key;
  final List<int> header;
  final _aes = AesGcm.with256bits();
  int _ordinal = 0;

  Uint8List _nonce() {
    return (ByteData(12)..setUint32(8, _ordinal++)).buffer.asUint8List();
  }

  Future<List<int>> seal(List<int> bytes) async {
    final nonce = _nonce();
    final box = await _aes.encrypt(
      bytes,
      secretKey: key,
      nonce: nonce,
      aad: header,
    );
    return box.concatenation(nonce: false);
  }

  Future<Uint8List> open(Uint8List frame) async {
    final nonce = _nonce();
    return Uint8List.fromList(
      await _aes.decrypt(
        SecretBox(
          Uint8List.sublistView(frame, 0, frame.length - BackupArchive._tag),
          nonce: nonce,
          mac: Mac(
            Uint8List.sublistView(frame, frame.length - BackupArchive._tag),
          ),
        ),
        secretKey: key,
        aad: header,
      ),
    );
  }
}

class _Bytes {
  _Bytes(Stream<List<int>> stream) : _stream = StreamIterator(stream);

  final StreamIterator<List<int>> _stream;
  List<int> _buffer = const [];
  int _offset = 0;

  Future<bool> get done async {
    while (_offset == _buffer.length && await _stream.moveNext()) {
      _buffer = _stream.current;
      _offset = 0;
    }
    return _offset == _buffer.length;
  }

  Future<Uint8List> read(int size) async {
    final bytes = Uint8List(size);
    for (var at = 0; at < size;) {
      if (await done) throw const FormatException('Backup ended early');
      final count = min(_buffer.length - _offset, size - at);
      bytes.setRange(at, at + count, _buffer, _offset);
      at += count;
      _offset += count;
    }
    return bytes;
  }

  Future<void> close() => _stream.cancel();
}

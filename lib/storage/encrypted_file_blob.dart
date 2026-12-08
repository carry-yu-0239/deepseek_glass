import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

typedef BlobAssociatedData = List<int> Function(int chunk, int size);

/// The on-disk frame is nonce (12 bytes), ciphertext, then tag (16 bytes).
/// Do not change these parameters without versioning the caller's format.
class EncryptedFileBlob {
  EncryptedFileBlob(this.cipher);

  final AesGcm cipher;
  static const _blockSize = 128 * 1024;
  static const _overhead = 28;

  static int encryptedSize(int bytes) =>
      bytes + ((bytes + _blockSize - 1) ~/ _blockSize) * _overhead;

  Future<void> write({
    required Stream<List<int>> source,
    required int size,
    required SecretKey key,
    required File file,
    required BlobAssociatedData aad,
  }) async {
    final target = await file.open(mode: FileMode.write);
    var position = 0, used = 0, index = 0;
    final buffer = Uint8List(_blockSize);
    Future<void> emit() async {
      final box = await cipher.encrypt(
        Uint8List.sublistView(buffer, 0, used),
        secretKey: key,
        aad: aad(index++, used),
      );
      await target.writeFrom(box.concatenation());
      used = 0;
    }

    try {
      await for (final data in source) {
        if (data.length > size - position) {
          throw const FormatException('Attachment size changed');
        }
        position += data.length;
        for (var offset = 0; offset < data.length;) {
          final available = _blockSize - used;
          final count = data.length - offset < available
              ? data.length - offset
              : available;
          buffer.setRange(used, used + count, data, offset);
          used += count;
          offset += count;
          if (used == _blockSize) await emit();
        }
      }
      if (position != size)
        throw const FormatException('Attachment size changed');
      if (used != 0) await emit();
      await target.flush();
    } finally {
      await target.close();
    }
  }

  Stream<List<int>> read({
    required File file,
    required int size,
    required SecretKey key,
    required BlobAssociatedData aad,
  }) async* {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() != encryptedSize(size)) {
      throw const FormatException('Attachment length mismatch');
    }
    final source = await file.open();
    try {
      var index = 0;
      for (var offset = 0; offset < size; offset += _blockSize) {
        final remaining = size - offset;
        final bytes = remaining < _blockSize ? remaining : _blockSize;
        final encrypted = await source.read(bytes + _overhead);
        if (encrypted.length != bytes + _overhead) {
          throw const FormatException('Attachment frame is truncated');
        }
        yield await cipher.decrypt(
          SecretBox.fromConcatenation(
            encrypted,
            nonceLength: 12,
            macLength: 16,
          ),
          secretKey: key,
          aad: aad(index++, bytes),
        );
      }
    } finally {
      await source.close();
    }
  }
}

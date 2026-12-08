import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'profile_directory.dart';
import 'storage_profile.dart';

import '../models/draft_snapshot.dart';
import '../models/sent_attachment.dart';
import 'encrypted_file_blob.dart';
import 'workspace_store.dart';

class DraftAssetException implements Exception {
  const DraftAssetException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Stores draft attachments encrypted and separate from workspace resources.
/// The caller commits the owning view record before removing released assets.
class DraftAssetStore {
  DraftAssetStore({
    this.profile = StorageProfile.original,
    Future<Directory> Function()? supportDirectory,
    Future<Directory> Function()? temporaryDirectory,
    FlutterSecureStorage secureStorage = const FlutterSecureStorage(),
  }) : _supportDirectory =
           supportDirectory ?? (() => profileDirectory(profile)),
       _temporaryDirectory = temporaryDirectory ?? getTemporaryDirectory,
       _secureStorage = secureStorage;

  final StorageProfile profile;
  final Future<Directory> Function() _supportDirectory, _temporaryDirectory;
  final FlutterSecureStorage _secureStorage;

  static const _keyName = 'glassseek_draft_assets_key_v1';
  static const _quota = 512 * 1024 * 1024;
  static final _validId = RegExp(
    r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
  );
  static final _unsafeName = RegExp(r'[<>:"/\\|?*\x00-\x1f\x7f]');
  static const _uuid = Uuid();
  static final _tails = <String, Future<void>>{};
  final _cipher = AesGcm.with256bits();
  final _hash = Sha256();

  Future<Directory> _root() async => Directory(
    '${(await _supportDirectory()).path}${Platform.pathSeparator}glassseek-drafts-v1',
  );

  Future<Directory> _ownerDirectory(Directory root, String owner) async {
    if (owner.isEmpty) throw const DraftAssetException('缺少草稿会话');
    final hash = await _hash.hash(utf8.encode(owner));
    final safe = base64UrlEncode(hash.bytes).replaceAll('=', '');
    return Directory('${root.path}${Platform.pathSeparator}$safe');
  }

  File _blob(Directory home, String id) {
    if (!_validId.hasMatch(id)) throw const DraftAssetException('附件编号无效');
    return File('${home.path}${Platform.pathSeparator}$id.enc');
  }

  Future<SecretKey> _key({required bool create}) async {
    final value = await _secureStorage.read(key: profile.key(_keyName));
    if (value != null) {
      try {
        final bytes = base64Decode(value);
        if (bytes.length == 32) return SecretKey(bytes);
      } on FormatException {
        // Preserve the stored key and all affected files.
      }
      throw const DraftAssetException('无法读取草稿附件密钥');
    }
    if (!create) throw const DraftAssetException('草稿附件密钥已丢失');
    final key = await _cipher.newSecretKey();
    await _secureStorage.write(
      key: profile.key(_keyName),
      value: base64Encode(await key.extractBytes()),
    );
    return key;
  }

  static BlobAssociatedData _aad(String owner, DraftAttachment attachment) =>
      (chunk, bytes) => utf8.encode(
        jsonEncode([
          'draft-file-v1',
          owner,
          attachment.assetId,
          attachment.name,
          attachment.size,
          chunk,
          bytes,
        ]),
      );

  static Stream<List<int>> _source(PlatformFile file) {
    if (file.bytes case final bytes?) return Stream.value(bytes);
    if (file.path case final path?) return File(path).openRead();
    if (file.readStream case final stream?) return stream;
    throw const DraftAssetException('无法读取附件');
  }

  static String _safeName(String name) {
    final clean = name.replaceAll(_unsafeName, '_').trim();
    final dot = clean.lastIndexOf('.');
    final stem = dot > 0 ? clean.substring(0, dot) : '附件';
    final short = String.fromCharCodes(stem.runes.take(100)).trim();
    return '${short.isEmpty ? '附件' : short}.${clean.substring(dot + 1)}';
  }

  Future<T> _withRoot<T>(Future<T> Function(Directory) action) async {
    final root = await _root();
    final previous = _tails[root.path] ?? Future<void>.value();
    final operation = previous.then((_) => action(root));
    final tail = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _tails[root.path] = tail;
    try {
      return await operation;
    } finally {
      if (identical(_tails[root.path], tail)) _tails.remove(root.path);
    }
  }

  Future<DraftAttachment> importFile(String owner, PlatformFile file) =>
      _withRoot((root) => _import(root, owner, file));

  Future<DraftAttachment> _import(
    Directory root,
    String owner,
    PlatformFile file,
  ) async {
    if (!WorkspaceStore.isSupported(file)) {
      throw const DraftAssetException('附件类型或大小不受支持');
    }
    final home = await _ownerDirectory(root, owner);
    await home.create(recursive: true);
    var used = 0;
    await for (final entry in root.list(recursive: true, followLinks: false)) {
      if (entry is File &&
          (entry.path.endsWith('.enc') || entry.path.endsWith('.tmp'))) {
        try {
          used += await entry.length();
        } on PathNotFoundException {
          // A just-released asset no longer counts toward the quota.
        }
      }
    }
    if (used + EncryptedFileBlob.encryptedSize(file.size) > _quota) {
      throw const DraftAssetException('草稿附件空间已满');
    }
    final key = await _key(create: used == 0);
    final item = DraftAttachment(
      assetId: _uuid.v4(),
      name: _safeName(file.name),
      size: file.size,
    );
    final target = _blob(home, item.assetId);
    final temporary = File('${target.path}.tmp');
    try {
      await EncryptedFileBlob(_cipher).write(
        source: _source(file),
        size: item.size,
        key: key,
        file: temporary,
        aad: _aad(owner, item),
      );
      await temporary.rename(target.path);
      return item;
    } on FormatException {
      throw const DraftAssetException('文件大小已变化，请重新选择');
    } finally {
      try {
        await temporary.delete();
      } on FileSystemException {
        // After rename there is no temporary file.
      }
    }
  }

  static void validateBackupFile(String owner, DraftAttachment attachment) {
    if (owner.isEmpty ||
        owner.length > 160 ||
        !_validId.hasMatch(attachment.assetId)) {
      throw const FormatException('Invalid draft attachment ID');
    }
    if (!WorkspaceStore.supportsMetadata(attachment.name, attachment.size) ||
        _unsafeName.hasMatch(attachment.name)) {
      throw const FormatException('Invalid draft attachment');
    }
  }

  // Only called against a new, unpublished restore profile.
  Future<void> restoreBackupFile(
    String owner,
    DraftAttachment attachment,
    Stream<List<int>> source,
  ) => _withRoot((root) async {
    validateBackupFile(owner, attachment);
    final home = await _ownerDirectory(root, owner);
    await home.create(recursive: true);
    final file = _blob(home, attachment.assetId);
    if (await file.exists())
      throw const FormatException('Duplicate attachment');
    await EncryptedFileBlob(_cipher).write(
      source: source,
      size: attachment.size,
      key: await _key(create: true),
      file: file,
      aad: _aad(owner, attachment),
    );
  });

  Stream<List<int>> openRead(String owner, DraftAttachment attachment) async* {
    try {
      final file = _blob(
        await _ownerDirectory(await _root(), owner),
        attachment.assetId,
      );
      await for (final chunk in EncryptedFileBlob(_cipher).read(
        file: file,
        size: attachment.size,
        key: await _key(create: false),
        aad: _aad(owner, attachment),
      )) {
        yield chunk;
      }
    } on DraftAssetException {
      rethrow;
    } on Object {
      throw const DraftAssetException('附件缺失或已损坏，请重新选择');
    }
  }

  static const _identifierPrefix = 'draft-asset:';

  static DraftAttachment? metadata(PlatformFile file) {
    final value = file.identifier;
    if (value == null || !value.startsWith(_identifierPrefix)) return null;
    return DraftAttachment(
      assetId: value.substring(_identifierPrefix.length),
      name: file.name,
      size: file.size,
    );
  }

  PlatformFile forComposer(String owner, DraftAttachment asset) => PlatformFile(
    name: asset.name,
    size: asset.size,
    identifier: '$_identifierPrefix${asset.assetId}',
    readStream: Stream<List<int>>.multi((controller) {
      final subscription = openRead(owner, asset).listen(
        controller.add,
        onError: controller.addError,
        onDone: controller.close,
      );
      controller.onCancel = subscription.cancel;
    }),
  );

  Future<Directory> _stageRoot() async => Directory(
    '${(await _temporaryDirectory()).path}${Platform.pathSeparator}glassseek-draft-send-v1',
  );

  Future<void> purgeSendCopies() async {
    final root = await _stageRoot();
    try {
      if (!await root.exists()) return;
      await for (final child in root.list(followLinks: false)) {
        if (child is Directory &&
            child.path.split(Platform.pathSeparator).last.startsWith('send-')) {
          await DraftSendFiles._(const [], child).dispose();
        }
      }
    } on FileSystemException {
      // Repair of stale temporary copies must not prevent startup.
    }
  }

  /// Authenticate all selected bytes before starting any external upload.
  Future<DraftSendFiles> stageForSend(
    String owner,
    List<DraftAttachment> assets,
  ) async {
    final root = await _stageRoot();
    await root.create(recursive: true);
    final folder = await root.createTemp('send-');
    try {
      final files = <PlatformFile>[];
      for (final item in assets) {
        if (!_validId.hasMatch(item.assetId)) {
          throw const DraftAssetException('附件编号无效');
        }
        final file = File(
          '${folder.path}${Platform.pathSeparator}${item.assetId}',
        );
        final sink = await file.open(mode: FileMode.write);
        try {
          await for (final bytes in openRead(owner, item)) {
            await sink.writeFrom(bytes);
          }
          await sink.flush();
        } finally {
          await sink.close();
        }
        files.add(
          PlatformFile(name: item.name, path: file.path, size: item.size),
        );
      }
      return DraftSendFiles._(List.unmodifiable(files), folder);
    } catch (_) {
      await DraftSendFiles._(const [], folder).dispose();
      rethrow;
    }
  }

  /// Only call after a successful cold read of the complete draft manifest.
  /// A grace period protects recent imports that may not be in that snapshot.
  Future<void> sweepUnowned(
    Map<String, DraftSnapshot> committed, {
    Duration grace = const Duration(days: 1),
    Iterable<SentAttachmentReference> sent = const [],
  }) => _withRoot((root) async {
    if (!await root.exists()) return;
    final live = <String>{};
    for (final entry in committed.entries) {
      final owner = await _ownerDirectory(root, entry.key);
      for (final asset in entry.value.attachments) {
        live.add(_blob(owner, asset.assetId).path);
      }
    }
    final cutoff = DateTime.now().subtract(grace);
    for (final asset in sent) {
      final owner = asset.ownerId;
      final local = asset.local;
      if (owner != null && local != null) {
        live.add(_blob(await _ownerDirectory(root, owner), local.assetId).path);
      }
    }
    await for (final folder in root.list(followLinks: false)) {
      if (folder is! Directory) continue;
      await for (final file in folder.list(followLinks: false)) {
        if (file is! File || live.contains(file.path)) continue;
        final base = file.path.split(Platform.pathSeparator).last;
        final id = base.replaceFirst(RegExp(r'\.enc(?:\.tmp)?$'), '');
        if (id == base || !_validId.hasMatch(id)) continue;
        try {
          if ((await file.lastModified()).isBefore(cutoff)) await file.delete();
        } on FileSystemException {
          // Retry on next startup.
        }
      }
    }
  });

  Future<void> remove(String owner, DraftAttachment attachment) async {
    final blob = _blob(
      await _ownerDirectory(await _root(), owner),
      attachment.assetId,
    );
    try {
      await blob.delete();
    } on PathNotFoundException {
      // Release is idempotent.
    }
  }
}

class DraftSendFiles {
  DraftSendFiles._(this.files, this._folder);
  final List<PlatformFile> files;
  final Directory _folder;

  Future<void> dispose() async {
    try {
      await _folder.delete(recursive: true);
    } on FileSystemException {
      // The next cold launch can retry cleanup.
    }
  }
}

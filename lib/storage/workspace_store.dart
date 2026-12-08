import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'profile_directory.dart';
import 'storage_profile.dart';

import '../models/workspace.dart';
import '../models/generation_overrides.dart';
import '../services/workspace_naming.dart';
import 'encrypted_file_blob.dart';

class WorkspaceException implements Exception {
  const WorkspaceException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Owns authenticated temporary copies for one explicit send. The sender must
/// dispose these only after the upload and any local thumbnail creation finish.
class StagedWorkspaceFiles {
  StagedWorkspaceFiles._(this.files, this._directory);
  final List<PlatformFile> files;
  final Directory? _directory;

  Future<void> dispose() async {
    if (_directory case final directory?) {
      try {
        await directory.delete(recursive: true);
      } on FileSystemException {
        // It may already have been removed or retried after pruning.
      }
    }
  }
}

class WorkspaceStore {
  WorkspaceStore({
    this.profile = StorageProfile.original,
    Future<Directory> Function()? supportDirectory,
    Future<Directory> Function()? temporaryDirectory,
    FlutterSecureStorage secureStorage = const FlutterSecureStorage(),
  }) : _supportDirectory =
           supportDirectory ?? (() => profileDirectory(profile)),
       _temporaryDirectory = temporaryDirectory ?? getTemporaryDirectory,
       _secureStorage = secureStorage;

  final StorageProfile profile;
  final Future<Directory> Function() _supportDirectory;
  final Future<Directory> Function() _temporaryDirectory;
  final FlutterSecureStorage _secureStorage;
  final _cipher = AesGcm.with256bits();
  static const _uuid = Uuid();
  static const _keyName = 'glassseek_workspace_aes_key_v1';
  static const _dirName = 'glassseek-workspace-v1';
  static const _stageName = 'glassseek-workspace-send-v1';
  static const _indexName = 'workspace.index';
  static const _overhead = 28;
  static const _maxIndexSize = 8 * 1024 * 1024;
  static Future<void> _tail = Future.value();

  static const maxProjectNameLength = 60;
  static const maxProjectPromptLength = 10000;
  static const maxProjects = 60;
  static const maxFiles = 240;
  static const _maxPendingDeletions = 240;
  static const maxTotalBytes = 512 * 1024 * 1024;
  static const maxFilesPerSend = 5;

  static const _images = {'jpg', 'jpeg', 'png', 'gif', 'webp'};
  static const _rich = {'pdf', 'doc', 'docx', 'ppt', 'pptx'};
  static const supportedExtensions = {
    ..._images,
    ..._rich,
    'txt',
    'md',
    'csv',
    'json',
    'html',
    'py',
    'dart',
    'js',
  };

  static final _validId = RegExp(
    r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
  );
  static final _badNameChars = RegExp(r'[<>:"/\\|?*\x00-\x1f\x7f]');

  static bool isSupported(PlatformFile file) =>
      (file.path != null || file.bytes != null || file.readStream != null) &&
      supportsMetadata(file.name, file.size);

  static String _extension(String name) {
    final end = name.lastIndexOf('.');
    return end < 0 ? '' : name.substring(end + 1).toLowerCase();
  }

  static bool supportsMetadata(String name, int length) {
    final extension = _extension(name);
    final limit = _images.contains(extension) || _rich.contains(extension)
        ? 64
        : 32;
    return supportedExtensions.contains(extension) &&
        length > 0 &&
        length <= limit * 1024 * 1024;
  }

  static String _safeName(String raw) {
    final clean = raw.replaceAll(_badNameChars, '_').trim();
    final dot = clean.lastIndexOf('.');
    final basename = dot > 0 ? clean.substring(0, dot) : '附件';
    final clipped = String.fromCharCodes(basename.runes.take(100)).trim();
    return '${clipped.isEmpty ? '附件' : clipped}.${_extension(clean)}';
  }

  Future<T> _withLock<T>(Future<T> Function() run) {
    final operation = _tail.then((_) => run());
    _tail = operation.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return operation;
  }

  Future<Directory> _workspaceDirectory() async =>
      Directory(_child((await _supportDirectory()).path, _dirName));
  Future<Directory> _stageDirectory() async =>
      Directory(_child((await _temporaryDirectory()).path, _stageName));

  static String _child(String path, String name) =>
      '$path${Platform.pathSeparator}$name';
  File _index(Directory home) => File(_child(home.path, _indexName));
  File _blob(Directory home, String id) => File(_child(home.path, '$id.bin'));

  Future<SecretKey> _key({required bool create}) async {
    final secret = await _secureStorage.read(key: profile.key(_keyName));
    if (secret != null) {
      try {
        final key = base64Decode(secret);
        if (key.length == 32) return SecretKey(key);
      } on FormatException {
        // Never replace a key that could be needed by existing data.
      }
      throw const WorkspaceException('无法读取资料库密钥');
    }
    if (!create) throw const WorkspaceException('资料库密钥已丢失');
    final key = await _cipher.newSecretKey();
    await _secureStorage.write(
      key: profile.key(_keyName),
      value: base64Encode(await key.extractBytes()),
    );
    return key;
  }

  Future<WorkspaceSnapshot> read() =>
      _withLock(() async => _readIndex(await _workspaceDirectory()));

  Stream<List<int>> openBackupFile(WorkspaceFile item) async* {
    if (!_validId.hasMatch(item.id)) throw const FormatException();
    final home = await _workspaceDirectory();
    yield* EncryptedFileBlob(_cipher).read(
      file: _blob(home, item.id),
      size: item.size,
      key: await _key(create: false),
      aad: (chunk, size) => _aad(item, chunk, size),
    );
  }

  // Only called against a new, unpublished restore profile.
  Future<void> restoreBackup(WorkspaceSnapshot snapshot) => _withLock(() async {
    validateBackup(snapshot);
    final home = await _workspaceDirectory();
    await _writeIndex(
      home,
      snapshot.projects,
      snapshot.files,
      snapshot.pendingDeletions,
    );
    await _readIndex(home); // reuse the active index's validation and quotas
  });

  Future<void> restoreBackupFile(
    WorkspaceFile item,
    Stream<List<int>> source,
  ) => _withLock(() async {
    if (!_validId.hasMatch(item.id)) throw const FormatException();
    final home = await _workspaceDirectory();
    final key = await _key(create: false);
    await EncryptedFileBlob(_cipher).write(
      source: source,
      size: item.size,
      key: key,
      file: _blob(home, item.id),
      aad: (chunk, size) => _aad(item, chunk, size),
    );
  });

  Future<WorkspaceSnapshot> _readIndex(Directory home) async {
    final index = _index(home);
    if (!await index.exists()) return const WorkspaceSnapshot();
    try {
      final size = await index.length();
      if (size < _overhead || size > _maxIndexSize)
        throw const FormatException();
      final encrypted = await index.readAsBytes();
      final contents = await _cipher.decrypt(
        SecretBox.fromConcatenation(encrypted, nonceLength: 12, macLength: 16),
        secretKey: await _key(create: false),
        aad: utf8.encode(_indexName),
      );
      final value = jsonDecode(utf8.decode(contents)) as Map<String, dynamic>;
      if (value['version'] != 1) throw const FormatException();
      final projects = (value['projects'] as List)
          .map(
            (entry) =>
                ChatProject.fromJson(Map<String, dynamic>.from(entry as Map)),
          )
          .toList();
      final files = (value['files'] as List)
          .map(
            (entry) =>
                WorkspaceFile.fromJson(Map<String, dynamic>.from(entry as Map)),
          )
          .toList();
      final pending = <String, Set<String>>{
        for (final entry
            in (value['pendingDeletions'] as Map? ?? const {}).entries)
          entry.key as String: Set<String>.unmodifiable(
            (entry.value as List).cast<String>(),
          ),
      };
      final snapshot = WorkspaceSnapshot(
        projects: List.unmodifiable(projects),
        files: List.unmodifiable(files),
        pendingDeletions: Map.unmodifiable(pending),
      );
      validateBackup(snapshot);
      return snapshot;
    } on WorkspaceException {
      rethrow;
    } on Object {
      throw const WorkspaceException('无法读取资料库');
    }
  }

  static void validateBackup(WorkspaceSnapshot snapshot) {
    final projects = snapshot.projects;
    final files = snapshot.files;
    final pending = snapshot.pendingDeletions;
    final projectIds = {for (final project in projects) project.id};
    final fileIds = {for (final file in files) file.id};
    if (pending.length > _maxPendingDeletions ||
        pending.entries.any(
          (entry) =>
              !_validId.hasMatch(entry.key) ||
              projectIds.contains(entry.key) ||
              entry.value.length > maxFiles ||
              entry.value.any(
                (id) => !_validId.hasMatch(id) || fileIds.contains(id),
              ),
        ) ||
        projectIds.length != projects.length ||
        fileIds.length != files.length ||
        projects.length > maxProjects ||
        files.length > maxFiles ||
        projects.any(
          (project) =>
              !_validId.hasMatch(project.id) ||
              project.name.trim().isEmpty ||
              project.name.runes.length > maxProjectNameLength ||
              project.systemPrompt.runes.length > maxProjectPromptLength,
        ) ||
        files.any(
          (file) =>
              !_validId.hasMatch(file.id) ||
              (file.projectId != null &&
                  !projectIds.contains(file.projectId)) ||
              !supportsMetadata(file.name, file.size) ||
              _badNameChars.hasMatch(file.name),
        ) ||
        files.fold<int>(0, (bytes, entry) => bytes + entry.size) >
            maxTotalBytes) {
      throw const FormatException();
    }
  }

  Future<void> _writeIndex(
    Directory home,
    List<ChatProject> projects,
    List<WorkspaceFile> files,
    Map<String, Set<String>> pendingDeletions,
  ) async {
    await home.create(recursive: true);
    final contents = jsonEncode({
      'version': 1,
      'projects': [for (final project in projects) project.toJson()],
      'files': [for (final file in files) file.toJson()],
      if (pendingDeletions.isNotEmpty)
        'pendingDeletions': {
          for (final entry in pendingDeletions.entries)
            entry.key: entry.value.toList(),
        },
    });
    final content = await _cipher.encrypt(
      utf8.encode(contents),
      secretKey: await _key(create: !await _index(home).exists()),
      aad: utf8.encode(_indexName),
    );
    final temp = File(_child(home.path, '${_indexName}.${_uuid.v4()}.part'));
    try {
      await temp.writeAsBytes(content.concatenation(), flush: true);
      await temp.rename(_index(home).path);
    } finally {
      if (await temp.exists()) await _deleteFile(temp);
    }
  }

  Future<ChatProject> saveProject({
    String? id,
    required String name,
    String systemPrompt = '',
    GenerationOverrides? overrides,
  }) => _withLock(() async {
    final title = name.replaceAll(RegExp(r'[\r\n\x00-\x1f]+'), ' ').trim();
    final prompt = systemPrompt.trim();
    if (title.isEmpty ||
        title.runes.length > maxProjectNameLength ||
        prompt.runes.length > maxProjectPromptLength) {
      throw const WorkspaceException('名称或项目提示词超出限制');
    }
    final home = await _workspaceDirectory();
    final state = await _readIndex(home);
    if (id != null && state.project(id) == null) {
      throw const WorkspaceException('项目不存在');
    }
    if (id == null && state.projects.length >= maxProjects) {
      throw const WorkspaceException('项目数量已达上限');
    }
    final project = ChatProject(
      id: id ?? _uuid.v4(),
      name: title,
      systemPrompt: prompt,
      overrides:
          overrides ??
          state.project(id)?.overrides ??
          const GenerationOverrides(),
    );
    await _writeIndex(
      home,
      [
        if (id == null) project,
        for (final prior in state.projects)
          if (prior.id == project.id) project else prior,
      ],
      state.files,
      state.pendingDeletions,
    );
    return project;
  });

  Future<void> deleteProject(String id) => _withLock(() async {
    final home = await _workspaceDirectory();
    final state = await _readIndex(home);
    if (state.project(id) == null) return;
    if (state.pendingDeletions.length >= _maxPendingDeletions) {
      throw const WorkspaceException('请先恢复待迁移的项目');
    }
    final revoked = {
      for (final item in state.files)
        if (item.projectId == id) item.id,
    };
    await _writeIndex(
      home,
      state.projects.where((entry) => entry.id != id).toList(),
      state.files.where((entry) => entry.projectId != id).toList(),
      {...state.pendingDeletions, id: revoked},
    );
    for (final fileId in revoked) {
      await _deleteFile(_blob(home, fileId));
    }
  });

  /// Clear receipts only after history has committed the corresponding moves.
  Future<WorkspaceSnapshot> acknowledgeProjectDeletions(Set<String> ids) =>
      _withLock(() async {
        final home = await _workspaceDirectory();
        final state = await _readIndex(home);
        final remaining = Map<String, Set<String>>.of(state.pendingDeletions);
        for (final id in ids) {
          final files = remaining[id];
          if (files == null) continue;
          for (final file in files) {
            final blob = _blob(home, file);
            try {
              await blob.delete();
            } on PathNotFoundException {
              // Already collected by the initial or a previous recovery pass.
            }
          }
          remaining.remove(id);
        }
        if (remaining.length == state.pendingDeletions.length) return state;
        await _writeIndex(home, state.projects, state.files, remaining);
        return WorkspaceSnapshot(
          projects: state.projects,
          files: state.files,
          pendingDeletions: Map.unmodifiable(remaining),
        );
      });

  Future<WorkspaceFile> importFile(PlatformFile source, {String? projectId}) =>
      _withLock(() async {
        if (!isSupported(source)) throw const WorkspaceException('不支持该文件格式或大小');
        final home = await _workspaceDirectory();
        final state = await _readIndex(home);
        if (projectId != null && state.project(projectId) == null) {
          throw const WorkspaceException('项目不存在');
        }
        if (state.files.length >= maxFiles ||
            source.size +
                    state.files.fold<int>(
                      0,
                      (sum, current) => sum + current.size,
                    ) >
                maxTotalBytes) {
          throw const WorkspaceException('资料库容量已达上限');
        }
        final entry = WorkspaceFile(
          id: _uuid.v4(),
          name: _safeName(source.name),
          projectId: projectId,
          size: source.size,
          addedAt: DateTime.now().toUtc(),
        );
        await home.create(recursive: true);
        final temp = File(_child(home.path, '${entry.id}.part'));
        final target = _blob(home, entry.id);
        try {
          final secret = await _key(create: !await _index(home).exists());
          await _writeBlob(source, entry, secret, temp);
          await temp.rename(target.path);
          try {
            await _writeIndex(home, state.projects, [
              entry,
              ...state.files,
            ], state.pendingDeletions);
          } catch (_) {
            await _deleteFile(target);
            rethrow;
          }
        } finally {
          if (await temp.exists()) await _deleteFile(temp);
        }
        return entry;
      });

  Future<String> suggestFileName(String id, {required String? projectId}) =>
      _withLock(() async {
        final home = await _workspaceDirectory();
        final state = await _readIndex(home);
        final entry = state.files
            .where((file) => file.id == id && file.projectId == projectId)
            .firstOrNull;
        if (entry == null) throw const WorkspaceException('资料已移除');
        String? text;
        if (const {'txt', 'md'}.contains(entry.extension)) {
          final secret = await _key(create: false);
          final bytes = BytesBuilder(copy: false);
          await for (final chunk in EncryptedFileBlob(_cipher).read(
            file: _blob(home, id),
            size: entry.size,
            key: secret,
            aad: (index, size) => _aad(entry, index, size),
          )) {
            bytes.add(chunk.take(8192 - bytes.length).toList(growable: false));
            if (bytes.length >= 8192) break;
          }
          text = utf8.decode(bytes.takeBytes(), allowMalformed: true);
        }
        return suggestWorkspaceStem(
          fileName: entry.name,
          addedAt: entry.addedAt,
          plainText: text,
        );
      });

  Future<void> renameFile(
    String id,
    String stem, {
    required String? projectId,
  }) => _withLock(() async {
    final home = await _workspaceDirectory();
    final state = await _readIndex(home);
    final entry = state.files
        .where((file) => file.id == id && file.projectId == projectId)
        .firstOrNull;
    if (entry == null) throw const WorkspaceException('资料已移除');
    if (stem.trim().isEmpty) throw const WorkspaceException('请输入文件名称');
    final name = _safeName('$stem.${entry.extension}');
    if (name == entry.name) return;
    await _writeIndex(home, state.projects, [
      for (final file in state.files)
        if (file.id == id)
          WorkspaceFile(
            id: file.id,
            name: name,
            size: file.size,
            addedAt: file.addedAt,
            projectId: file.projectId,
          )
        else
          file,
    ], state.pendingDeletions);
  });

  Future<void> removeFile(String id, {required String? projectId}) =>
      _withLock(() async {
        final home = await _workspaceDirectory();
        final state = await _readIndex(home);
        final file = state.files.where((entry) => entry.id == id).firstOrNull;
        if (file == null) return;
        // This is the file's owning workspace, not the workspace viewing it.
        if (file.projectId != projectId)
          throw const WorkspaceException('该资料不在当前范围内');
        await _writeIndex(
          home,
          state.projects,
          state.files.where((entry) => entry.id != id).toList(),
          state.pendingDeletions,
        );
        await _deleteFile(_blob(home, id));
      });

  /// Materializes only explicitly selected files visible to this conversation.
  /// Files entered from a picker or the library never upload on their own.
  Future<StagedWorkspaceFiles> stageFiles(
    Iterable<String> ids, {
    required String? projectId,
  }) => _withLock(() async {
    final unique = ids.toSet();
    if (unique.isEmpty) return StagedWorkspaceFiles._(const [], null);
    if (unique.length > maxFilesPerSend) {
      throw const WorkspaceException('每次最多发送 5 个附件');
    }
    final home = await _workspaceDirectory();
    final state = await _readIndex(home);
    if (projectId != null && state.project(projectId) == null) {
      throw const WorkspaceException('项目不存在');
    }
    final scoped = {
      for (final item in state.filesFor(projectId)) item.id: item,
    };
    final selected = [
      for (final id in unique)
        scoped[id] ?? (throw const WorkspaceException('有资料已移除或不在当前范围内')),
    ];
    final secret = await _key(create: false);
    final stageRoot = await _stageDirectory();
    await stageRoot.create(recursive: true);
    await _pruneStage(stageRoot, const Duration(hours: 12));
    final stage = await stageRoot.createTemp('send-');
    try {
      final files = <PlatformFile>[];
      for (final entry in selected) {
        final target = File(
          _child(stage.path, '${entry.id}.${entry.extension}'),
        );
        await _readBlob(_blob(home, entry.id), entry, secret, target);
        files.add(
          PlatformFile(
            path: target.path,
            name: entry.name,
            size: entry.size,
            identifier: entry.id,
          ),
        );
      }
      return StagedWorkspaceFiles._(List.unmodifiable(files), stage);
    } on Object {
      await StagedWorkspaceFiles._(const [], stage).dispose();
      rethrow;
    }
  });

  /// Runs on the app's next open in case it was killed during a send.
  Future<void> purgeStagedFiles({
    Duration maxAge = const Duration(hours: 12),
  }) => _withLock(() async => _pruneStage(await _stageDirectory(), maxAge));

  static Future<void> _pruneStage(Directory parent, Duration maxAge) async {
    try {
      if (!await parent.exists()) return;
      final cutoff = DateTime.now().subtract(maxAge);
      await for (final child in parent.list(followLinks: false)) {
        if (child is Directory &&
            child.path.split(Platform.pathSeparator).last.startsWith('send-') &&
            (await child.stat()).modified.isBefore(cutoff)) {
          await StagedWorkspaceFiles._(const [], child).dispose();
        }
      }
    } on FileSystemException {
      // Cleaning up a previous crash must not prevent the next send.
    }
  }

  static Stream<List<int>> _source(PlatformFile source) {
    if (source.bytes case final bytes?) return Stream.value(bytes);
    if (source.path case final path?) return File(path).openRead();
    if (source.readStream case final stream?) return stream;
    throw const WorkspaceException('无法读取附件');
  }

  static List<int> _aad(WorkspaceFile item, int chunk, int bytes) =>
      utf8.encode(
        'file-v1:${item.id}:${item.projectId ?? ''}:${item.size}:$chunk:$bytes',
      );

  Future<void> _writeBlob(
    PlatformFile source,
    WorkspaceFile item,
    SecretKey key,
    File file,
  ) async {
    try {
      await EncryptedFileBlob(_cipher).write(
        source: _source(source),
        size: item.size,
        key: key,
        file: file,
        aad: (chunk, size) => _aad(item, chunk, size),
      );
    } on FormatException {
      throw const WorkspaceException('文件大小已变化，请重新选择');
    }
  }

  Future<void> _readBlob(
    File file,
    WorkspaceFile item,
    SecretKey key,
    File plain,
  ) async {
    RandomAccessFile? target;
    try {
      target = await plain.open(mode: FileMode.write);
      await for (final bytes in EncryptedFileBlob(_cipher).read(
        file: file,
        size: item.size,
        key: key,
        aad: (chunk, size) => _aad(item, chunk, size),
      )) {
        await target.writeFrom(bytes);
      }
      await target.flush();
    } on Object {
      throw const WorkspaceException('资料缺失或已损坏');
    } finally {
      await target?.close();
    }
  }

  static Future<void> _deleteFile(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // A stale encrypted blob is not presented or referenced by the index.
    }
  }
}

import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:share_plus/share_plus.dart';

import '../services/backup/backup_catalog.dart';
import '../services/backup/backup_repository.dart';
import '../services/backup/glassseek_archive.dart';
import '../storage/storage_profile.dart';
import '../ui/glass_segments.dart';

class BackupSheet extends StatefulWidget {
  const BackupSheet({
    super.key,
    required this.repository,
    required this.prepare,
  });

  final BackupRepository repository;
  final Future<void> Function() prepare;

  @override
  State<BackupSheet> createState() => _BackupSheetState();
}

class _BackupSheetState extends State<BackupSheet> {
  static const _webLimit = 64 * 1024 * 1024;
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  final _sections = BackupSection.values.toSet();
  BackupCancellation? _task;
  BackupStream? _source;
  BackupPreview? _preview;
  String? _verifiedPassword, _status;
  bool _import = false;
  BackupMode _mode = BackupMode.merge;
  BackupConflict _conflict = BackupConflict.keepLocal;

  @override
  void dispose() {
    _task?.cancel();
    _password.dispose();
    _confirmation.dispose();
    _verifiedPassword = null;
    super.dispose();
  }

  Future<void> _run(
    String status,
    Future<void> Function(BackupCancellation) action,
  ) async {
    if (_task != null) return;
    final task = BackupCancellation();
    setState(() {
      _task = task;
      _status = status;
    });
    try {
      await action(task);
    } on BackupCancelled {
      _status = '已取消';
    } on SecretBoxAuthenticationError {
      _status = '口令错误或备份文件已损坏。';
    } on BackupDependencyError {
      _status = '所选对话依赖项目或资料。请同时选择「对话和课堂」与「项目和资料库」，或调整合并方式。';
    } on UnsupportedError {
      _status = '所选数据含本地文件或课堂资料，请在原生应用中恢复。';
    } on FormatException {
      _status = '无法验证备份。请检查文件格式、版本和大小。';
    } on StateError {
      _status = '本地数据已变更或不可用。请重新打开备份页面后再试。';
    } on Object {
      _status = '操作失败，请检查文件和可用存储空间。';
    } finally {
      if (mounted) setState(() => _task = null);
    }
  }

  Future<void> _export() async {
    final password = _password.text;
    if (password.runes.length < 12 || password != _confirmation.text) {
      setState(() => _status = '请输入至少 12 个字符的口令，两次输入须一致。');
      return;
    }
    await _run('正在创建加密备份…', (task) async {
      await widget.prepare();
      final stream = widget.repository.export(password, task);
      final day = DateTime.now().toIso8601String().substring(0, 10);
      final name = 'GlassSeek-$day.glassseek';
      if (kIsWeb) {
        final bytes = await _collect(stream, _webLimit, task);
        task.check();
        await FilePicker.platform.saveFile(
          dialogTitle: '保存加密备份',
          fileName: name,
          bytes: bytes,
        );
      } else {
        final folder = await (await getTemporaryDirectory()).createTemp(
          'glassseek-backup-',
        );
        var delivered = false;
        try {
          final file = File('${folder.path}${Platform.pathSeparator}$name');
          await stream.pipe(file.openWrite());
          task.check();
          if (!mounted) return;
          final box = context.findRenderObject() as RenderBox?;
          final result = await SharePlus.instance.share(
            ShareParams(
              files: [XFile(file.path, mimeType: 'application/octet-stream')],
              sharePositionOrigin: box == null
                  ? null
                  : box.localToGlobal(Offset.zero) & box.size,
            ),
          );
          if (result.status == ShareResultStatus.dismissed) {
            throw const BackupCancelled();
          }
          delivered = true;
        } finally {
          // Share targets may open the file after their chooser closes.
          // Only cancelled or incomplete files are removed synchronously.
          if (!delivered) {
            await folder.delete(recursive: true);
          }
        }
      }
      _password.clear();
      _confirmation.clear();
      _status = '加密备份已准备好。';
    });
  }

  Future<void> _inspect() async {
    final password = _password.text;
    if (password.isEmpty) {
      setState(() => _status = '请输入备份口令。');
      return;
    }
    await _run('正在校验备份和附件…', (task) async {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['glassseek'],
        withData: false,
        withReadStream: true,
      );
      if (picked == null || !mounted) throw const BackupCancelled();
      final file = picked.files.single;
      if (file.size <= 0 ||
          file.size > (kIsWeb ? _webLimit : BackupArchive.maxFileBytes)) {
        throw const FormatException('Backup size');
      }
      final BackupStream source;
      if (kIsWeb) {
        final bytes = await _collect(file.readStream!, _webLimit, task);
        source = () => Stream.value(bytes);
      } else {
        final encrypted = File(file.path!);
        source = encrypted.openRead;
      }
      await widget.prepare();
      final preview = await widget.repository.inspect(source, password, task);
      _source = source;
      _preview = preview;
      _verifiedPassword = password;
      _password.clear();
      _status = '备份校验通过';
    });
  }

  Future<void> _restore() async {
    final source = _source, preview = _preview, password = _verifiedPassword;
    if (source == null ||
        preview == null ||
        password == null ||
        _sections.isEmpty) {
      return;
    }
    if (_mode == BackupMode.replace) {
      final accepted = await prism.showFloatingDialog<bool>(
        context: context,
        child: Builder(
          builder: (context) => Center(
            child: SizedBox(
              width: 340,
              child: prism.LiquidGlass(
                style: prism.LiquidGlassStyle.alert(
                  prism.Theme.of(context).colorScheme,
                ),
                borderRadius: prism.AppRadius.xl,
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '替换所选数据？',
                        style: prism.AppTextStyle.headline.of(context),
                      ),
                      const SizedBox(height: 8),
                      Text(_sections.map((section) => section.label).join('、')),
                      const SizedBox(height: 12),
                      Wrap(
                        children: [
                          prism.TextButton(
                            onPressed: () => Navigator.pop(context, false),
                            child: const Text('取消'),
                          ),
                          prism.FilledButton(
                            onPressed: () => Navigator.pop(context, true),
                            child: const Text('确认替换'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      if (accepted != true || !mounted) return;
    }
    await _run('正在恢复所选数据…', (task) async {
      final result = await widget.repository.restore(
        source,
        password,
        preview,
        (sections: Set.of(_sections), mode: _mode, conflict: _conflict),
        task,
      );
      _verifiedPassword = null;
      if (mounted) Navigator.pop<StorageProfile>(context, result);
    });
  }

  static Future<Uint8List> _collect(
    Stream<List<int>> stream,
    int limit,
    BackupCancellation task,
  ) async {
    final buffer = BytesBuilder(copy: false);
    await for (final bytes in stream) {
      task.check();
      if (bytes.length > limit - buffer.length) {
        throw const FormatException('Backup exceeds browser size limit');
      }
      buffer.add(bytes);
    }
    return buffer.takeBytes();
  }

  Widget _field(String label, TextEditingController controller) =>
      prism.TextField(
        controller: controller,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        decoration: prism.InputDecoration(
          hintText: label,
          border: prism.AppShape.input,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final busy = _task != null, preview = _preview;
    final catalog = preview?.catalog;
    return PopScope<StorageProfile>(
      canPop: !busy,
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('加密备份', style: prism.AppTextStyle.headline.of(context)),
              const SizedBox(height: 12),
              GlassChoices<bool>(
                choices: const [(false, '创建备份'), (true, '恢复备份')],
                value: _import,
                onChanged: (item) {
                  if (busy) return;
                  setState(() {
                    _import = item;
                    _preview = null;
                    _source = null;
                    _verifiedPassword = null;
                    _status = null;
                    _password.clear();
                    _confirmation.clear();
                  });
                },
              ),
              const SizedBox(height: 12),
              if (!busy && catalog == null) ...[
                Text(
                  _import
                      ? '输入口令后选择 .glassseek 文件。校验完成后可选择要恢复的数据。'
                      : '请妥善保存备份文件和口令。连接凭据需要在新设备上重新设置。',
                ),
                const SizedBox(height: 10),
                _field(_import ? '备份口令' : '备份口令（至少 12 个字符）', _password),
                if (!_import) ...[
                  const SizedBox(height: 8),
                  _field('再次输入备份口令', _confirmation),
                ],
              ],
              if (catalog != null) ...[
                Text(
                  '${catalog.sessions.length} 个对话 · ${catalog.rooms.length} 个课堂 · '
                  '${catalog.workspace.projects.length} 个项目 · ${catalog.assetSizes.length} 个文件',
                ),
                Text(
                  '${catalog.knowledge.length} 条知识收藏 · ${catalog.usage.requests} 条用量记录',
                ),
                if (preview!.conflicts > 0)
                  Text('${preview.conflicts} 条同标识记录有差异'),
                const SizedBox(height: 8),
                for (final section in BackupSection.values)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(section.label),
                      prism.Switch(
                        semanticLabel: section.label,
                        value: _sections.contains(section),
                        onChanged: (enabled) {
                          if (busy) return;
                          setState(
                            () => enabled
                                ? _sections.add(section)
                                : _sections.remove(section),
                          );
                        },
                      ),
                    ],
                  ),
                GlassChoices<BackupMode>(
                  choices: const [
                    (BackupMode.merge, '增量合并'),
                    (BackupMode.replace, '替换所选数据'),
                  ],
                  value: _mode,
                  onChanged: (mode) {
                    if (!busy) setState(() => _mode = mode);
                  },
                ),
                if (_mode == BackupMode.merge) ...[
                  const SizedBox(height: 8),
                  const Text('同标识内容不同时'),
                  GlassChoices<BackupConflict>(
                    choices: const [
                      (BackupConflict.keepLocal, '保留本机'),
                      (BackupConflict.useBackup, '采用备份'),
                    ],
                    value: _conflict,
                    onChanged: (mode) {
                      if (!busy) setState(() => _conflict = mode);
                    },
                  ),
                ],
              ],
              if (_status case final status?) ...[
                const SizedBox(height: 12),
                Semantics(liveRegion: true, child: Text(status)),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  if (busy)
                    prism.TextButton(
                      onPressed: _task!.cancel,
                      child: const Text('取消操作'),
                    )
                  else if (catalog != null)
                    prism.FilledButton(
                      onPressed: _sections.isEmpty ? null : _restore,
                      child: const Text('恢复所选数据'),
                    )
                  else
                    prism.FilledButton(
                      onPressed: _import ? _inspect : _export,
                      child: Text(_import ? '选择并校验备份' : '创建加密备份'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

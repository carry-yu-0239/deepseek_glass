import 'dart:ui' as ui;
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import '../ui/prism_motion.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import '../api/deepseek_client.dart';

class SettingsSheet extends StatefulWidget {
  const SettingsSheet({super.key, required this.initialKey, required this.onSave, required this.onClear});
  final String initialKey;
  final Future<void> Function(String key) onSave;
  final Future<void> Function() onClear;
  @override State<SettingsSheet> createState() => _SettingsSheetState();
}
class _SettingsSheetState extends State<SettingsSheet> {
  late final TextEditingController _controller = TextEditingController(text: widget.initialKey);
  bool _obscure = true;
  bool _checking = false;
  String? _message;
  @override void dispose() { _controller.dispose(); super.dispose(); }

  Future<void> _save() async {
    final key = _controller.text.trim();
    if (key.isEmpty) { setState(() => _message = '请先输入 API Key'); return; }
    setState(() { _checking = true; _message = null; });
    try {
      final client = DeepSeekClient();
      try { await client.verifyKey(key); } finally { client.close(); }
      await widget.onSave(key);
      if (mounted) Navigator.pop(context);
    } catch (e) { if (mounted) setState(() => _message = e.toString()); }
    finally { if (mounted) setState(() => _checking = false); }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(22, 6, 22, 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (prism.ScaffoldSurface.of(context).hasDragHandle)
            const Center(child: prism.SheetDragHandle()),
          Row(children: [
            Expanded(child: Text('连接 DeepSeek', style: prism.AppTextStyle.title2.of(context, emphasized: true))),
            prism.IconButton(
              tooltip: '关闭',
              icon: const GlyphIcon(Glyphs.close),
              onPressed: _checking ? null : () => Navigator.pop(context),
            ),
          ]),
          const SizedBox(height: 6),
          Text('使用自己的 API Key。密钥通过系统安全存储保存在本机。', style: prism.AppTextStyle.footnote.of(context).copyWith(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 20),
          Text('DeepSeek API Key', style: prism.AppTextStyle.subheadline.of(context, emphasized: true)),
          const SizedBox(height: 6),
          prism.TextField(
            key: const ValueKey('api-key'),
            controller: _controller,
            obscureText: _obscure,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            decoration: prism.InputDecoration(
              hintText: 'sk-…',
              suffixIcon: prism.IconButton(
                key: const ValueKey('reveal-key'),
                tooltip: _obscure ? '显示密码' : '隐藏密码',
                onPressed: () => setState(() => _obscure = !_obscure),
                icon: GlyphIcon(_obscure ? Glyphs.eye : Glyphs.eyeOff),
              ),
              border: prism.AppShape.input,
            ),
          ),
          prism.AnimatedEntries(children: [
            if (_message != null)
              Padding(
                key: const ValueKey('settings-error'),
                padding: const EdgeInsets.only(top: 8),
                child: Text(_message!, style: prism.AppTextStyle.footnote.of(context).copyWith(color: scheme.error)),
              ),
          ]),
          const SizedBox(height: 18),
          SizedBox(width: double.infinity, child: ElasticControl(
            enabled: !_checking,
            child: prism.FilledButton(
              onPressed: _checking ? null : _save,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (_checking) ...[
                  prism.ActivityIndicator(size: 18, color: scheme.onPrimary, semanticLabel: '正在验证密钥'),
                  const SizedBox(width: 8),
                ],
                Text(_checking ? '保存中…' : '保存并开始使用'),
              ]),
            ),
          )),
          if (widget.initialKey.isNotEmpty)
            Center(child: prism.TextButton(onPressed: _checking ? null : () async {
              await widget.onClear();
              if (context.mounted) Navigator.pop(context);
            }, child: const Text('清除本机密钥'))),
          const SizedBox(height: 8),
          Center(child: Text('API Key 在设备本地保存，直接发送至 api.deepseek.com。', textAlign: TextAlign.center, style: prism.AppTextStyle.caption2.of(context).copyWith(color: scheme.onSurfaceVariant))),
          const SizedBox(height: 8),
          Text('玻璃渲染：Ultra · ${ui.ImageFilter.isShaderFilterSupported ? '支持着色器滤镜' : '设备未报告着色器滤镜支持'}', style: prism.AppTextStyle.caption2.of(context).copyWith(color: scheme.onSurfaceVariant)),
        ],
      ),
    );
  }
}

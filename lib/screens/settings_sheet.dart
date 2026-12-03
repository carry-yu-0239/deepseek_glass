import 'dart:ui' as ui;
import 'package:flutter/material.dart';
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

  @override Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return Padding(padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Container(padding: const EdgeInsets.fromLTRB(22, 12, 22, 28),
        decoration: BoxDecoration(color: scheme.surface.withValues(alpha: .96), borderRadius: const BorderRadius.vertical(top: Radius.circular(30))),
        child: SafeArea(top: false, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Center(child: Container(width: 38, height: 4, decoration: BoxDecoration(color: scheme.outlineVariant, borderRadius: BorderRadius.circular(9)))),
          const SizedBox(height: 22),
          Text('连接 DeepSeek', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: scheme.onSurface)),
          const SizedBox(height: 6),
          Text('使用自己的 API Key。密钥通过系统安全存储保存在本机。', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant, height: 1.5)),
          const SizedBox(height: 20),
          TextField(controller: _controller, obscureText: _obscure, autocorrect: false,
            decoration: InputDecoration(labelText: 'DeepSeek API Key', hintText: 'sk-…', suffixIcon: IconButton(
              onPressed: () => setState(() => _obscure = !_obscure), icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined)),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)))),
          if (_message != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_message!, style: const TextStyle(color: Colors.redAccent, fontSize: 12))),
          const SizedBox(height: 18),
          SizedBox(width: double.infinity, height: 49, child: FilledButton(onPressed: _checking ? null : _save,
            child: Text(_checking ? '保存中…' : '保存并开始使用'))),
          if (widget.initialKey.isNotEmpty) Center(child: TextButton(onPressed: _checking ? null : () async { await widget.onClear(); if (context.mounted) Navigator.pop(context); }, child: const Text('清除本机密钥'))),
          const SizedBox(height: 8),
          Center(child: Text('API Key 在设备本地保存，直接发送至 api.deepseek.com。', textAlign: TextAlign.center, style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant))),
          const SizedBox(height: 8),
          Text('玻璃渲染：Ultra · ${ui.ImageFilter.isShaderFilterSupported ? '支持着色器滤镜' : '设备未报告着色器滤镜支持'}', style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant)),
        ]))),
      ),
    );
  }
}

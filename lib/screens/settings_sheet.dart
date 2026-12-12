import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../api/deepseek_client.dart';
import '../models/generation_settings.dart';
import '../ui/adaptive_pair.dart';
import '../ui/glass_controls.dart';
import '../ui/glass_segments.dart';
import '../ui/glass_chip.dart';
import '../ui/prism_motion.dart';

class SettingsSheet extends StatefulWidget {
  const SettingsSheet({
    super.key,
    required this.initialKey,
    required this.initial,
    required this.onSave,
    this.hasDocument = false,
    this.inline = false,
    this.onAppearance,
    this.onUsage,
  });
  final String initialKey;
  final bool hasDocument, inline;
  final VoidCallback? onAppearance, onUsage;
  final GenerationSettings initial;
  final Future<void> Function(String key, GenerationSettings settings) onSave;
  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsEditSnapshot {
  _SettingsEditSnapshot(String key, String tokens, this.settings)
    : key = key.trim(),
      tokens = int.tryParse(tokens)?.toString() ?? tokens;

  factory _SettingsEditSnapshot.saved(
    String key,
    GenerationSettings settings,
  ) => _SettingsEditSnapshot(
    key,
    settings.maxTokens?.toString() ?? '',
    settings,
  );

  final String key, tokens;
  final GenerationSettings settings;

  bool sameAs(_SettingsEditSnapshot other) =>
      key == other.key &&
      tokens == other.tokens &&
      mapEquals(_controls(settings), _controls(other.settings));

  // These two defaults are controlled by the composer, not the settings editor.
  static Map<String, dynamic> _controls(GenerationSettings settings) =>
      settings.toJson()
        ..remove('thinking')
        ..remove('search')
        ..remove('maxTokens');
}

class _SettingsSheetState extends State<SettingsSheet> {
  late final _key = TextEditingController(text: widget.initialKey);
  late final _tokens = TextEditingController(
    text: widget.initial.maxTokens?.toString(),
  );
  late final _system = TextEditingController(text: widget.initial.system);
  late var _draft = widget.initial;
  late var _persisted = _SettingsEditSnapshot.saved(
    widget.initialKey,
    widget.initial,
  );
  var _obscure = true;
  var _busy = false, _syncing = false, _confirming = false;
  var _didSave = false;
  String? _error;

  _SettingsEditSnapshot get _edited => _SettingsEditSnapshot(
    _key.text,
    _tokens.text,
    GenerationSettings.fromJson({..._draft.toJson(), 'system': _system.text}),
  );
  bool get _isDirty => !_edited.sameAs(_persisted);
  (String, String, String) get _rawFields =>
      (_key.text, _tokens.text, _system.text);
  late var _observedFields = _rawFields;

  @override
  void initState() {
    super.initState();
    _observedFields = _rawFields;
    for (final controller in [_key, _tokens, _system]) {
      controller.addListener(_editedField);
    }
  }

  void _editedField() {
    final updated = _rawFields;
    if (updated == _observedFields) return;
    _observedFields = updated;
    if (!_syncing && mounted) setState(() => _error = null);
  }

  @override
  void didUpdateWidget(SettingsSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = _SettingsEditSnapshot.saved(
      oldWidget.initialKey,
      oldWidget.initial,
    );
    final next = _SettingsEditSnapshot.saved(widget.initialKey, widget.initial);
    if (old.sameAs(next) || _persisted.sameAs(next)) return;
    final preserveEdits = _isDirty || _busy;
    _persisted = next;
    if (!preserveEdits) {
      _syncing = true;
      _key.text = next.key;
      _tokens.text = next.tokens;
      _system.text = next.settings.system;
      _draft = next.settings;
      _syncing = false;
      _error = null;
      _didSave = false;
    }
  }

  void _change(String field, Object? value) => setState(() {
    _draft = GenerationSettings.fromJson({..._draft.toJson(), field: value});
    _error = null;
  });

  Future<void> _setRemotePredictions(bool enable) async {
    if (_busy || _confirming) return;
    if (enable) {
      _confirming = true;
      try {
        final accepted = await prism.showFloatingDialog<bool>(
          context: context,
          child: Builder(
            builder: (context) {
              final scheme = prism.Theme.of(context).colorScheme;
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: SizedBox(
                    width: 340,
                    child: prism.LiquidGlass(
                      style: prism.LiquidGlassStyle.alert(scheme),
                      borderRadius: prism.AppRadius.xl,
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '启用远程提示词预测？',
                              style: prism.AppTextStyle.headline.of(context),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '预测会将部分未发送草稿和最近一轮对话发给 DeepSeek，可能产生 API 用量。',
                              style: prism.AppTextStyle.body.of(context),
                            ),
                            const SizedBox(height: 12),
                            Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: [
                                  ElasticControl(
                                    child: prism.TextButton(
                                      onPressed: () =>
                                          Navigator.pop(context, false),
                                      child: const Text('取消'),
                                    ),
                                  ),
                                  ElasticControl(
                                    child: prism.FilledButton(
                                      onPressed: () =>
                                          Navigator.pop(context, true),
                                      child: const Text('启用预测'),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        );
        if (accepted != true || !mounted) return;
      } finally {
        _confirming = false;
      }
    }
    if (!mounted) return;
    setState(() {
      _draft = GenerationSettings.fromJson({
        ..._draft.toJson(),
        'predictions': enable,
        'predictionDisclosure': enable
            ? GenerationSettings.currentPredictionDisclosure
            : 0,
      });
      _error = null;
    });
  }

  Future<void> _save() async {
    if (_busy || !_isDirty) return;
    final edited = _edited;
    final tokens = int.tryParse(edited.tokens);
    if (edited.tokens.isNotEmpty &&
        (tokens == null || tokens < 1 || tokens > 384000)) {
      setState(() => _error = '输出上限须在 1 至 384,000 之间');
      return;
    }
    final next = GenerationSettings.fromJson({
      ...edited.settings.toJson(),
      'maxTokens': tokens,
      'thinking': true,
      'search': true,
    });
    final verify = edited.key.isNotEmpty && edited.key != _persisted.key;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (verify) {
        final client = DeepSeekClient();
        try {
          await client.verifyKey(edited.key);
        } finally {
          client.close();
        }
      }
      await widget.onSave(edited.key, next);
      if (!mounted) return;
      setState(() {
        _persisted = _SettingsEditSnapshot.saved(edited.key, next);
        _didSave = true;
      });
      if (!_isDirty) {
        if (widget.inline) {
          FocusManager.instance.primaryFocus?.unfocus();
        } else {
          Navigator.pop(context);
        }
      }
    } catch (_) {
      if (mounted) setState(() => _error = '保存失败，请检查密钥和网络后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _requestClose() async {
    if (!mounted || _busy || _confirming) return;
    if (!_isDirty) {
      Navigator.pop(context);
      return;
    }
    _confirming = true;
    try {
      final discard = await prism.showFloatingDialog<bool>(
        context: context,
        child: Builder(
          builder: (context) {
            final scheme = prism.Theme.of(context).colorScheme;
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: SizedBox(
                  width: 340,
                  child: prism.LiquidGlass(
                    style: prism.LiquidGlassStyle.alert(scheme),
                    borderRadius: prism.AppRadius.xl,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            '放弃未保存的设置？',
                            style: prism.AppTextStyle.headline.of(context),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            alignment: WrapAlignment.end,
                            spacing: 6,
                            children: [
                              ElasticControl(
                                child: prism.TextButton(
                                  onPressed: () =>
                                      Navigator.pop(context, false),
                                  child: const Text('继续编辑'),
                                ),
                              ),
                              ElasticControl(
                                child: prism.FilledButton(
                                  onPressed: () => Navigator.pop(context, true),
                                  child: const Text('放弃更改'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
      if (mounted && discard == true) Navigator.pop(context);
    } finally {
      _confirming = false;
    }
  }

  void _reset() {
    setState(() {
      _syncing = true;
      _draft = const GenerationSettings();
      _tokens.clear();
      _system.clear();
      _syncing = false;
      _error = null;
    });
  }

  @override
  void dispose() {
    _key.dispose();
    _tokens.dispose();
    _system.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final style = prism.LiquidGlassStyle.menu(scheme);
    final available = DeepSeekClient.supportedSampling(
      settings: _draft,
      thinking: true,
      hasDocument: widget.hasDocument,
    );
    final canTemperature = available.contains(SamplingMode.temperature);
    final canTopP = available.contains(SamplingMode.topP);
    final sampling =
        (canTemperature && _draft.sampling == SamplingMode.temperature) ||
            (canTopP && _draft.sampling == SamplingMode.topP)
        ? _draft.sampling
        : SamplingMode.automatic;
    final surface = Column(
      mainAxisSize: widget.inline ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (!widget.inline && prism.ScaffoldSurface.of(context).hasDragHandle)
          const Center(child: prism.SheetDragHandle()),
        if (!widget.inline)
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 4, 12, 2),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '设置',
                    style: prism.AppTextStyle.title2.of(
                      context,
                      emphasized: true,
                    ),
                  ),
                ),
                GlassIconAction(
                  tooltip: '关闭',
                  icon: const GlyphIcon(Glyphs.close),
                  onPressed: _busy ? null : _requestClose,
                  size: prism.TonalButtonSize.section,
                ),
              ],
            ),
          ),
        Flexible(
          child: CustomScrollView(
            key: const ValueKey('settings-scroll'),
            shrinkWrap: !widget.inline,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              PinnedHeaderSliver(child: _actionBar(context)),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                sliver: SliverToBoxAdapter(
                  child: AbsorbPointer(
                    absorbing: _busy,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _group(context, style, '连接', [
                          _label(context, 'DeepSeek API Key'),
                          prism.TextField(
                            key: const ValueKey('api-key'),
                            controller: _key,
                            obscureText: _obscure,
                            autocorrect: false,
                            enableSuggestions: false,
                            enableIMEPersonalizedLearning: false,
                            decoration: prism.InputDecoration(
                              hintText: 'sk-…',
                              border: prism.AppShape.input,
                              suffixIcon: GlassIconAction(
                                buttonKey: const ValueKey('reveal-key'),
                                size: prism.TonalButtonSize.section,
                                tooltip: _obscure ? '显示密码' : '隐藏密码',
                                onPressed: () =>
                                    setState(() => _obscure = !_obscure),
                                icon: GlyphIcon(
                                  _obscure ? Glyphs.eye : Glyphs.eyeOff,
                                ),
                              ),
                            ),
                          ),
                        ]),
                        const SizedBox(height: 12),
                        _group(context, style, '生成', [
                          AdaptivePair(
                            first: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _label(context, '模型'),
                                GlassChoices<String>(
                                  choices: const [
                                    ('deepseek-flash', 'Flash'),
                                    ('deepseek-v4-pro', 'V4 Pro'),
                                  ],
                                  value: _draft.model,
                                  onChanged: (value) => _change('model', value),
                                ),
                              ],
                            ),
                            second: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _label(context, '推理强度'),
                                GlassChoices<String>(
                                  choices: const [
                                    ('low', '低'),
                                    ('high', '高'),
                                    ('max', '最高'),
                                  ],
                                  value: _draft.effort,
                                  onChanged: (value) =>
                                      _change('effort', value),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          _label(context, '输出上限（Token）'),
                          prism.TextField(
                            key: const ValueKey('max-tokens'),
                            controller: _tokens,
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                              LengthLimitingTextInputFormatter(6),
                            ],
                            decoration: const prism.InputDecoration(
                              hintText: '自动',
                              border: prism.AppShape.input,
                            ),
                          ),
                          if (!canTemperature && !canTopP)
                            Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      '采样',
                                      style: prism.AppTextStyle.footnote.of(
                                        context,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      '自动',
                                      style: prism.AppTextStyle.footnote
                                          .of(context)
                                          .copyWith(
                                            color: scheme.onSurfaceVariant,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          if (canTemperature || canTopP) ...[
                            const SizedBox(height: 12),
                            _label(context, '采样'),
                            GlassChoices<SamplingMode>(
                              choices: [
                                (SamplingMode.automatic, '自动'),
                                if (canTemperature)
                                  (SamplingMode.temperature, '温度'),
                                if (canTopP) (SamplingMode.topP, 'Top P'),
                              ],
                              value: sampling,
                              onChanged: (value) =>
                                  _change('sampling', value.name),
                            ),
                            if (sampling == SamplingMode.temperature)
                              prism.Slider(
                                value: _draft.temperature,
                                min: 0,
                                max: 2,
                                divisions: 20,
                                label: _draft.temperature.toStringAsFixed(1),
                                onChanged: (value) =>
                                    _change('temperature', value),
                              ),
                            if (sampling == SamplingMode.topP)
                              prism.Slider(
                                value: _draft.topP.clamp(.95, 1).toDouble(),
                                min: .95,
                                divisions: 5,
                                label: _draft.topP
                                    .clamp(.95, 1)
                                    .toStringAsFixed(2),
                                onChanged: (value) => _change('topP', value),
                              ),
                          ],
                          const SizedBox(height: 12),
                          _label(context, '系统指令'),
                          prism.TextField(
                            key: const ValueKey('system-instruction'),
                            controller: _system,
                            minLines: 2,
                            maxLines: 5,
                            decoration: const prism.InputDecoration(
                              hintText: '未设置',
                              border: prism.AppShape.input,
                            ),
                          ),
                        ]),
                        const SizedBox(height: 12),
                        _group(context, style, '工具', [
                          _toggle(
                            context,
                            '阅读链接',
                            _draft.readLinks,
                            (value) => _change('readLinks', value),
                          ),
                          _toggle(
                            context,
                            '提示词预测',
                            _draft.remotePredictionsEnabled,
                            _setRemotePredictions,
                          ),
                        ]),
                        const SizedBox(height: 10),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: GlassChip(
                            label: '恢复默认参数',
                            onTap: _reset,
                            glass: prism.LiquidGlassStyle.pill(scheme),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if ((_error ??
                (_busy
                    ? null
                    : _isDirty
                    ? '未保存'
                    : _didSave
                    ? '已保存'
                    : null))
            case final message?)
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
            child: Text(
              message,
              style: prism.AppTextStyle.footnote
                  .of(context)
                  .copyWith(
                    color: _error == null
                        ? scheme.onSurfaceVariant
                        : scheme.error,
                  ),
            ),
          ),
      ],
    );
    return widget.inline
        ? surface
        : PopScope(
            canPop: !_busy && !_isDirty,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) _requestClose();
            },
            child: surface,
          );
  }

  void _openShortcut(VoidCallback open) {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    open();
  }

  Widget _actionBar(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: prism.LiquidGlass(
          key: const ValueKey('settings-actions'),
          style: prism.LiquidGlassStyle.menu(scheme),
          borderRadius: prism.AppRadius.lg,
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 3,
                runSpacing: 3,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (widget.onAppearance case final open?)
                    ElasticControl(
                      enabled: !_busy,
                      child: prism.TextButton(
                        key: const ValueKey('settings-appearance'),
                        onPressed: _busy ? null : () => _openShortcut(open),
                        child: const Text('外观'),
                      ),
                    ),
                  if (widget.onUsage case final open?)
                    ElasticControl(
                      enabled: !_busy,
                      child: prism.TextButton(
                        key: const ValueKey('settings-usage'),
                        onPressed: _busy ? null : () => _openShortcut(open),
                        child: const Text('余额与用量'),
                      ),
                    ),
                  ElasticControl(
                    enabled: !_busy && _isDirty,
                    child: prism.FilledButton(
                      key: const ValueKey('settings-save'),
                      onPressed: _busy || !_isDirty ? null : _save,
                      child: Text(_busy ? '保存中…' : '保存'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _label(BuildContext context, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(value, style: prism.AppTextStyle.footnote.of(context)),
  );

  Widget _group(
    BuildContext context,
    prism.LiquidGlassStyle style,
    String title,
    List<Widget> items,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
        child: Semantics(
          header: true,
          child: Text(
            title,
            style: prism.AppTextStyle.headline.of(context, emphasized: true),
          ),
        ),
      ),
      prism.LiquidGlass(
        style: style,
        borderRadius: prism.AppRadius.xl,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: items,
          ),
        ),
      ),
    ],
  );

  Widget _toggle(
    BuildContext context,
    String title,
    bool value,
    ValueChanged<bool> onChanged,
  ) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        Expanded(
          child: Text(title, style: prism.AppTextStyle.body.of(context)),
        ),
        const SizedBox(width: 6),
        prism.Switch(semanticLabel: title, value: value, onChanged: onChanged),
      ],
    ),
  );
}

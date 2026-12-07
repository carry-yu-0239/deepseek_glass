import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../api/deepseek_client.dart';
import '../models/usage.dart';
import '../models/usage_budget.dart';
import '../ui/glass_controls.dart';
import '../ui/prism_motion.dart';

Future<void> showUsageSheet(
  BuildContext context, {
  required String apiKey,
  required Iterable<DeepSeekUsage> records,
  DeepSeekClient Function()? clientFactory,
  double? dailyBudget,
  Future<void> Function(double?)? onBudget,
}) => prism.showFormSheet<void>(
  context: context,
  builder: (_) => UsageSheet(
    apiKey: apiKey,
    usage: DeepSeekUsage(records.expand((item) => item.records)),
    clientFactory: clientFactory,
    dailyBudget: dailyBudget,
    onBudget: onBudget,
  ),
);

class UsageSheet extends StatefulWidget {
  const UsageSheet({
    super.key,
    required this.apiKey,
    required this.usage,
    this.clientFactory,
    this.dailyBudget,
    this.onBudget,
  });

  final String apiKey;
  final DeepSeekUsage usage;
  final DeepSeekClient Function()? clientFactory;
  final double? dailyBudget;
  final Future<void> Function(double?)? onBudget;

  @override
  State<UsageSheet> createState() => _UsageSheetState();
}

class _UsageSheetState extends State<UsageSheet> {
  DeepSeekClient? _client;
  DeepSeekBalance? _balance;
  String? _balanceError;
  var _loading = false;
  late double? _dailyBudget = widget.dailyBudget;
  late final _limit = TextEditingController(
    text: _dailyBudget?.toStringAsFixed(2) ?? '',
  );
  bool _savingBudget = false;
  String? _budgetError;

  Future<void> _saveBudget() async {
    final save = widget.onBudget;
    if (save == null || _savingBudget) return;
    final input = _limit.text.trim();
    final next = input.isEmpty ? null : double.tryParse(input);
    if (input.isNotEmpty &&
        (next == null || !next.isFinite || next <= 0 || next > 100000)) {
      setState(() => _budgetError = '请输入大于 0 的金额');
      return;
    }
    setState(() {
      _savingBudget = true;
      _budgetError = null;
    });
    try {
      await save(next);
      if (mounted) setState(() => _dailyBudget = next);
    } catch (_) {
      if (mounted) setState(() => _budgetError = '无法保存提醒');
    } finally {
      if (mounted) setState(() => _savingBudget = false);
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.apiKey.trim().isNotEmpty) _refresh();
  }

  Future<void> _refresh() async {
    if (_loading || widget.apiKey.trim().isEmpty) return;
    final client = (widget.clientFactory ?? DeepSeekClient.new)();
    _client = client;
    setState(() {
      _loading = true;
      _balanceError = null;
    });
    try {
      final balance = await client.fetchBalance(widget.apiKey.trim());
      if (mounted) setState(() => _balance = balance);
    } catch (error) {
      if (mounted) {
        setState(() {
          _balanceError = error is DeepSeekFailure ? error.message : '余额查询失败';
        });
      }
    } finally {
      if (identical(_client, client)) {
        _client = null;
        client.close();
      }
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _client?.close();
    _client = null;
    _limit.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final usage = widget.usage;
    final budget = DailyUsageBudget.evaluate(
      usage,
      _dailyBudget,
      day: DateTime.now(),
    );
    final theme = prism.Theme.of(context).colorScheme;
    final style = prism.LiquidGlassStyle.menu(theme);
    final titleStyle = prism.AppTextStyle.title2.of(context, emphasized: true);
    final error = _balanceError;
    final canRefresh = !_loading && widget.apiKey.trim().isNotEmpty;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (prism.ScaffoldSurface.of(context).hasDragHandle)
          const prism.SheetDragHandle(),
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 6, 12, 8),
          child: Row(
            children: [
              Expanded(child: Text('用量与余额', style: titleStyle)),
              GlassIconAction(
                tooltip: '关闭',
                icon: const GlyphIcon(Glyphs.close),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
            child: Column(
              children: [
                _group(
                  context,
                  style,
                  headline: 'API 余额',
                  action: ElasticControl(
                    enabled: canRefresh,
                    child: prism.TextButton(
                      onPressed: canRefresh ? _refresh : null,
                      child: const Text('刷新'),
                    ),
                  ),
                  children: [
                    if (widget.apiKey.trim().isEmpty) const Text('未设置 API Key'),
                    if (_loading)
                      const SizedBox(
                        height: 30,
                        child: Center(child: prism.ActivityIndicator()),
                      ),
                    if (error != null)
                      Text(error, style: TextStyle(color: theme.error)),
                    if (_balance case final balance?) ...[
                      if (balance.currencies.isEmpty && !_loading)
                        const Text('暂无余额数据'),
                      for (final currency in balance.currencies) ...[
                        _line(
                          context,
                          '可用余额 · ${currency.code}',
                          currency.total,
                          prominent: true,
                        ),
                        _line(context, '赠金', currency.granted),
                        _line(context, '充值余额', currency.toppedUp),
                      ],
                      if (!balance.available) const Text('余额不可用于 API 调用'),
                    ],
                  ],
                ),
                const SizedBox(height: 12),
                if (widget.onBudget != null) ...[
                  _group(
                    context,
                    style,
                    headline: '每日用量提醒',
                    action: ElasticControl(
                      child: prism.TextButton(
                        key: const ValueKey('save-usage-budget'),
                        onPressed: _savingBudget ? null : _saveBudget,
                        child: const Text('保存'),
                      ),
                    ),
                    children: [
                      prism.TextField(
                        key: const ValueKey('daily-usage-limit'),
                        controller: _limit,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const prism.InputDecoration(
                          hintText: '人民币（元），留空关闭',
                        ),
                      ),
                      if (_budgetError case final error?)
                        Text(error, style: TextStyle(color: theme.error)),
                      if (_dailyBudget case final limit?)
                        _line(context, '提醒金额', '¥${limit.toStringAsFixed(2)}'),
                      if (budget.cost case final cost?)
                        _line(context, '今日已知 Token 费用', _displayCost(cost))
                      else
                        const Text('今日暂无可估费用'),
                      if (budget.unknownRequests > 0)
                        _line(
                          context,
                          '价格或用量不完整',
                          '${budget.unknownRequests} 次',
                        ),
                      if (budget.state == BudgetState.reached)
                        Text('今日已达到提醒金额', style: TextStyle(color: theme.error))
                      else if (budget.state == BudgetState.possiblyReached)
                        const Text('今日费用可能达到提醒金额'),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
                _group(
                  context,
                  style,
                  headline: '已记录用量',
                  children: [
                    if (usage.requests == 0)
                      const Text('暂无用量记录')
                    else ...[
                      _line(context, '请求', _groupDigits(usage.requests)),
                      for (final purpose in DeepSeekUsagePurpose.values)
                        if (usage.forPurpose(purpose) case final category
                            when category.requests > 0)
                          _line(
                            context,
                            purpose.label,
                            [
                              '${_groupDigits(category.requests)} 次',
                              if (category.unmeasured < category.requests)
                                '${_groupDigits(category.total)} Token',
                              if (category.unmeasured > 0)
                                '${category.unmeasured} 次用量未知',
                            ].join(' · '),
                          ),
                      if (usage.unmeasured > 0)
                        _line(context, '未回传用量', _groupDigits(usage.unmeasured)),
                      if (usage.unmeasured < usage.requests)
                        _line(
                          context,
                          usage.unmeasured > 0 ? '已回传 Token' : '总 Token',
                          _groupDigits(usage.total),
                          prominent: true,
                        ),
                      if (usage.unmeasured < usage.requests) ...[
                        _line(context, '输入', _groupDigits(usage.input)),
                        _line(
                          context,
                          usage.records.any((item) => !item.priceBreakdownKnown)
                              ? '命中缓存 · 已回传'
                              : '命中缓存',
                          _groupDigits(usage.cachedInput),
                        ),
                        _line(context, '输出', _groupDigits(usage.output)),
                      ],
                      if (usage.thought > 0)
                        _line(context, '其中：思考', _groupDigits(usage.thought)),
                      if (usage.searches > 0)
                        _line(context, '联网搜索', _groupDigits(usage.searches)),
                      if (usage.fetches > 0)
                        _line(context, '网页抓取', _groupDigits(usage.fetches)),
                      if (usage.incomplete > 0)
                        _line(
                          context,
                          '未回传完整用量',
                          _groupDigits(usage.incomplete),
                        ),
                      _line(
                        context,
                        usage.unmeasured > 0 ? '已回传费用估算' : 'Token 费用估算',
                        _displayCost(usage.measuredOnly.cost),
                        prominent: true,
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

Widget _group(
  BuildContext context,
  prism.LiquidGlassStyle style, {
  required String headline,
  required List<Widget> children,
  Widget? action,
}) => prism.LiquidGlass(
  style: style,
  borderRadius: prism.AppRadius.xl,
  child: Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                headline,
                style: prism.AppTextStyle.headline.of(
                  context,
                  emphasized: true,
                ),
              ),
            ),
            if (action != null) action,
          ],
        ),
        const SizedBox(height: 6),
        ...children,
      ],
    ),
  ),
);

Widget _line(
  BuildContext context,
  String label,
  String value, {
  bool prominent = false,
}) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 4),
  child: Row(
    children: [
      Expanded(
        child: Text(label, style: prism.AppTextStyle.footnote.of(context)),
      ),
      const SizedBox(width: 10),
      Flexible(
        child: Text(
          value,
          textAlign: TextAlign.end,
          style: prism.AppTextStyle.subheadline.of(
            context,
            emphasized: prominent,
          ),
        ),
      ),
    ],
  ),
);

String _groupDigits(int value) => value.toString().replaceAllMapped(
  RegExp(r'\B(?=(\d{3})+(?!\d))'),
  (_) => ',',
);

String _displayCost(TokenCost? value) {
  if (value == null) return '—';
  String number(double n) =>
      n == 0 ? '0' : (n < .000001 ? '<0.000001' : n.toStringAsFixed(6));
  final min = number(value.minimumCny), max = number(value.maximumCny);
  return min == max ? '¥$min' : '¥$min – ¥$max';
}

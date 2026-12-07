enum DeepSeekUsagePurpose {
  chat('对话'),
  continuation('续写'),
  prediction('提示词预测'),
  auxiliary('辅助请求');

  const DeepSeekUsagePurpose(this.label);
  final String label;
}

/// Usage is measured by DeepSeek and grouped by API request, not by message.
/// A continued response has multiple requests; a fork may share old requests.
class DeepSeekUsage {
  DeepSeekUsage([Iterable<DeepSeekUsageRecord> records = const []])
    : records = List.unmodifiable(_unique(records));

  final List<DeepSeekUsageRecord> records;

  static Iterable<DeepSeekUsageRecord> _unique(
    Iterable<DeepSeekUsageRecord> records,
  ) {
    final unique = <String, DeepSeekUsageRecord>{};
    for (final record in records) {
      final old = unique[record.id];
      if (old == null ||
          (record.complete && !old.complete) ||
          (record.complete == old.complete &&
              !record.reportedAt.isBefore(old.reportedAt))) {
        unique[record.id] = record;
      }
    }
    return unique.values;
  }

  DeepSeekUsage plus(DeepSeekUsage other) =>
      DeepSeekUsage([...records, ...other.records]);

  int get requests => records.length;
  int get incomplete =>
      records.where((record) => !record.complete && record.measured).length;
  int get unmeasured => records.where((record) => !record.measured).length;
  DeepSeekUsage forPurpose(DeepSeekUsagePurpose purpose) =>
      DeepSeekUsage(records.where((record) => record.purpose == purpose));
  DeepSeekUsage get measuredOnly =>
      DeepSeekUsage(records.where((record) => record.measured));
  int get uncachedInput => _sum((record) => record.uncachedInput);
  int get cachedInput => _sum((record) => record.cachedInput);
  int get cacheCreationInput => _sum((record) => record.cacheCreationInput);
  int get output => _sum((record) => record.output);
  int get input => uncachedInput + cachedInput + cacheCreationInput;
  int get total => input + output;
  int get thought => _sum((record) => record.thought);
  int get safety => _sum((record) => record.safety);
  int get searches => _sum((record) => record.searches);
  int get fetches => _sum((record) => record.fetches);
  int _sum(int Function(DeepSeekUsageRecord) field) =>
      records.fold(0, (total, record) => total + field(record));

  /// RMB estimate based on the matched model's published token rates. Any
  /// uncertainty about the server's charging instant is represented as a range.
  /// Model-triggered search/fetch are not billed separately under this tariff.
  TokenCost? get cost {
    TokenCost? total;
    for (final record in records) {
      final estimate = record.cost;
      // Do not silently report a subtotal for an unknown model as a total.
      if (estimate == null) return null;
      total = total == null ? estimate : total + estimate;
    }
    return total;
  }

  Map<String, dynamic> toJson() => {
    'requests': [for (final record in records) record.toJson()],
  };

  factory DeepSeekUsage.fromJson(Map<dynamic, dynamic> json) {
    final raw = json['requests'];
    return DeepSeekUsage(
      raw is List
          ? raw
                .whereType<Map>()
                .map(DeepSeekUsageRecord.tryFromJson)
                .whereType<DeepSeekUsageRecord>()
          : const [],
    );
  }
}

class DeepSeekUsageRecord {
  const DeepSeekUsageRecord({
    required this.id,
    required this.model,
    required this.startedAt,
    required this.reportedAt,
    this.uncachedInput = 0,
    this.cachedInput = 0,
    this.cacheCreationInput = 0,
    this.output = 0,
    this.thought = 0,
    this.safety = 0,
    this.searches = 0,
    this.fetches = 0,
    this.complete = false,
    this.purpose = DeepSeekUsagePurpose.chat,
    this.measured = true,
    this.priceBreakdownKnown = true,
  });

  final String id, model;
  final DateTime startedAt, reportedAt;
  final int uncachedInput, cachedInput, cacheCreationInput, output;
  final int thought, safety, searches, fetches;
  final bool complete, measured, priceBreakdownKnown;
  final DeepSeekUsagePurpose purpose;

  /// DeepSeek Messages uses cumulative usage across the current request.
  /// message_start often has only input; later deltas may omit unchanged keys.
  DeepSeekUsageRecord withProvider({
    required Map<dynamic, dynamic> usage,
    required DateTime reportedAt,
    required bool complete,
  }) {
    final details = usage['output_tokens_details'];
    final tools = usage['server_tool_use'];
    return DeepSeekUsageRecord(
      id: id,
      model: model,
      startedAt: startedAt,
      reportedAt: reportedAt,
      uncachedInput: _count(usage['input_tokens'], uncachedInput),
      cachedInput: _count(usage['cache_read_input_tokens'], cachedInput),
      cacheCreationInput: _count(
        usage['cache_creation_input_tokens'],
        cacheCreationInput,
      ),
      output: _count(usage['output_tokens'], output),
      thought: _count(
        details is Map ? details['thinking_tokens'] : null,
        thought,
      ),
      safety: _count(details is Map ? details['safety_tokens'] : null, safety),
      searches: _count(tools is Map ? tools['tool_search'] : null, searches),
      fetches: _count(tools is Map ? tools['tool_fetch'] : null, fetches),
      complete: this.complete || complete,
      purpose: purpose,
      priceBreakdownKnown: priceBreakdownKnown,
      measured:
          measured ||
          const [
            'input_tokens',
            'cache_read_input_tokens',
            'cache_creation_input_tokens',
            'output_tokens',
          ].any((key) => usage[key] is int && (usage[key] as int) >= 0),
    );
  }

  /// Chat Completions usage counts total input, unlike Messages usage.
  DeepSeekUsageRecord withCompletions(
    Map<dynamic, dynamic>? usage,
    DateTime at,
  ) {
    bool valid(Object? value) => value is int && value >= 0;
    final rawInput = usage?['prompt_tokens'];
    final rawOutput = usage?['completion_tokens'];
    final details = usage?['prompt_tokens_details'];
    final hit =
        usage?['prompt_cache_hit_tokens'] ??
        (details is Map ? details['cached_tokens'] : null);
    final miss = usage?['prompt_cache_miss_tokens'];
    final knownInput = valid(rawInput) || (valid(hit) && valid(miss));
    final knownOutput = valid(rawOutput);
    final totalInput = valid(rawInput)
        ? _count(rawInput)
        : _count(hit) + _count(miss);
    final knownHit =
        (valid(hit)
                ? _count(hit)
                : valid(miss)
                ? totalInput - _count(miss)
                : 0)
            .clamp(0, totalInput);
    return DeepSeekUsageRecord(
      id: id,
      model: model,
      startedAt: startedAt,
      reportedAt: at,
      purpose: purpose,
      measured: knownInput || knownOutput,
      complete: knownInput && knownOutput,
      priceBreakdownKnown:
          knownInput &&
          knownOutput &&
          (valid(hit) || valid(miss) || totalInput == 0),
      uncachedInput: knownInput ? totalInput - knownHit : 0,
      cachedInput: knownInput ? knownHit : 0,
      output: _count(rawOutput),
    );
  }

  TokenCost? get cost {
    final rate = _pricing[model];
    if (rate == null || !measured || !priceBreakdownKnown) return null;
    final regular =
        (uncachedInput + cacheCreationInput) * rate.uncached +
        cachedInput * rate.cached +
        output * rate.output;
    final peak = _peakWindow(startedAt, reportedAt);
    return switch (peak) {
      _BillingWindow.offPeak => TokenCost(regular / 2, regular / 2),
      _BillingWindow.peak => TokenCost(regular, regular),
      _BillingWindow.uncertain => TokenCost(regular / 2, regular),
    };
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'model': model,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'reportedAt': reportedAt.toUtc().toIso8601String(),
    'uncachedInput': uncachedInput,
    'cachedInput': cachedInput,
    'cacheCreationInput': cacheCreationInput,
    'output': output,
    'thought': thought,
    'safety': safety,
    'searches': searches,
    'fetches': fetches,
    'complete': complete,
    'purpose': purpose.name,
    'measured': measured,
    if (!priceBreakdownKnown) 'priceBreakdownKnown': false,
  };

  static DeepSeekUsageRecord? tryFromJson(Map<dynamic, dynamic> json) {
    final id = json['id'], model = json['model'];
    final a = json['startedAt'], b = json['reportedAt'];
    final start = a is String ? DateTime.tryParse(a) : null;
    final report = b is String ? DateTime.tryParse(b) : null;
    if (id is! String ||
        id.isEmpty ||
        model is! String ||
        start == null ||
        report == null) {
      return null;
    }
    return DeepSeekUsageRecord(
      id: id,
      model: model,
      startedAt: start,
      reportedAt: report,
      uncachedInput: _count(json['uncachedInput']),
      cachedInput: _count(json['cachedInput']),
      cacheCreationInput: _count(json['cacheCreationInput']),
      output: _count(json['output']),
      thought: _count(json['thought']),
      safety: _count(json['safety']),
      searches: _count(json['searches']),
      fetches: _count(json['fetches']),
      complete: json['complete'] == true,
      purpose: DeepSeekUsagePurpose.values.firstWhere(
        (item) => item.name == json['purpose'],
        orElse: () => DeepSeekUsagePurpose.chat,
      ),
      measured: json['measured'] != false,
      priceBreakdownKnown: json['priceBreakdownKnown'] != false,
    );
  }
}

class TokenCost {
  const TokenCost(this.minimumCny, this.maximumCny);

  final double minimumCny, maximumCny;

  TokenCost operator +(TokenCost other) =>
      TokenCost(minimumCny + other.minimumCny, maximumCny + other.maximumCny);
}

int _count(Object? value, [int fallback = 0]) =>
    value is int && value >= 0 ? value : fallback;

// https://api-docs.deepseek.com/zh-cn/quick_start/pricing/
// RMB per token, high period. Low period is half. For this tariff, model-
// triggered search and fetch have no separate charge from 2026-11-18 Beijing.
// Document parsing and voice run outside the Messages token meter.
const _pricing = {
  'deepseek-flash': (
    cached: .04 / 1000000,
    uncached: 2 / 1000000,
    output: 8 / 1000000,
  ),
  'deepseek-v4-pro': (
    cached: .30 / 1000000,
    uncached: 9 / 1000000,
    output: 27 / 1000000,
  ),
};

enum _BillingWindow { offPeak, peak, uncertain }

_BillingWindow _peakWindow(DateTime start, DateTime finish) {
  // All published boundaries are on minute marks. Don't claim exact timing for
  // a request spanning separate price windows. Bound scanning on old/bad dates.
  final first = start.toUtc().add(const Duration(hours: 8));
  final reported = finish.toUtc().add(const Duration(hours: 8));
  final last = reported.isBefore(first) ? first : reported;
  if (last.difference(first) > const Duration(minutes: 30)) {
    return _BillingWindow.uncertain;
  }
  final initial = _windowAt(first);
  var step = DateTime.utc(
    first.year,
    first.month,
    first.day,
    first.hour,
    first.minute + 1,
  );
  while (!step.isAfter(last)) {
    if (_windowAt(step) != initial) return _BillingWindow.uncertain;
    step = step.add(const Duration(minutes: 1));
  }
  return initial;
}

_BillingWindow _windowAt(DateTime shanghai) {
  final hour = shanghai.hour;
  if (shanghai.weekday >= DateTime.saturday ||
      !((hour >= 9 && hour < 12) || (hour >= 14 && hour < 18))) {
    return _BillingWindow.offPeak;
  }
  final day = shanghai.month * 100 + shanghai.day;
  final calendar = _holidayPeriods[shanghai.year];
  if (calendar == null ||
      calendar.any((range) => day >= range.$1 && day <= range.$2)) {
    // The provider says PRC statutory holidays. Dates within an official
    // extended break can include makeup/leisure days, so retain both prices.
    return _BillingWindow.uncertain;
  }
  return _BillingWindow.peak;
}

// Combined holiday periods from the State Council annual notices. They delimit
// when we cannot assume a normal weekday; this is not a workday calendar.
const _holidayPeriods = {
  // https://www.gov.cn/zhengce/zhengceku/202511/content_7047091.htm
  2026: [
    (101, 103),
    (215, 223),
    (404, 406),
    (501, 505),
    (619, 621),
    (925, 927),
    (1001, 1007),
  ],
  // https://www.gov.cn/zhengce/content/202611/content_7085101.htm
  2027: [
    (101, 103),
    (205, 213),
    (403, 405),
    (501, 505),
    (609, 609),
    (915, 915),
    (1001, 1007),
  ],
};

class DeepSeekBalance {
  const DeepSeekBalance({required this.available, required this.currencies});

  final bool available;
  final List<BalanceCurrency> currencies;

  factory DeepSeekBalance.fromJson(Map<dynamic, dynamic> json) {
    final available = json['is_available'];
    final currencies = json['balance_infos'];
    if (available is! bool || currencies is! List) {
      throw const FormatException('余额响应格式有误');
    }
    return DeepSeekBalance(
      available: available,
      currencies: List.unmodifiable(
        currencies.whereType<Map>().map(BalanceCurrency.fromJson),
      ),
    );
  }
}

class BalanceCurrency {
  const BalanceCurrency({
    required this.code,
    required this.total,
    required this.granted,
    required this.toppedUp,
  });

  final String code, total, granted, toppedUp;

  factory BalanceCurrency.fromJson(Map<dynamic, dynamic> json) {
    String read(String key) {
      final value = json[key];
      if (value is! String || value.trim().isEmpty) {
        throw const FormatException('余额响应格式有误');
      }
      return value;
    }

    return BalanceCurrency(
      code: read('currency'),
      total: read('total_balance'),
      granted: read('granted_balance'),
      toppedUp: read('topped_up_balance'),
    );
  }
}

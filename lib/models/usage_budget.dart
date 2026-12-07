import 'usage.dart';

enum BudgetState { disabled, below, possiblyReached, reached }

/// Local reminder only. A missing meter, price or response cannot turn into
/// a zero-cost estimate and will never be used to block a request.
class DailyUsageBudget {
  const DailyUsageBudget._(this.limit, this.cost, this.unknownRequests);

  final double? limit;
  final TokenCost? cost;
  final int unknownRequests;

  factory DailyUsageBudget.evaluate(
    DeepSeekUsage usage,
    double? dailyCny, {
    required DateTime day,
  }) {
    final local = day.toLocal();
    var unknown = 0;
    TokenCost? subtotal;
    for (final record in usage.records) {
      final date = record.startedAt.toLocal();
      if (date.year != local.year ||
          date.month != local.month ||
          date.day != local.day)
        continue;
      final price = record.cost;
      if (price == null) {
        unknown++;
      } else {
        if (!record.complete) unknown++;
        subtotal = subtotal == null ? price : subtotal + price;
      }
    }
    final valid = dailyCny != null && dailyCny.isFinite && dailyCny > 0;
    return DailyUsageBudget._(valid ? dailyCny : null, subtotal, unknown);
  }

  BudgetState get state {
    final cap = limit;
    if (cap == null) return BudgetState.disabled;
    final measured = cost;
    if (measured != null && measured.minimumCny >= cap)
      return BudgetState.reached;
    if (measured != null && measured.maximumCny >= cap)
      return BudgetState.possiblyReached;
    return BudgetState.below;
  }
}

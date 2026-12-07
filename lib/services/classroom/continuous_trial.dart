import '../../models/usage.dart';

enum TrialArm { preciseCold, preciseWarm, continuousCold, continuousWarm }

enum TrialEvidence { synthetic, providerMeasured }

class TrialSample {
  const TrialSample({
    required this.arm,
    required this.turns,
    required this.fixtureId,
    required this.usage,
    required this.firstText,
    required this.bytes,
    required this.supportedClaims,
    required this.checkedClaims,
    this.authorizationFailure = false,
  });

  final TrialArm arm;
  final int turns, bytes, supportedClaims, checkedClaims;
  final String fixtureId;
  final DeepSeekUsageRecord usage;
  final Duration firstText;
  final bool authorizationFailure;
}

enum ContinuousTrialOutcome {
  syntheticOnly,
  insufficientMeasurements,
  authorizationFailure,
  qualityRegressed,
  notWorthEnabling,
  eligibleForExplicitOptIn,
}

/// Conservative A/B gate. A simulated cache receipt cannot enable the feature;
/// cost is evaluated against *warm precise*, not just cold precise.
ContinuousTrialOutcome evaluateContinuousTrial(
  Iterable<TrialSample> results, {
  required TrialEvidence evidence,
}) {
  if (evidence != TrialEvidence.providerMeasured)
    return ContinuousTrialOutcome.syntheticOnly;
  final samples = results.toList(growable: false);
  if (samples.any((item) => item.authorizationFailure)) {
    return ContinuousTrialOutcome.authorizationFailure;
  }

  bool measured(TrialSample sample) =>
      sample.usage.complete &&
      sample.usage.measured &&
      sample.usage.priceBreakdownKnown &&
      sample.usage.cost != null &&
      sample.usage.uncachedInput +
              sample.usage.cachedInput +
              sample.usage.cacheCreationInput >
          0 &&
      sample.bytes > 0 &&
      sample.firstText > Duration.zero &&
      sample.checkedClaims > 0 &&
      sample.supportedClaims >= 0 &&
      sample.supportedClaims <= sample.checkedClaims;

  const requiredTurns = [1, 5, 15, 30];
  final groups = <(String, int), Map<TrialArm, TrialSample>>{};
  for (final sample in samples) {
    if (!measured(sample) || sample.fixtureId.isEmpty) continue;
    final map = groups.putIfAbsent((sample.fixtureId, sample.turns), () => {});
    if (map.containsKey(sample.arm))
      return ContinuousTrialOutcome.insufficientMeasurements;
    map[sample.arm] = sample;
  }
  final balanced = groups.entries
      .where((group) => group.value.length == TrialArm.values.length)
      .toList();
  if (requiredTurns.any(
    (count) => !balanced.any((item) => item.key.$2 == count),
  )) {
    return ContinuousTrialOutcome.insufficientMeasurements;
  }

  List<TrialSample> arm(TrialArm arm) => [
    for (final group in balanced) group.value[arm]!,
  ];
  double quality(List<TrialSample> items) =>
      items.fold<int>(0, (n, item) => n + item.supportedClaims) /
      items.fold<int>(0, (n, item) => n + item.checkedClaims);
  final warmPrecise = arm(TrialArm.preciseWarm),
      warmContinuous = arm(TrialArm.continuousWarm);
  final coldPrecise = arm(TrialArm.preciseCold),
      coldContinuous = arm(TrialArm.continuousCold);
  if (quality(warmContinuous) < quality(warmPrecise) ||
      quality(coldContinuous) < quality(coldPrecise) ||
      quality(warmContinuous) < .95 ||
      quality(coldContinuous) < .95) {
    return ContinuousTrialOutcome.qualityRegressed;
  }
  double total(List<TrialSample> items, {required bool upper}) => items.fold(
    0.0,
    (n, item) =>
        n + (upper ? item.usage.cost!.maximumCny : item.usage.cost!.minimumCny),
  );
  int p95(List<TrialSample> items) {
    final times = items.map((item) => item.firstText.inMilliseconds).toList()
      ..sort();
    return times[(times.length * .95).ceil() - 1];
  }

  final improvedWarm =
      total(warmContinuous, upper: true) < total(warmPrecise, upper: false);
  final improvedOverall =
      total(warmContinuous, upper: true) + total(coldContinuous, upper: true) <
      total(warmPrecise, upper: false) + total(coldPrecise, upper: false);
  if (!improvedWarm ||
      !improvedOverall ||
      p95(warmContinuous) > p95(warmPrecise) * 1.05 ||
      p95(coldContinuous) > p95(coldPrecise) * 1.05) {
    return ContinuousTrialOutcome.notWorthEnabling;
  }
  return ContinuousTrialOutcome.eligibleForExplicitOptIn;
}

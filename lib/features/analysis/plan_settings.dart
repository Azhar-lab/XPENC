import 'dart:convert';

import '../../core/money.dart';

/// Fork: how the daily-spend outliers are found (Tracker v2 Analysis C97).
enum OutlierRule { quartiles, iqrFence, stdDeviation, percentiles }

/// One savings goal (Tracker v2 Plan rows 34-39).
class PlanGoal {
  const PlanGoal({
    required this.name,
    required this.target,
    this.saved = const Money.zero(),
    this.targetDate,
  });

  final String name;
  final Money target;
  final Money saved;
  final DateTime? targetDate;

  Map<String, Object?> toJson() => {
    'name': name,
    'target': target.paise,
    'saved': saved.paise,
    if (targetDate != null) 'date': _day(targetDate!),
  };

  static PlanGoal? fromJson(Object? j) {
    if (j is! Map) return null;
    final name = '${j['name'] ?? ''}'.trim();
    final target = j['target'];
    if (name.isEmpty || target is! int) return null;
    final saved = j['saved'];
    return PlanGoal(
      name: name,
      target: Money(target),
      saved: Money(saved is int ? saved : 0),
      targetDate: DateTime.tryParse('${j['date'] ?? ''}'),
    );
  }
}

/// A monthly cost being considered (Tracker v2 Plan rows 26-28).
class PlanCommitment {
  const PlanCommitment({required this.name, required this.monthly});

  final String name;
  final Money monthly;

  Map<String, Object?> toJson() => {'name': name, 'monthly': monthly.paise};

  static PlanCommitment? fromJson(Object? j) {
    if (j is! Map) return null;
    final name = '${j['name'] ?? ''}'.trim();
    final monthly = j['monthly'];
    if (name.isEmpty || monthly is! int) return null;
    return PlanCommitment(name: name, monthly: Money(monthly));
  }
}

/// Fork: every Analysis and Plan input, stored as JSON in
/// `Settings.planJson`. The defaults are Tracker v2's values.
class PlanSettings {
  const PlanSettings({
    this.normalIncome = const Money(500000),
    this.averageMonths = 3,
    this.bufferBps = 1000,
    this.goals = const [
      PlanGoal(name: 'Emergency Fund', target: Money(500000)),
      PlanGoal(name: 'Down Payment', target: Money(600000)),
    ],
    this.commitments = const [
      PlanCommitment(name: 'New EMI', monthly: Money.zero()),
      PlanCommitment(name: 'Fuel', monthly: Money.zero()),
      PlanCommitment(name: 'Other', monthly: Money.zero()),
    ],
    this.overrides = const {},
    this.excludedNames = const [
      'Rent',
      'EMI',
      'Apparels',
      'Zakat & Sadaqah',
      'Books',
      'AI Subscription',
      'Perfumes',
    ],
    this.outlierRule = OutlierRule.quartiles,
    this.iqrFactor = 1.5,
    this.sdFactor = 1,
    this.percentileLow = 0.15,
    this.percentileHigh = 0.85,
  });

  final Money normalIncome;

  /// Whole months, ending with the selected month, that "normalised"
  /// averages over (never before the first expense).
  final int averageMonths;

  /// Safety buffer as basis points of normal income (1000 = 10%).
  final int bufferBps;
  final List<PlanGoal> goals;
  final List<PlanCommitment> commitments;

  /// Hand-set normalised figures by nature name ("committed", ...).
  final Map<String, Money> overrides;

  /// Category or group names left out of daily spend.
  final List<String> excludedNames;
  final OutlierRule outlierRule;
  final double iqrFactor;
  final double sdFactor;
  final double percentileLow;
  final double percentileHigh;

  static PlanSettings parse(String raw) {
    if (raw.trim().isEmpty) return const PlanSettings();
    try {
      final j = jsonDecode(raw);
      if (j is! Map) return const PlanSettings();
      const d = PlanSettings();
      int intOr(Object? v, int fallback) => v is int ? v : fallback;
      double numOr(Object? v, double fallback) =>
          v is num ? v.toDouble() : fallback;
      return PlanSettings(
        normalIncome: Money(intOr(j['income'], d.normalIncome.paise)),
        averageMonths: intOr(j['months'], d.averageMonths).clamp(1, 24),
        bufferBps: intOr(j['bufferBps'], d.bufferBps).clamp(0, 10000),
        goals: j['goals'] is List
            ? [
                for (final g in j['goals'] as List)
                  ?PlanGoal.fromJson(g),
              ]
            : d.goals,
        commitments: j['commitments'] is List
            ? [
                for (final c in j['commitments'] as List)
                  ?PlanCommitment.fromJson(c),
              ]
            : d.commitments,
        overrides: j['overrides'] is Map
            ? {
                for (final e in (j['overrides'] as Map).entries)
                  if (e.value is int) '${e.key}': Money(e.value as int),
              }
            : d.overrides,
        excludedNames: j['excluded'] is List
            ? [for (final n in j['excluded'] as List) '$n']
            : d.excludedNames,
        outlierRule:
            OutlierRule.values.asNameMap()['${j['rule']}'] ?? d.outlierRule,
        iqrFactor: numOr(j['iqr'], d.iqrFactor),
        sdFactor: numOr(j['sd'], d.sdFactor),
        percentileLow: numOr(j['pLow'], d.percentileLow),
        percentileHigh: numOr(j['pHigh'], d.percentileHigh),
      );
    } catch (_) {
      return const PlanSettings();
    }
  }

  String toJson() => jsonEncode({
    'income': normalIncome.paise,
    'months': averageMonths,
    'bufferBps': bufferBps,
    'goals': [for (final g in goals) g.toJson()],
    'commitments': [for (final c in commitments) c.toJson()],
    'overrides': {for (final e in overrides.entries) e.key: e.value.paise},
    'excluded': excludedNames,
    'rule': outlierRule.name,
    'iqr': iqrFactor,
    'sd': sdFactor,
    'pLow': percentileLow,
    'pHigh': percentileHigh,
  });

  PlanSettings copyWith({
    Money? normalIncome,
    int? averageMonths,
    int? bufferBps,
    List<PlanGoal>? goals,
    List<PlanCommitment>? commitments,
    Map<String, Money>? overrides,
    List<String>? excludedNames,
    OutlierRule? outlierRule,
  }) => PlanSettings(
    normalIncome: normalIncome ?? this.normalIncome,
    averageMonths: averageMonths ?? this.averageMonths,
    bufferBps: bufferBps ?? this.bufferBps,
    goals: goals ?? this.goals,
    commitments: commitments ?? this.commitments,
    overrides: overrides ?? this.overrides,
    excludedNames: excludedNames ?? this.excludedNames,
    outlierRule: outlierRule ?? this.outlierRule,
    iqrFactor: iqrFactor,
    sdFactor: sdFactor,
    percentileLow: percentileLow,
    percentileHigh: percentileHigh,
  );
}

String _day(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

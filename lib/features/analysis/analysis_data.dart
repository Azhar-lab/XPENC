import 'dart:math' as math;

import '../../core/money.dart';
import '../../data/currency_conversion.dart';
import '../../data/database.dart';
import '../../data/tables.dart';
import 'plan_settings.dart';

/// Fork: Tracker v2's Analysis and Plan sheets, worked out from the
/// transactions. Everything is in the parent currency. A split expense
/// counts once per slice, under that slice's category, as the tracker's
/// "Split 1 of 2" rows do. Months are calendar months.

/// One expense slice.
class ExpenseLine {
  const ExpenseLine({
    required this.txId,
    required this.date,
    required this.categoryId,
    required this.amount,
  });

  final int txId;
  final DateTime date;
  final int? categoryId;
  final Money amount;
}

/// Every expense as lines: one per transaction, or one per split slice.
List<ExpenseLine> expenseLines(
  Iterable<TransactionRow> transactions,
  Map<int, List<TransactionSplitRow>> splitsByTx,
) {
  final out = <ExpenseLine>[];
  for (final t in transactions) {
    if (t.type != TxType.expense) continue;
    final splits = splitsByTx[t.id];
    if (splits == null || splits.isEmpty) {
      out.add(
        ExpenseLine(
          txId: t.id,
          date: t.date,
          categoryId: t.categoryId,
          amount: t.baseAmount,
        ),
      );
      continue;
    }
    for (final s in splits) {
      out.add(
        ExpenseLine(
          txId: t.id,
          date: t.date,
          categoryId: s.categoryId,
          amount: t.currencyCode == null || t.fxRateToBaseMicros == null
              ? s.amount
              : convertUsingRate(s.amount, t.fxRateToBaseMicros!),
        ),
      );
    }
  }
  return out;
}

/// Category names and groups (the top-level ancestor's name).
class CategoryInfo {
  CategoryInfo(Map<int, CategoryRow> byId) : _byId = byId;

  final Map<int, CategoryRow> _byId;

  CategoryRow? operator [](int? id) => id == null ? null : _byId[id];

  String name(int? id) => this[id]?.name ?? 'Uncategorised';

  String group(int? id) {
    var c = this[id];
    var guard = 0;
    while (c != null && c.parentId != null && guard++ < 8) {
      final parent = _byId[c.parentId];
      if (parent == null) break;
      c = parent;
    }
    return c?.name ?? 'Uncategorised';
  }

  CategoryNature nature(int? id) => this[id]?.nature ?? CategoryNature.everyday;
}

DateTime monthStart(DateTime d) => DateTime(d.year, d.month);
DateTime nextMonth(DateTime m) => DateTime(m.year, m.month + 1);
int daysIn(DateTime m) => DateTime(m.year, m.month + 1, 0).day;
bool inMonth(DateTime d, DateTime m) => d.year == m.year && d.month == m.month;

Money sumOf(Iterable<Money> xs) =>
    xs.fold(const Money.zero(), (a, b) => a + b);

// ── Statistics on positive values (Excel's QUARTILE.INC / PERCENTILE.INC) ──

/// PERCENTILE.INC of [values] at [p] (0..1). Values need not be sorted.
double percentileInc(List<double> values, double p) {
  if (values.isEmpty) return 0;
  final v = [...values]..sort();
  if (v.length == 1) return v.first;
  final rank = p.clamp(0, 1) * (v.length - 1);
  final lo = rank.floor();
  final hi = rank.ceil();
  return v[lo] + (v[hi] - v[lo]) * (rank - lo);
}

/// Sample standard deviation (Tracker v2 Analysis Calc D8).
double sampleSd(List<double> values) {
  if (values.length < 2) return 0;
  final mean = values.reduce((a, b) => a + b) / values.length;
  final ss = values.fold(0.0, (s, v) => s + (v - mean) * (v - mean));
  return math.sqrt(ss / (values.length - 1));
}

// ── Month analysis ─────────────────────────────────────────────────────────

class DaySpend {
  DaySpend(this.date);

  final DateTime date;
  Money all = const Money.zero();
  Money included = const Money.zero();
  Money food = const Money.zero();
  Money transport = const Money.zero();
  Money refreshments = const Money.zero();
  Money shopping = const Money.zero();
  Money otherGroceries = const Money.zero();
  ExpenseLine? largest;

  Money get other => included - food - transport - refreshments - shopping;
}

class CategoryRowStat {
  const CategoryRowStat({
    required this.name,
    required this.thisMonth,
    required this.prior,
  });

  final String name;
  final Money thisMonth;
  final Money prior;
  Money get change => thisMonth - prior;
}

class BudgetStat {
  const BudgetStat({
    required this.name,
    required this.budget,
    required this.actual,
  });

  final String name;
  final Money budget;
  final Money actual;
  Money get left => budget - actual;
  double get used => budget.isZero ? 0 : actual.paise / budget.paise;

  /// Over / Close (90% or more) / Within — Tracker v2's Budget sheet.
  String get status => budget.isZero
      ? ''
      : actual > budget
      ? 'Over'
      : actual.paise >= budget.paise * 0.9
      ? 'Close'
      : 'Within';
}

class OutlierBand {
  const OutlierBand({
    required this.days,
    required this.total,
    required this.average,
    required this.median,
    required this.q1,
    required this.q3,
    required this.lower,
    required this.upper,
  });

  final int days;
  final Money total;
  final double average;
  final double median;
  final double q1;
  final double q3;
  final double lower;
  final double upper;
}

class MonthAnalysis {
  MonthAnalysis({
    required this.month,
    required this.totalSpend,
    required this.priorSpend,
    required this.income,
    required this.daysWithSpend,
    required this.highestDay,
    required this.meals,
    required this.snacks,
    required this.categories,
    required this.otherCategories,
    required this.budgets,
    required this.days,
    required this.band,
    required this.refreshmentsPrior,
    required this.otherGroceriesPrior,
  });

  final DateTime month;
  final Money totalSpend;
  final Money priorSpend;
  final Money income;
  final int daysWithSpend;
  final DaySpend? highestDay;

  /// Group "Food" (meals, food claims) and the Refreshments & Snacks
  /// category, as on the tracker's headline tiles.
  final Money meals;
  final Money snacks;

  /// Top 12 categories this month, largest first.
  final List<CategoryRowStat> categories;
  final Money otherCategories;
  final List<BudgetStat> budgets;

  /// One per calendar day of the month.
  final List<DaySpend> days;
  final OutlierBand band;
  final Money refreshmentsPrior;
  final Money otherGroceriesPrior;

  double get averagePerDay =>
      daysWithSpend == 0 ? 0 : totalSpend.rupees / daysWithSpend;

  List<DaySpend> get upperOutliers => [
    for (final d in days)
      if (d.included.isPositive && d.included.rupees > band.upper) d,
  ];

  List<DaySpend> get lowerOutliers => band.lower <= 0
      ? const []
      : [
          for (final d in days)
            if (d.included.isPositive && d.included.rupees < band.lower) d,
        ];

  Money get refreshments => sumOf(days.map((d) => d.refreshments));
  Money get otherGroceries => sumOf(days.map((d) => d.otherGroceries));
}

/// Tracker v2's Analysis sheet for [month].
MonthAnalysis analyseMonth({
  required DateTime month,
  required List<ExpenseLine> lines,
  required Iterable<TransactionRow> transactions,
  required CategoryInfo categories,
  required List<BudgetRow> budgets,
  required PlanSettings settings,
}) {
  final m = monthStart(month);
  final prior = DateTime(m.year, m.month - 1);
  final excluded = {for (final n in settings.excludedNames) n.toLowerCase()};
  bool isExcluded(int? id) =>
      excluded.contains(categories.name(id).toLowerCase()) ||
      excluded.contains(categories.group(id).toLowerCase());

  final days = [
    for (var d = 1; d <= daysIn(m); d++) DaySpend(DateTime(m.year, m.month, d)),
  ];
  var total = const Money.zero();
  var priorTotal = const Money.zero();
  var meals = const Money.zero();
  var snacks = const Money.zero();
  var refreshPrior = const Money.zero();
  var groceriesPrior = const Money.zero();
  final byCategory = <String, Money>{};
  final byCategoryPrior = <String, Money>{};

  for (final l in lines) {
    final name = categories.name(l.categoryId);
    final group = categories.group(l.categoryId);
    if (inMonth(l.date, prior)) {
      priorTotal += l.amount;
      byCategoryPrior[name] = (byCategoryPrior[name] ?? const Money.zero()) + l.amount;
      if (name == 'Refreshments & Snacks') refreshPrior += l.amount;
      if (group == 'Groceries' && name != 'Refreshments & Snacks') {
        groceriesPrior += l.amount;
      }
    }
    if (!inMonth(l.date, m)) continue;
    total += l.amount;
    byCategory[name] = (byCategory[name] ?? const Money.zero()) + l.amount;
    if (group == 'Food') meals += l.amount;
    if (name == 'Refreshments & Snacks') snacks += l.amount;

    final day = days[l.date.day - 1];
    day.all += l.amount;
    if (isExcluded(l.categoryId)) continue;
    day.included += l.amount;
    if (group == 'Food') day.food += l.amount;
    if (group == 'Transport') day.transport += l.amount;
    if (name == 'Refreshments & Snacks') day.refreshments += l.amount;
    if (group == 'Shopping') day.shopping += l.amount;
    if (group == 'Groceries' && name != 'Refreshments & Snacks') {
      day.otherGroceries += l.amount;
    }
    if (day.largest == null || l.amount > day.largest!.amount) day.largest = l;
  }

  var income = const Money.zero();
  for (final t in transactions) {
    if (t.type == TxType.income && inMonth(t.date, m)) income += t.baseAmount;
  }

  final ranked = byCategory.entries.where((e) => e.value.isPositive).toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final top = [
    for (final e in ranked.take(12))
      CategoryRowStat(
        name: e.key,
        thisMonth: e.value,
        prior: byCategoryPrior[e.key] ?? const Money.zero(),
      ),
  ];

  // Budgets: the monthly ones; a line counts toward the nearest category up
  // its tree that has a budget (Tracker v2's "Budget line").
  final monthly = {
    for (final b in budgets)
      if (b.period == BudgetPeriod.monthly) b.categoryId: b,
  };
  int? budgetLine(int? id) {
    var c = categories[id];
    var guard = 0;
    while (c != null && guard++ < 8) {
      if (monthly.containsKey(c.id)) return c.id;
      c = categories[c.parentId];
    }
    return null;
  }

  final actualByBudget = <int, Money>{};
  for (final l in lines) {
    if (!inMonth(l.date, m)) continue;
    final b = budgetLine(l.categoryId);
    if (b == null) continue;
    actualByBudget[b] = (actualByBudget[b] ?? const Money.zero()) + l.amount;
  }
  final budgetStats = [
    for (final b in monthly.values)
      BudgetStat(
        name: categories.name(b.categoryId),
        budget: b.amount,
        actual: actualByBudget[b.categoryId] ?? const Money.zero(),
      ),
  ]..sort((a, b) => a.name.compareTo(b.name));

  final positive = [
    for (final d in days)
      if (d.included.isPositive) d.included.rupees,
  ];
  final count = positive.length;
  final incTotal = sumOf(days.map((d) => d.included));
  final avg = count == 0 ? 0.0 : incTotal.rupees / count;
  final q1 = percentileInc(positive, 0.25);
  final q3 = percentileInc(positive, 0.75);
  final sd = sampleSd(positive);
  final (lower, upper) = count == 0
      ? (0.0, 0.0)
      : switch (settings.outlierRule) {
          OutlierRule.quartiles => (q1, q3),
          OutlierRule.iqrFence => (
            q1 - settings.iqrFactor * (q3 - q1),
            q3 + settings.iqrFactor * (q3 - q1),
          ),
          OutlierRule.stdDeviation => (
            avg - settings.sdFactor * sd,
            avg + settings.sdFactor * sd,
          ),
          OutlierRule.percentiles => (
            percentileInc(positive, settings.percentileLow),
            percentileInc(positive, settings.percentileHigh),
          ),
        };

  DaySpend? highest;
  for (final d in days) {
    if (d.all.isPositive && (highest == null || d.all > highest.all)) {
      highest = d;
    }
  }

  return MonthAnalysis(
    month: m,
    totalSpend: total,
    priorSpend: priorTotal,
    income: income,
    daysWithSpend: days.where((d) => d.all.isPositive).length,
    highestDay: highest,
    meals: meals,
    snacks: snacks,
    categories: top,
    otherCategories: total - sumOf(top.map((c) => c.thisMonth)),
    budgets: budgetStats,
    days: days,
    band: OutlierBand(
      days: count,
      total: incTotal,
      average: avg,
      median: percentileInc(positive, 0.5),
      q1: q1,
      q3: q3,
      lower: lower,
      upper: upper,
    ),
    refreshmentsPrior: refreshPrior,
    otherGroceriesPrior: groceriesPrior,
  );
}

// ── Plan ───────────────────────────────────────────────────────────────────

class PlanLine {
  const PlanLine({
    required this.selected,
    required this.normalised,
    this.override,
  });

  final Money selected;
  final Money normalised;
  final Money? override;
  Money get used => override ?? normalised;
}

class GoalNeed {
  const GoalNeed({required this.goal, required this.monthsLeft, required this.monthlyNeed});

  final PlanGoal goal;

  /// Null without a target date.
  final int? monthsLeft;
  final Money monthlyNeed;
  double get progress =>
      goal.target.isZero ? 0 : goal.saved.paise / goal.target.paise;
  String get status => goal.target.isZero
      ? ''
      : goal.saved >= goal.target
      ? 'Reached'
      : 'Open';
}

class PlanResult {
  PlanResult({
    required this.month,
    required this.windowStart,
    required this.windowMonths,
    required this.income,
    required this.committed,
    required this.everyday,
    required this.discretionary,
    required this.goals,
    required this.buffer,
    required this.byCategory,
    required this.commitments,
  });

  final DateTime month;
  final DateTime windowStart;
  final int windowMonths;
  final Money income;
  final PlanLine committed;
  final PlanLine everyday;
  final PlanLine discretionary;
  final List<GoalNeed> goals;
  final Money buffer;

  /// Category → (nature, selected month, monthly average), largest first.
  final List<({String name, CategoryNature nature, Money selected, Money average})>
  byCategory;
  final List<PlanCommitment> commitments;

  Money get goalsNeed => sumOf(goals.map((g) => g.monthlyNeed));

  Money get surplusSelected => income - committed.selected - everyday.selected;
  Money get surplusUsed => income - committed.used - everyday.used;
  Money get savingsSelected => surplusSelected - discretionary.selected;
  Money get savingsUsed => surplusUsed - discretionary.used;

  /// What is left this month after spend so far, goals and buffer.
  Money get leftThisMonth => savingsSelected - goalsNeed - buffer;

  /// What a normal month leaves after goals and buffer.
  Money get freeHeadroom => savingsUsed - goalsNeed - buffer;
  Money get headroomPerDay => Money((freeHeadroom.paise * 12) ~/ 365);

  /// Headroom left after each commitment in turn, in order.
  List<Money> get afterCommitments {
    var left = freeHeadroom;
    return [for (final c in commitments) left = left - c.monthly];
  }
}

int _monthsBetween(DateTime from, DateTime to) =>
    (to.year - from.year) * 12 + to.month - from.month;

/// Tracker v2's Plan sheet for [month].
PlanResult planMonth({
  required DateTime month,
  required List<ExpenseLine> lines,
  required CategoryInfo categories,
  required PlanSettings settings,
}) {
  final m = monthStart(month);
  final end = nextMonth(m);
  DateTime? firstExpense;
  for (final l in lines) {
    if (firstExpense == null || l.date.isBefore(firstExpense)) {
      firstExpense = l.date;
    }
  }
  var start = DateTime(m.year, m.month - (math.max(1, settings.averageMonths) - 1));
  if (firstExpense != null) {
    final firstMonth = monthStart(firstExpense);
    if (firstMonth.isAfter(start)) start = firstMonth;
  }
  if (start.isAfter(m)) start = m;
  final months = math.max(1, _monthsBetween(start, m) + 1);

  final selectedBy = <int?, Money>{};
  final windowBy = <int?, Money>{};
  for (final l in lines) {
    if (l.date.isBefore(start) || !l.date.isBefore(end)) continue;
    windowBy[l.categoryId] = (windowBy[l.categoryId] ?? const Money.zero()) + l.amount;
    if (inMonth(l.date, m)) {
      selectedBy[l.categoryId] =
          (selectedBy[l.categoryId] ?? const Money.zero()) + l.amount;
    }
  }

  final rows = <({String name, CategoryNature nature, Money selected, Money average})>[];
  final selectedNature = <CategoryNature, Money>{};
  final averageNature = <CategoryNature, Money>{};
  for (final id in {...selectedBy.keys, ...windowBy.keys}) {
    final nature = categories.nature(id);
    final selected = selectedBy[id] ?? const Money.zero();
    final average = Money(((windowBy[id] ?? const Money.zero()).paise / months).round());
    rows.add((name: categories.name(id), nature: nature, selected: selected, average: average));
    selectedNature[nature] = (selectedNature[nature] ?? const Money.zero()) + selected;
    averageNature[nature] = (averageNature[nature] ?? const Money.zero()) + average;
  }
  rows.sort((a, b) => b.average.compareTo(a.average));

  PlanLine line(CategoryNature n) => PlanLine(
    selected: selectedNature[n] ?? const Money.zero(),
    normalised: averageNature[n] ?? const Money.zero(),
    override: settings.overrides[n.name],
  );

  final goals = [
    for (final g in settings.goals)
      () {
        final left = g.targetDate == null
            ? null
            : math.max(1, _monthsBetween(m, g.targetDate!));
        final remaining = g.target - g.saved;
        return GoalNeed(
          goal: g,
          monthsLeft: left,
          monthlyNeed: left == null || !remaining.isPositive
              ? const Money.zero()
              : Money((remaining.paise / left).round()),
        );
      }(),
  ];

  return PlanResult(
    month: m,
    windowStart: start,
    windowMonths: months,
    income: settings.normalIncome,
    committed: line(CategoryNature.committed),
    everyday: line(CategoryNature.everyday),
    discretionary: line(CategoryNature.discretionary),
    goals: goals,
    buffer: Money((settings.normalIncome.paise * settings.bufferBps) ~/ 10000),
    byCategory: rows,
    commitments: settings.commitments,
  );
}

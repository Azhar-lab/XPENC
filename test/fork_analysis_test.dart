import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xpenc/core/money.dart';
import 'package:xpenc/data/database.dart';
import 'package:xpenc/data/tables.dart';
import 'package:xpenc/features/analysis/analysis_data.dart';
import 'package:xpenc/features/analysis/plan_settings.dart';

/// Fork, Phase 1 step 3: Tracker v2's Analysis and Plan sheets.
void main() {
  group('Excel-compatible statistics', () {
    test('PERCENTILE.INC / QUARTILE.INC', () {
      final v = [1.0, 2.0, 3.0, 4.0];
      expect(percentileInc(v, 0.25), 1.75);
      expect(percentileInc(v, 0.5), 2.5);
      expect(percentileInc(v, 0.75), 3.25);
      expect(percentileInc([5.0], 0.85), 5.0);
      expect(percentileInc([], 0.5), 0);
    });

    test('sample standard deviation', () {
      expect(sampleSd([2, 4, 4, 4, 5, 5, 7, 9]), closeTo(2.138, 0.001));
      expect(sampleSd([3]), 0);
    });
  });

  test('plan settings round-trip and fall back to the defaults', () {
    const s = PlanSettings();
    final again = PlanSettings.parse(
      s
          .copyWith(
            normalIncome: const Money(612300),
            goals: [
              PlanGoal(
                name: 'Car',
                target: const Money(1000000),
                saved: const Money(250000),
                targetDate: DateTime(2027, 6, 1),
              ),
            ],
            overrides: {'committed': const Money(150000)},
            outlierRule: OutlierRule.iqrFence,
          )
          .toJson(),
    );
    expect(again.normalIncome, const Money(612300));
    expect(again.goals.single.targetDate, DateTime(2027, 6, 1));
    expect(again.goals.single.saved, const Money(250000));
    expect(again.overrides['committed'], const Money(150000));
    expect(again.outlierRule, OutlierRule.iqrFence);
    expect(PlanSettings.parse('not json').averageMonths, 3);
    expect(PlanSettings.parse('').excludedNames, contains('Rent'));
  });

  group('with a ledger', () {
    late AppDatabase db;
    late int bank;
    final ids = <String, int>{};

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      bank = (await db.watchAccounts().first).first.id;
      // A fresh database already has Rent, Food, Groceries, Transport and
      // Shopping (with their Tracker v2 natures); add two children.
      for (final c in await db.watchEveryCategory().first) {
        if (c.kind == CategoryKind.expense) ids[c.name] = c.id;
      }
      Future<void> child(String name, String parent) async => ids[name] =
          await db.addCategory(
            name: name,
            kind: CategoryKind.expense,
            colorValue: 0,
            iconKey: 'other',
            parentId: ids[parent],
          );
      await child('Meals out', 'Food');
      await child('Refreshments & Snacks', 'Groceries');
    });
    tearDown(() => db.close());

    Future<void> spend(String cat, int fils, DateTime on) => db.addTransaction(
      type: TxType.expense,
      amount: Money(fils),
      accountId: bank,
      categoryId: ids[cat],
      date: on,
    );

    Future<(List<ExpenseLine>, List<TransactionRow>, CategoryInfo)> load() async {
      final txs = await db.watchTransactions().first;
      final cats = await db.watchEveryCategory().first;
      return (
        expenseLines(txs, const {}),
        txs,
        CategoryInfo({for (final c in cats) c.id: c}),
      );
    }

    test('month analysis: totals, groups, exclusions and outliers', () async {
      await spend('Meals out', 3000, DateTime(2026, 12, 1));
      await spend('Refreshments & Snacks', 500, DateTime(2026, 12, 1));
      await spend('Groceries', 1200, DateTime(2026, 12, 2));
      await spend('Rent', 85000, DateTime(2026, 12, 2)); // excluded
      await spend('Transport', 2000, DateTime(2026, 12, 3));
      await spend('Shopping', 20000, DateTime(2026, 12, 4));
      await spend('Meals out', 1000, DateTime(2026, 11, 20)); // prior month
      final (lines, txs, info) = await load();
      expect(info.group(ids['Refreshments & Snacks']), 'Groceries');

      final a = analyseMonth(
        month: DateTime(2026, 12, 15),
        lines: lines,
        transactions: txs,
        categories: info,
        budgets: const [],
        settings: const PlanSettings(),
      );
      expect(a.totalSpend, const Money(111700));
      expect(a.priorSpend, const Money(1000));
      expect(a.daysWithSpend, 4);
      expect(a.highestDay!.date, DateTime(2026, 12, 2));
      expect(a.meals, const Money(3000));
      expect(a.snacks, const Money(500));
      expect(a.categories.first.name, 'Rent');
      expect(a.days, hasLength(31));

      final d1 = a.days[0];
      expect(d1.food, const Money(3000));
      expect(d1.refreshments, const Money(500));
      expect(d1.other, const Money.zero());
      final d2 = a.days[1];
      expect(d2.all, const Money(86200));
      expect(d2.included, const Money(1200)); // rent left out
      expect(d2.otherGroceries, const Money(1200));
      expect(d2.other, const Money(1200));

      // Included days: 35, 12, 20, 200 -> Q1 17, Q3 76.25 (quartiles rule).
      expect(a.band.days, 4);
      expect(a.band.q1, closeTo(17, 1e-9));
      expect(a.band.q3, closeTo(76.25, 1e-9));
      expect(a.upperOutliers.single.date, DateTime(2026, 12, 4));
      expect(a.lowerOutliers.single.date, DateTime(2026, 12, 2));
      expect(a.refreshments, const Money(500));
      expect(a.otherGroceries, const Money(1200));
    });

    test('plan: window, natures, goals, buffer and headroom', () async {
      await spend('Rent', 90000, DateTime(2026, 11, 2));
      await spend('Rent', 90000, DateTime(2026, 12, 2));
      await spend('Meals out', 30000, DateTime(2026, 11, 5)); // everyday
      await spend('Meals out', 60000, DateTime(2026, 12, 5));
      await spend('Shopping', 20000, DateTime(2026, 12, 9));
      final (lines, _, info) = await load();

      final p = planMonth(
        month: DateTime(2026, 12),
        lines: lines,
        categories: info,
        settings: PlanSettings(
          goals: [
            PlanGoal(
              name: 'Fund',
              target: const Money(500000),
              saved: const Money(200000),
              targetDate: DateTime(2027, 6, 1),
            ),
            const PlanGoal(name: 'No date', target: Money(600000)),
          ],
        ),
      );
      // The first expense is in November, so the 3-month window starts there.
      expect(p.windowStart, DateTime(2026, 11));
      expect(p.windowMonths, 2);
      expect(p.committed.normalised, const Money(90000));
      expect(p.everyday.normalised, const Money(45000));
      expect(p.discretionary.normalised, const Money(10000));
      expect(p.committed.selected, const Money(90000));
      expect(p.everyday.selected, const Money(60000));
      // 3,000.00 left over 6 months; no target date needs nothing yet.
      expect(p.goals.first.monthsLeft, 6);
      expect(p.goalsNeed, const Money(50000));
      expect(p.buffer, const Money(50000)); // 10% of 5,000.00
      expect(p.savingsUsed, const Money(500000 - 90000 - 45000 - 10000));
      expect(p.freeHeadroom, const Money(355000 - 50000 - 50000));
      expect(p.leftThisMonth, const Money(500000 - 90000 - 60000 - 20000 - 100000));
    });

    test('natures from Tracker v2 are applied once, by name', () async {
      Future<CategoryRow> cat(String name) async =>
          (await db.watchEveryCategory().first).firstWhere(
            (c) => c.id == ids[name],
          );
      // A fresh database got them on creation.
      expect((await cat('Rent')).nature, CategoryNature.committed);
      expect((await cat('Shopping')).nature, CategoryNature.discretionary);
      expect((await cat('Meals out')).nature, isNull);

      // A choice made here is never overridden.
      await db.setCategoryNature(ids['Rent']!, CategoryNature.everyday);
      await db.seedCategoryNatures();
      expect((await cat('Rent')).nature, CategoryNature.everyday);

      // With none set at all, they come back.
      for (final c in await db.watchEveryCategory().first) {
        await db.setCategoryNature(c.id, null);
      }
      await db.seedCategoryNatures();
      expect((await cat('Rent')).nature, CategoryNature.committed);
      expect((await cat('Refreshments & Snacks')).nature, CategoryNature.everyday);
    });
  });
}

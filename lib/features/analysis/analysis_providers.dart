import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/money.dart';
import '../../data/database.dart';
import '../../data/providers.dart';
import '../../data/tables.dart';
import '../claims/claim_math.dart';
import '../claims/claims_providers.dart';
import 'analysis_data.dart';
import 'plan_settings.dart';

/// The month shown on Analysis and Plan (first of the month).
final analysisMonthProvider = StateProvider<DateTime>(
  (ref) => monthStart(DateTime.now()),
);

final everyCategoryProvider = StreamProvider<List<CategoryRow>>(
  (ref) => ref.watch(dbProvider).watchEveryCategory(),
);

final categoryInfoProvider = Provider<CategoryInfo>((ref) {
  final cats = ref.watch(everyCategoryProvider).valueOrNull ?? const [];
  return CategoryInfo({for (final c in cats) c.id: c});
});

final planSettingsProvider = Provider<PlanSettings>(
  (ref) => PlanSettings.parse(
    ref.watch(settingsProvider).valueOrNull?.planJson ?? '',
  ),
);

final expenseLinesProvider = Provider<List<ExpenseLine>?>((ref) {
  final txs = ref.watch(allTransactionsProvider).valueOrNull;
  if (txs == null) return null;
  return expenseLines(txs, ref.watch(transactionSplitsByTxProvider));
});

final monthAnalysisProvider = Provider<MonthAnalysis?>((ref) {
  final lines = ref.watch(expenseLinesProvider);
  final txs = ref.watch(allTransactionsProvider).valueOrNull;
  if (lines == null || txs == null) return null;
  return analyseMonth(
    month: ref.watch(analysisMonthProvider),
    lines: lines,
    transactions: txs,
    categories: ref.watch(categoryInfoProvider),
    budgets: ref.watch(budgetsProvider).valueOrNull ?? const [],
    settings: ref.watch(planSettingsProvider),
  );
});

final planResultProvider = Provider<PlanResult?>((ref) {
  final lines = ref.watch(expenseLinesProvider);
  if (lines == null) return null;
  return planMonth(
    month: ref.watch(analysisMonthProvider),
    lines: lines,
    categories: ref.watch(categoryInfoProvider),
    settings: ref.watch(planSettingsProvider),
  );
});

/// Claims to submit and to receive, in the parent currency.
final claimTotalsProvider = Provider<({Money toSubmit, Money toReceive})>((ref) {
  final items = ref.watch(claimItemsProvider) ?? const <ClaimItem>[];
  return (
    toSubmit: claimTotal(items.where((i) => i.status == ClaimStatus.none)),
    toReceive: claimTotal(items.where((i) => i.status == ClaimStatus.submitted)),
  );
});

/// What people owe you (Tracker v2's "Owed to me").
final owedToMeProvider = Provider<Money>((ref) {
  final balances = ref.watch(personBalancesProvider).valueOrNull ?? const {};
  return sumOf(balances.values.where((b) => b.isPositive));
});

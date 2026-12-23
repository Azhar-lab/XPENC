import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/l10n/l10n.dart';
import '../../core/money.dart';
import '../../core/widgets/app_surfaces.dart';
import '../../data/providers.dart';
import '../../data/tables.dart';
import 'analysis_data.dart';
import 'analysis_providers.dart';
import 'plan_settings.dart';

final _monthFmt = DateFormat('MMMM yyyy');
final _dayFmt = DateFormat('EEE d MMM');

String _n(Money m) => NumberFormat('#,##0').format(m.rupees);
String _n2(Money m) => NumberFormat('#,##0.00').format(m.rupees);
String _d(double v) => NumberFormat('#,##0.00').format(v);

/// Fork: Tracker v2's Analysis sheet, in the app.
class AnalysisScreen extends ConsumerWidget {
  const AnalysisScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final month = ref.watch(analysisMonthProvider);
    final a = ref.watch(monthAnalysisProvider);
    final plan = ref.watch(planResultProvider);
    final claims = ref.watch(claimTotalsProvider);
    final owed = ref.watch(owedToMeProvider);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppTopBar(
        title: const Tr('Analysis'),
        actions: [
          TextButton(
            onPressed: () => context.push('/more/analysis/plan'),
            child: const Tr('Plan'),
          ),
          IconButton(
            tooltip: tr('Daily spend settings'),
            icon: const AppIcon(Icons.tune_rounded),
            onPressed: () => _editDailySettings(context, ref),
          ),
        ],
      ),
      body: a == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
              children: [
                MonthPicker(month: month),
                const SizedBox(height: 12),
                _TileGrid(
                  tiles: [
                    _Tile(
                      tr('Total spend'),
                      _n(a.totalSpend),
                      tr('prior month {0}', [_n(a.priorSpend)]),
                    ),
                    _Tile(
                      tr('Average per day'),
                      _d(a.averagePerDay),
                      tr('income {0}', [_n(a.income)]),
                    ),
                    _Tile(
                      tr('Highest day'),
                      a.highestDay == null ? '0' : _n2(a.highestDay!.all),
                      a.highestDay == null
                          ? ''
                          : tr('on {0}', [_dayFmt.format(a.highestDay!.date)]),
                    ),
                    _Tile(
                      tr('Days with spend'),
                      '${a.daysWithSpend}',
                      tr('of {0} days', ['${a.days.length}']),
                    ),
                    _Tile(tr('Meals'), _n(a.meals), tr('food group')),
                    _Tile(
                      tr('Snacks & drinks'),
                      _n(a.snacks),
                      tr('refreshments & snacks'),
                    ),
                    _Tile(
                      tr('Claims to submit'),
                      _n(claims.toSubmit),
                      tr('to receive {0}', [_n(claims.toReceive)]),
                      onTap: () => context.push('/more/claims'),
                    ),
                    _Tile(tr('Owed to me'), _n(owed), tr('not yet back')),
                    if (plan != null) ...[
                      _Tile(
                        tr('Normalised savings'),
                        _n(plan.savingsUsed),
                        tr('a normal month, before goals'),
                      ),
                      _Tile(
                        tr('Savings goals'),
                        _n(plan.goalsNeed),
                        tr('a month'),
                      ),
                      _Tile(
                        tr('Free headroom'),
                        _n(plan.freeHeadroom),
                        tr('for new EMI, fuel, wants'),
                      ),
                      _Tile(
                        tr('Left this month'),
                        _n(plan.leftThisMonth),
                        tr('after spend so far and goals'),
                      ),
                    ],
                  ],
                ),
                _Section(tr('Spend by category')),
                AppCard(
                  child: Column(
                    children: [
                      for (final c in a.categories)
                        _BarRow(
                          label: c.name,
                          value: c.thisMonth,
                          max: a.categories.first.thisMonth,
                          share: a.totalSpend.isZero
                              ? 0
                              : c.thisMonth.paise / a.totalSpend.paise,
                          note: tr('prior {0} · {1}{2}', [
                            _n(c.prior),
                            c.change.isNegative ? '-' : '+',
                            _n(c.change.abs),
                          ]),
                        ),
                      if (a.otherCategories.isPositive)
                        _BarRow(
                          label: tr('Other categories'),
                          value: a.otherCategories,
                          max: a.categories.first.thisMonth,
                          share: a.otherCategories.paise / a.totalSpend.paise,
                        ),
                    ],
                  ),
                ),
                if (a.budgets.isNotEmpty) ...[
                  _Section(tr('Budget vs actual')),
                  AppCard(
                    child: Column(
                      children: [
                        for (final b in a.budgets)
                          AppListTile(
                            dense: true,
                            title: Text(b.name),
                            subtitle: Text(
                              tr('{0} of {1} · left {2}', [
                                _n(b.actual),
                                _n(b.budget),
                                _n(b.left),
                              ]),
                            ),
                            trailing: _StatusChip(b.status, b.used),
                          ),
                      ],
                    ),
                  ),
                ],
                _Section(tr('Daily spend')),
                _DailyCard(a: a),
                _Section(tr('Refreshments and groceries')),
                _TileGrid(
                  tiles: [
                    _Tile(
                      tr('Refreshments'),
                      _n(a.refreshments),
                      tr('prior month {0}', [_n(a.refreshmentsPrior)]),
                    ),
                    _Tile(
                      tr('Per day'),
                      _d(a.refreshments.rupees / a.days.length),
                      tr('bought on {0} days', [
                        '${a.days.where((d) => d.refreshments.isPositive).length}',
                      ]),
                    ),
                    _Tile(
                      tr('Other groceries'),
                      _n(a.otherGroceries),
                      tr('prior month {0}', [_n(a.otherGroceriesPrior)]),
                    ),
                    _Tile(
                      tr('Per day'),
                      _d(a.otherGroceries.rupees / a.days.length),
                      tr('bought on {0} days', [
                        '${a.days.where((d) => d.otherGroceries.isPositive).length}',
                      ]),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  tr('Amounts in {0}. Splits count under each slice\'s '
                      'category. Daily spend leaves out: {1}.', [
                    ref.watch(currencyProvider).code,
                    ref.watch(planSettingsProvider).excludedNames.join(', '),
                  ]),
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
    );
  }

  Future<void> _editDailySettings(BuildContext context, WidgetRef ref) async {
    final s = ref.read(planSettingsProvider);
    final excluded = TextEditingController(text: s.excludedNames.join(', '));
    var rule = s.outlierRule;
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Tr('Daily spend'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: excluded,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: tr('Leave out (categories or groups)'),
                  helperText: tr('Separate with commas'),
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<OutlierRule>(
                initialValue: rule,
                decoration: InputDecoration(labelText: tr('Outlier rule')),
                items: [
                  DropdownMenuItem(
                    value: OutlierRule.quartiles,
                    child: Text(tr('Quartiles')),
                  ),
                  DropdownMenuItem(
                    value: OutlierRule.iqrFence,
                    child: Text(tr('IQR fence')),
                  ),
                  DropdownMenuItem(
                    value: OutlierRule.stdDeviation,
                    child: Text(tr('Std deviation')),
                  ),
                  DropdownMenuItem(
                    value: OutlierRule.percentiles,
                    child: Text(tr('Percentiles')),
                  ),
                ],
                onChanged: (v) => setState(() => rule = v ?? rule),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Tr('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Tr('Save'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final names = [
      for (final n in excluded.text.split(','))
        if (n.trim().isNotEmpty) n.trim(),
    ];
    await ref
        .read(dbProvider)
        .setPlanJson(
          s.copyWith(excludedNames: names, outlierRule: rule).toJson(),
        );
  }
}

/// Previous / next month.
class MonthPicker extends ConsumerWidget {
  const MonthPicker({required this.month, super.key});

  final DateTime month;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void go(int delta) => ref.read(analysisMonthProvider.notifier).state =
        DateTime(month.year, month.month + delta);
    return Row(
      children: [
        IconButton(
          tooltip: tr('Previous month'),
          icon: const AppIcon(Icons.chevron_left_rounded),
          onPressed: () => go(-1),
        ),
        Expanded(
          child: Text(
            _monthFmt.format(month),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        IconButton(
          tooltip: tr('Next month'),
          icon: const AppIcon(Icons.chevron_right_rounded),
          onPressed: () => go(1),
        ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 24, 4, 10),
    child: Text(
      text,
      style: Theme.of(context).textTheme.titleMedium?.copyWith(
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}

class _Tile {
  const _Tile(this.label, this.value, this.note, {this.onTap});

  final String label;
  final String value;
  final String note;
  final VoidCallback? onTap;
}

class _TileGrid extends StatelessWidget {
  const _TileGrid({required this.tiles});

  final List<_Tile> tiles;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, box) {
        final cols = box.maxWidth > 700 ? 4 : 2;
        final w = (box.maxWidth - (cols - 1) * 8) / cols;
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final t in tiles)
              SizedBox(
                width: w,
                child: AppCard(
                  margin: EdgeInsets.zero,
                  child: InkWell(
                    onTap: t.onTap,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t.label.toUpperCase(),
                            style: theme.textTheme.labelSmall,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            t.value,
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            t.note,
                            style: theme.textTheme.bodySmall,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _BarRow extends StatelessWidget {
  const _BarRow({
    required this.label,
    required this.value,
    required this.max,
    required this.share,
    this.note,
  });

  final String label;
  final Money value;
  final Money max;
  final double share;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final f = max.isZero ? 0.0 : (value.paise / max.paise).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(label, overflow: TextOverflow.ellipsis)),
              Text(
                '${_n(value)}  ${(share * 100).toStringAsFixed(0)}%',
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ClipRect(
            child: Align(
              alignment: Alignment.centerLeft,
              widthFactor: f.toDouble(),
              child: Container(
                height: 6,
                color: theme.colorScheme.primary,
              ),
            ),
          ),
          if (note != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(note!, style: theme.textTheme.bodySmall),
            ),
        ],
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip(this.status, this.used);

  final String status;
  final double used;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = switch (status) {
      'Over' => cs.error,
      'Close' => Colors.amber.shade800,
      _ => cs.primary,
    };
    return Text(
      '${(used * 100).toStringAsFixed(0)}% · ${tr(status)}',
      style: TextStyle(color: color, fontWeight: FontWeight.w600),
    );
  }
}

class _DailyCard extends StatelessWidget {
  const _DailyCard({required this.a});

  final MonthAnalysis a;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final band = a.band;
    var max = 0.0;
    for (final d in a.days) {
      if (d.included.rupees > max) max = d.included.rupees;
    }
    return AppCard(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              tr('{0} spend days · {1} included · average {2} · median {3}', [
                '${band.days}',
                _n(band.total),
                _d(band.average),
                _d(band.median),
              ]),
              style: theme.textTheme.bodySmall,
            ),
            Text(
              tr('Q1 {0} · Q3 {1} · limits {2} to {3}', [
                _d(band.q1),
                _d(band.q3),
                _d(band.lower),
                _d(band.upper),
              ]),
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 120,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (final d in a.days)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 1),
                        child: Tooltip(
                          message:
                              '${_dayFmt.format(d.date)}: ${_n2(d.included)}',
                          child: Container(
                            height: max == 0
                                ? 0
                                : 116 * d.included.rupees / max,
                            color: !d.included.isPositive
                                ? Colors.transparent
                                : d.included.rupees > band.upper
                                ? cs.primary
                                : band.lower > 0 &&
                                      d.included.rupees < band.lower
                                ? Colors.amber.shade700
                                : cs.primary.withValues(alpha: 0.35),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Text(
              tr('Upper outliers: {0} days', ['${a.upperOutliers.length}']),
              style: theme.textTheme.titleSmall,
            ),
            for (final d in a.upperOutliers) _DayRow(d: d),
            const SizedBox(height: 8),
            Text(
              band.lower <= 0
                  ? tr('Lower outliers: none, the lower limit is at or below zero')
                  : tr('Lower outliers: {0} days', ['${a.lowerOutliers.length}']),
              style: theme.textTheme.titleSmall,
            ),
            for (final d in a.lowerOutliers) _DayRow(d: d),
          ],
        ),
      ),
    );
  }
}

class _DayRow extends ConsumerWidget {
  const _DayRow({required this.d});

  final DaySpend d;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final info = ref.watch(categoryInfoProvider);
    final parts = <String>[
      if (d.food.isPositive) tr('food {0}', [_n2(d.food)]),
      if (d.transport.isPositive) tr('transport {0}', [_n2(d.transport)]),
      if (d.refreshments.isPositive) tr('refreshments {0}', [_n2(d.refreshments)]),
      if (d.shopping.isPositive) tr('shopping {0}', [_n2(d.shopping)]),
      if (d.other.isPositive) tr('other {0}', [_n2(d.other)]),
    ];
    final big = d.largest;
    return AppListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text('${_dayFmt.format(d.date)} · ${_n2(d.included)}'),
      subtitle: Text(
        [
          parts.join(', '),
          if (big != null)
            tr('largest {0} {1}', [info.name(big.categoryId), _n2(big.amount)]),
        ].join('\n'),
      ),
      onTap: big == null ? null : () => context.push('/transaction/${big.txId}'),
    );
  }
}

/// A nature's label for screens.
String natureLabel(CategoryNature? n) => switch (n) {
  CategoryNature.committed => tr('Committed'),
  CategoryNature.discretionary => tr('Discretionary'),
  CategoryNature.reimbursed => tr('Reimbursed'),
  CategoryNature.everyday || null => tr('Everyday'),
};

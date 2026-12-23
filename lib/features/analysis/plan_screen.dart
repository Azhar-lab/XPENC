import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/l10n/l10n.dart';
import '../../core/money.dart';
import '../../core/widgets/app_surfaces.dart';
import '../../data/database.dart';
import '../../data/providers.dart';
import '../../data/tables.dart';
import 'analysis_data.dart';
import 'analysis_providers.dart';
import 'analysis_screen.dart';
import 'plan_settings.dart';

final _monthFmt = DateFormat('MMM yyyy');
final _dateFmt = DateFormat('d MMM yyyy');
String _n(Money m) => NumberFormat('#,##0').format(m.rupees);

/// Fork: Tracker v2's Plan sheet — what a normal month leaves after
/// commitments, everyday spend and goals.
class PlanScreen extends ConsumerWidget {
  const PlanScreen({super.key});

  Future<void> _save(WidgetRef ref, PlanSettings s) =>
      ref.read(dbProvider).setPlanJson(s.toJson());

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(planResultProvider);
    final s = ref.watch(planSettingsProvider);
    final month = ref.watch(analysisMonthProvider);
    final theme = Theme.of(context);
    if (p == null) {
      return Scaffold(
        appBar: AppTopBar(title: const Tr('Plan')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    Widget row(
      String label,
      Money selected,
      Money used, {
      bool bold = false,
      String? note,
      VoidCallback? onTap,
    }) {
      final style = bold
          ? theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)
          : theme.textTheme.bodyMedium;
      return InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: style),
                    if (note != null)
                      Text(note, style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
              SizedBox(
                width: 80,
                child: Text(_n(selected), textAlign: TextAlign.right, style: style),
              ),
              SizedBox(
                width: 80,
                child: Text(_n(used), textAlign: TextAlign.right, style: style),
              ),
            ],
          ),
        ),
      );
    }

    String overrideNote(PlanLine l) => l.override == null
        ? tr('normalised · tap to set your own')
        : tr('your figure (normalised {0}) · tap to change', [_n(l.normalised)]);

    final after = p.afterCommitments;
    return Scaffold(
      appBar: AppTopBar(title: const Tr('Plan')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          MonthPicker(month: month),
          Card(
            margin: const EdgeInsets.symmetric(vertical: 8),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                p.freeHeadroom.isNegative
                    ? tr('Shortfall: {0} a month after goals and buffer', [
                        _n(-p.freeHeadroom),
                      ])
                    : tr('Free headroom: {0} a month after goals and buffer · '
                          '{1} a day', [
                        _n(p.freeHeadroom),
                        _n(p.headroomPerDay),
                      ]),
                style: theme.textTheme.titleMedium,
              ),
            ),
          ),
          Text(
            tr('Normalised = monthly average from {0} to {1} ({2} months).', [
              _monthFmt.format(p.windowStart),
              _monthFmt.format(p.month),
              '${p.windowMonths}',
            ]),
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          AppCard(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  child: Row(
                    children: [
                      const Expanded(child: SizedBox()),
                      SizedBox(
                        width: 80,
                        child: Text(
                          _monthFmt.format(p.month),
                          textAlign: TextAlign.right,
                          style: theme.textTheme.labelSmall,
                        ),
                      ),
                      SizedBox(
                        width: 80,
                        child: Text(
                          tr('In plan'),
                          textAlign: TextAlign.right,
                          style: theme.textTheme.labelSmall,
                        ),
                      ),
                    ],
                  ),
                ),
                row(
                  tr('Normal income'),
                  p.income,
                  p.income,
                  note: tr('tap to change'),
                  onTap: () => _editInputs(context, ref, s),
                ),
                row(
                  tr('Committed'),
                  p.committed.selected,
                  p.committed.used,
                  note: overrideNote(p.committed),
                  onTap: () => _override(context, ref, s, CategoryNature.committed),
                ),
                row(
                  tr('Everyday'),
                  p.everyday.selected,
                  p.everyday.used,
                  note: overrideNote(p.everyday),
                  onTap: () => _override(context, ref, s, CategoryNature.everyday),
                ),
                row(tr('Surplus before discretionary'), p.surplusSelected, p.surplusUsed, bold: true),
                row(
                  tr('Discretionary'),
                  p.discretionary.selected,
                  p.discretionary.used,
                  note: overrideNote(p.discretionary),
                  onTap: () =>
                      _override(context, ref, s, CategoryNature.discretionary),
                ),
                row(tr('Normalised savings'), p.savingsSelected, p.savingsUsed, bold: true),
                row(tr('Savings goals'), p.goalsNeed, p.goalsNeed),
                row(
                  tr('Safety buffer'),
                  p.buffer,
                  p.buffer,
                  note: tr('{0}% of income', [(s.bufferBps / 100).toStringAsFixed(0)]),
                  onTap: () => _editInputs(context, ref, s),
                ),
                row(tr('Free headroom'), p.leftThisMonth, p.freeHeadroom, bold: true),
              ],
            ),
          ),
          _header(theme, tr('New commitments'), onAdd: () async {
            final c = await _commitmentDialog(context);
            if (c != null) await _save(ref, s.copyWith(commitments: [...s.commitments, c]));
          }),
          AppCard(
            child: Column(
              children: [
                for (var i = 0; i < s.commitments.length; i++)
                  AppListTile(
                    title: Text(s.commitments[i].name),
                    subtitle: Text(
                      s.commitments[i].monthly.isZero
                          ? tr('Type a monthly cost to see what is left')
                          : after[i].isNegative
                          ? tr('Over by {0}', [_n(-after[i])])
                          : tr('Affordable · {0} left', [_n(after[i])]),
                    ),
                    trailing: Text(_n(s.commitments[i].monthly)),
                    onTap: () async {
                      final c = await _commitmentDialog(context, existing: s.commitments[i]);
                      if (c == null) return;
                      final list = [...s.commitments];
                      if (c.name.isEmpty) {
                        list.removeAt(i);
                      } else {
                        list[i] = c;
                      }
                      await _save(ref, s.copyWith(commitments: list));
                    },
                  ),
              ],
            ),
          ),
          _header(theme, tr('Savings goals'), onAdd: () async {
            final g = await _goalDialog(context);
            if (g != null) await _save(ref, s.copyWith(goals: [...s.goals, g]));
          }),
          AppCard(
            child: Column(
              children: [
                for (var i = 0; i < p.goals.length; i++)
                  AppListTile(
                    title: Text(p.goals[i].goal.name),
                    subtitle: Text(
                      [
                        tr('{0} of {1} saved', [
                          _n(p.goals[i].goal.saved),
                          _n(p.goals[i].goal.target),
                        ]),
                        if (p.goals[i].goal.targetDate != null)
                          tr('by {0} · {1} months', [
                            _dateFmt.format(p.goals[i].goal.targetDate!),
                            '${p.goals[i].monthsLeft}',
                          ])
                        else
                          tr('no target date'),
                      ].join(' · '),
                    ),
                    trailing: Text(tr('{0}/mo', [_n(p.goals[i].monthlyNeed)])),
                    onTap: () async {
                      final g = await _goalDialog(context, existing: s.goals[i]);
                      if (g == null) return;
                      final list = [...s.goals];
                      if (g.name.isEmpty) {
                        list.removeAt(i);
                      } else {
                        list[i] = g;
                      }
                      await _save(ref, s.copyWith(goals: list));
                    },
                  ),
              ],
            ),
          ),
          _header(theme, tr('Categories by nature')),
          AppCard(
            child: Column(
              children: [
                for (final c in p.byCategory)
                  if (c.selected.isPositive || c.average.isPositive)
                    AppListTile(
                      dense: true,
                      title: Text(c.name),
                      subtitle: Text(natureLabel(c.nature)),
                      trailing: Text(
                        tr('{0} · avg {1}', [_n(c.selected), _n(c.average)]),
                      ),
                      onTap: () => _pickNature(context, ref, c.name),
                    ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _header(ThemeData theme, String text, {VoidCallback? onAdd}) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 24, 0, 8),
    child: Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        if (onAdd != null)
          IconButton(
            tooltip: tr('Add'),
            icon: const AppIcon(Icons.add_rounded),
            onPressed: onAdd,
          ),
      ],
    ),
  );

  Future<void> _editInputs(BuildContext context, WidgetRef ref, PlanSettings s) async {
    final income = TextEditingController(text: s.normalIncome.rupees.toStringAsFixed(0));
    final months = TextEditingController(text: '${s.averageMonths}');
    final buffer = TextEditingController(text: (s.bufferBps / 100).toStringAsFixed(0));
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Tr('Plan inputs'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: income,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: tr('Normal monthly income')),
            ),
            TextField(
              controller: months,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: tr('Average over (months)')),
            ),
            TextField(
              controller: buffer,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: tr('Safety buffer (% of income)')),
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
    );
    if (ok != true) return;
    await _save(
      ref,
      s.copyWith(
        normalIncome: Money.tryParse(income.text.trim()) ?? s.normalIncome,
        averageMonths: int.tryParse(months.text.trim())?.clamp(1, 24) ?? s.averageMonths,
        bufferBps: ((double.tryParse(buffer.text.trim()) ?? s.bufferBps / 100) * 100)
            .round()
            .clamp(0, 10000),
      ),
    );
  }

  Future<void> _override(
    BuildContext context,
    WidgetRef ref,
    PlanSettings s,
    CategoryNature nature,
  ) async {
    final current = s.overrides[nature.name];
    final controller = TextEditingController(
      text: current == null ? '' : current.rupees.toStringAsFixed(0),
    );
    final result = await showAppDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(natureLabel(nature)),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: tr('Your monthly figure'),
            helperText: tr('Blank = use the normalised average'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Tr('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Tr('Save'),
          ),
        ],
      ),
    );
    if (result == null) return;
    final value = Money.tryParse(result.trim());
    final map = {...s.overrides};
    if (result.trim().isEmpty || value == null) {
      map.remove(nature.name);
    } else {
      map[nature.name] = value;
    }
    await _save(ref, s.copyWith(overrides: map));
  }

  Future<void> _pickNature(BuildContext context, WidgetRef ref, String name) async {
    final cats = ref.read(everyCategoryProvider).valueOrNull ?? const <CategoryRow>[];
    final match = cats.where((c) => c.name == name).toList();
    if (match.isEmpty) return;
    final picked = await showAppDialog<CategoryNature>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(name),
        children: [
          for (final n in CategoryNature.values)
            SimpleDialogOption(
              onPressed: () => Navigator.of(dialogContext).pop(n),
              child: Text(natureLabel(n)),
            ),
        ],
      ),
    );
    if (picked == null) return;
    for (final c in match) {
      await ref.read(dbProvider).setCategoryNature(c.id, picked);
    }
  }
}

/// Add or edit a commitment. An empty name on save means delete.
Future<PlanCommitment?> _commitmentDialog(
  BuildContext context, {
  PlanCommitment? existing,
}) async {
  final name = TextEditingController(text: existing?.name);
  final amount = TextEditingController(
    text: existing == null ? '' : existing.monthly.rupees.toStringAsFixed(0),
  );
  final result = await showAppDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(existing == null ? tr('New commitment') : tr('Commitment')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(controller: name, decoration: InputDecoration(labelText: tr('Name'))),
          TextField(
            controller: amount,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(labelText: tr('Monthly cost')),
          ),
        ],
      ),
      actions: [
        if (existing != null)
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('delete'),
            child: const Tr('Delete'),
          ),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Tr('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop('save'),
          child: const Tr('Save'),
        ),
      ],
    ),
  );
  if (result == null) return null;
  if (result == 'delete') {
    return const PlanCommitment(name: '', monthly: Money.zero());
  }
  if (name.text.trim().isEmpty) return null;
  return PlanCommitment(
    name: name.text.trim(),
    monthly: Money.tryParse(amount.text.trim()) ?? const Money.zero(),
  );
}

/// Add or edit a goal. An empty name on save means delete.
Future<PlanGoal?> _goalDialog(BuildContext context, {PlanGoal? existing}) async {
  final name = TextEditingController(text: existing?.name);
  final target = TextEditingController(
    text: existing == null ? '' : existing.target.rupees.toStringAsFixed(0),
  );
  final saved = TextEditingController(
    text: existing == null ? '' : existing.saved.rupees.toStringAsFixed(0),
  );
  DateTime? date = existing?.targetDate;
  final result = await showAppDialog<String>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(existing == null ? tr('New goal') : tr('Goal')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: name, decoration: InputDecoration(labelText: tr('Name'))),
            TextField(
              controller: target,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: tr('Target')),
            ),
            TextField(
              controller: saved,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: tr('Saved so far')),
            ),
            AppListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                date == null
                    ? tr('No target date')
                    : tr('By {0}', [_dateFmt.format(date!)]),
              ),
              trailing: const AppIcon(Icons.calendar_today_outlined),
              onTap: () async {
                final picked = await showDatePicker(
                  context: context,
                  initialDate: date ?? DateTime.now().add(const Duration(days: 365)),
                  firstDate: DateTime(2020),
                  lastDate: DateTime(2100),
                );
                if (picked != null) setState(() => date = picked);
              },
            ),
          ],
        ),
        actions: [
          if (existing != null)
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop('delete'),
              child: const Tr('Delete'),
            ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Tr('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop('save'),
            child: const Tr('Save'),
          ),
        ],
      ),
    ),
  );
  if (result == null) return null;
  if (result == 'delete') {
    return const PlanGoal(name: '', target: Money.zero());
  }
  final t = Money.tryParse(target.text.trim());
  if (name.text.trim().isEmpty || t == null) return null;
  return PlanGoal(
    name: name.text.trim(),
    target: t,
    saved: Money.tryParse(saved.text.trim()) ?? const Money.zero(),
    targetDate: date,
  );
}

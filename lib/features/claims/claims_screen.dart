import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/l10n/l10n.dart';
import '../../core/money.dart';
import '../../core/widgets/app_surfaces.dart';
import '../../data/database.dart';
import '../../data/providers.dart';
import '../../data/tables.dart';
import 'claim_math.dart';
import 'claims_providers.dart';

final _day = DateFormat('EEE d MMM');
final _date = DateFormat('d MMM yyyy');

String _amount(Money m) => MoneyFormat.bare(m);

/// Fork: the claim tracker — To submit, Submitted, Received.
///
/// Replaces Tracker v2's Claims sheet. Claims come from the transactions
/// themselves (claimable flag or category), so nothing is copied by hand;
/// each trip's Nol fare follows its location (see claim_math.dart).
class ClaimsScreen extends ConsumerStatefulWidget {
  const ClaimsScreen({super.key});

  @override
  ConsumerState<ClaimsScreen> createState() => _ClaimsScreenState();
}

class _ClaimsScreenState extends ConsumerState<ClaimsScreen> {
  final _selected = <int>{};

  @override
  void initState() {
    super.initState();
    // After "Clear all data" the places are gone; put the defaults back.
    Future.microtask(() => ref.read(dbProvider).seedClaimDefaults());
  }

  void _snack(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  Future<void> _copy(List<ClaimItem> items) async {
    await Clipboard.setData(ClipboardData(text: erpLines(items)));
    _snack(tr('Copied {0} lines for ERPNext', [
      '${items.length + items.where((i) => !i.nol.isZero).length}',
    ]));
  }

  Future<void> _submit(List<ClaimItem> chosen) async {
    final controller = TextEditingController();
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Tr('Mark submitted'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr('{0} items · {1}', [
                '${chosen.length}',
                _amount(claimTotal(chosen)),
              ]),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(
                labelText: tr('ERPNext reference (optional)'),
                hintText: 'HR-EXP-2026-00091',
              ),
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
            child: const Tr('Submit'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ref
        .read(dbProvider)
        .submitClaims(
          [for (final i in chosen) i.transaction.id],
          reference: controller.text,
        );
    setState(_selected.clear);
    _snack(tr('{0} items marked submitted', ['${chosen.length}']));
  }

  Future<void> _setLocation(List<int> ids) async {
    final locations = (ref.read(claimLocationsProvider).valueOrNull ?? [])
        .where((l) => !l.isArchived)
        .toList();
    final picked = await _pickLocation(context, locations);
    if (picked == null) return;
    await ref
        .read(dbProvider)
        .setClaimLocation(ids, picked.isUnmarked ? null : picked.id);
    setState(_selected.clear);
  }

  Future<void> _importFromTracker() async {
    final FilePickerResult? picked;
    try {
      picked = await FilePicker.platform.pickFiles(withData: true);
    } catch (e) {
      _snack(tr("Couldn't open a file: {0}", [e]));
      return;
    }
    final bytes = picked?.files.single.bytes;
    if (bytes == null) return;
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      final rows = (decoded is Map ? decoded['claims'] : decoded) as List;
      final result = await ref
          .read(dbProvider)
          .importClaimStatus([
            for (final r in rows.whereType<Map>()) r.cast<String, Object?>(),
          ]);
      _snack(tr('{0} claims updated · {1} skipped', [
        '${result.applied}',
        '${result.skipped}',
      ]));
    } catch (e) {
      _snack(tr('Not a claim file: {0}', [e]));
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = ref.watch(claimItemsProvider);
    final batches = ref.watch(claimBatchesProvider).valueOrNull ?? const [];
    final toSubmit = items
            ?.where((i) => i.status == ClaimStatus.none)
            .toList() ??
        const <ClaimItem>[];
    final submitted = items
            ?.where((i) => i.status == ClaimStatus.submitted)
            .toList() ??
        const <ClaimItem>[];
    final received = items
            ?.where((i) => i.status == ClaimStatus.received)
            .toList() ??
        const <ClaimItem>[];
    final chosen = toSubmit
        .where((i) => _selected.contains(i.transaction.id))
        .toList();

    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppTopBar(
          title: const Tr('Claims'),
          actions: [
            PopupMenuButton<String>(
              onSelected: (v) {
                if (v == 'places') context.push('/more/claims/places');
                if (v == 'import') _importFromTracker();
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'places',
                  child: Text(tr('Places and Nol fares')),
                ),
                PopupMenuItem(
                  value: 'import',
                  child: Text(tr('Import status from Tracker')),
                ),
              ],
            ),
          ],
          bottom: TabBar(
            tabs: [
              Tab(text: tr('To submit · {0}', ['${toSubmit.length}'])),
              Tab(text: tr('Submitted · {0}', ['${submitted.length}'])),
              Tab(text: tr('Received · {0}', ['${received.length}'])),
            ],
          ),
        ),
        body: items == null
            ? const Center(child: CircularProgressIndicator())
            : TabBarView(
                children: [
                  _ToSubmitTab(
                    items: toSubmit,
                    selected: _selected,
                    onToggle: (id) => setState(
                      () => _selected.contains(id)
                          ? _selected.remove(id)
                          : _selected.add(id),
                    ),
                    onSelectAll: (all) => setState(() {
                      _selected.clear();
                      if (all) {
                        _selected.addAll(toSubmit.map((i) => i.transaction.id));
                      }
                    }),
                  ),
                  _BatchTab(items: submitted, batches: batches, open: true),
                  _BatchTab(items: received, batches: batches, open: false),
                ],
              ),
        bottomNavigationBar: chosen.isEmpty
            ? null
            : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          tr('{0} selected · {1}', [
                            '${chosen.length}',
                            _amount(claimTotal(chosen)),
                          ]),
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                      ),
                      IconButton(
                        tooltip: tr('Set place'),
                        icon: const AppIcon(Icons.place_outlined),
                        onPressed: () => _setLocation(
                          [for (final i in chosen) i.transaction.id],
                        ),
                      ),
                      IconButton(
                        tooltip: tr('Copy for ERPNext'),
                        icon: const AppIcon(Icons.copy_rounded),
                        onPressed: () => _copy(chosen),
                      ),
                      const SizedBox(width: 4),
                      FilledButton(
                        onPressed: () => _submit(chosen),
                        child: const Tr('Submit'),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }
}

class _ToSubmitTab extends StatelessWidget {
  const _ToSubmitTab({
    required this.items,
    required this.selected,
    required this.onToggle,
    required this.onSelectAll,
  });

  final List<ClaimItem> items;
  final Set<int> selected;
  final ValueChanged<int> onToggle;
  final ValueChanged<bool> onSelectAll;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return const _Empty(text: 'Nothing waiting to be claimed.');
    }
    final allOn = items.every((i) => selected.contains(i.transaction.id));
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        _TotalCard(
          label: tr('To submit'),
          items: items,
          trailing: TextButton(
            onPressed: () => onSelectAll(!allOn),
            child: Text(allOn ? tr('Clear') : tr('Select all')),
          ),
        ),
        const SizedBox(height: 12),
        AppCard(
          child: Column(
            children: [
              for (var n = 0; n < items.length; n++) ...[
                if (n > 0) const Divider(height: 1),
                _ClaimTile(
                  item: items[n],
                  selected: selected.contains(items[n].transaction.id),
                  onSelect: () => onToggle(items[n].transaction.id),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Submitted or received claims, one card per batch.
class _BatchTab extends ConsumerWidget {
  const _BatchTab({
    required this.items,
    required this.batches,
    required this.open,
  });

  final List<ClaimItem> items;
  final List<ClaimBatchRow> batches;

  /// Submitted (true: can be marked received) or received.
  final bool open;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (items.isEmpty) {
      return _Empty(
        text: open ? 'No claims waiting for payment.' : 'No claims paid yet.',
      );
    }
    final byBatch = <int?, List<ClaimItem>>{};
    for (final i in items) {
      byBatch.putIfAbsent(i.batchId, () => []).add(i);
    }
    final batchById = {for (final b in batches) b.id: b};
    final order = byBatch.keys.toList()
      ..sort((a, b) {
        final da = batchById[a]?.submittedOn ?? DateTime(1900);
        final db = batchById[b]?.submittedOn ?? DateTime(1900);
        return db.compareTo(da);
      });
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        _TotalCard(label: open ? tr('Awaiting payment') : tr('Paid'), items: items),
        for (final key in order) ...[
          const SizedBox(height: 16),
          Builder(
            builder: (context) {
              final batch = batchById[key];
              final group = byBatch[key]!;
              final title = batch?.reference ?? tr('Claim without a reference');
              final when = batch == null
                  ? ''
                  : open
                  ? tr('submitted {0}', [_date.format(batch.submittedOn)])
                  : tr('paid {0}', [
                      _date.format(batch.receivedOn ?? batch.submittedOn),
                    ]);
              return AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  title,
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  tr('{0} items · {1}{2}', [
                                    '${group.length}',
                                    _amount(claimTotal(group)),
                                    when.isEmpty ? '' : ' · $when',
                                  ]),
                                  style: theme.textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: tr('Copy for ERPNext'),
                            icon: const AppIcon(Icons.copy_rounded),
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(text: erpLines(group)),
                              );
                              if (!context.mounted) return;
                              ScaffoldMessenger.of(context)
                                ..hideCurrentSnackBar()
                                ..showSnackBar(
                                  const SnackBar(content: Tr('Copied')),
                                );
                            },
                          ),
                          if (open && key != null)
                            TextButton(
                              onPressed: () => ref
                                  .read(dbProvider)
                                  .markClaimBatchReceived(key),
                              child: const Tr('Mark received'),
                            ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    for (var n = 0; n < group.length; n++) ...[
                      if (n > 0) const Divider(height: 1),
                      _ClaimTile(item: group[n]),
                    ],
                  ],
                ),
              );
            },
          ),
        ],
      ],
    );
  }
}

class _TotalCard extends StatelessWidget {
  const _TotalCard({required this.label, required this.items, this.trailing});

  final String label;
  final List<ClaimItem> items;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final nol = items.fold(const Money.zero(), (s, i) => s + i.nol);
    return AppCard(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label.toUpperCase(), style: theme.textTheme.labelSmall),
                  const SizedBox(height: 4),
                  Text(
                    _amount(claimTotal(items)),
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    tr('{0} items · Nol {1}', ['${items.length}', _amount(nol)]),
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

class _ClaimTile extends ConsumerWidget {
  const _ClaimTile({required this.item, this.selected, this.onSelect});

  final ClaimItem item;
  final bool? selected;
  final VoidCallback? onSelect;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final t = item.transaction;
    final who = (t.payee?.trim().isNotEmpty ?? false)
        ? t.payee!.trim()
        : (t.note?.trim().isNotEmpty ?? false)
        ? t.note!.trim()
        : null;
    final parts = <String>[
      _day.format(t.date),
      if (item.category?.nolApplies ?? false)
        item.location?.name ?? tr('Not marked'),
      if (item.capped) tr('capped'),
    ];
    return AppListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      leading: selected == null
          ? null
          : Checkbox(value: selected, onChanged: (_) => onSelect?.call()),
      title: Text(
        who == null
            ? (item.category?.name ?? tr('Expense'))
            : '${item.category?.name ?? tr('Expense')} · $who',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(parts.join(' · '), style: theme.textTheme.bodySmall),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            _amount(item.total),
            style: theme.textTheme.bodyLarge?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          if (!item.nol.isZero)
            Text(
              tr('incl. Nol {0}', [_amount(item.nol)]),
              style: theme.textTheme.bodySmall,
            ),
        ],
      ),
      onTap: () => showClaimSheet(context, ref, item),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Text(tr(text), textAlign: TextAlign.center),
    ),
  );
}

Future<ClaimLocationRow?> _pickLocation(
  BuildContext context,
  List<ClaimLocationRow> locations, {
  int? current,
}) => showAppDialog<ClaimLocationRow>(
  context: context,
  builder: (dialogContext) => SimpleDialog(
    title: const Tr('Where did the trip go?'),
    children: [
      for (final l in locations)
        SimpleDialogOption(
          onPressed: () => Navigator.of(dialogContext).pop(l),
          child: Row(
            children: [
              Expanded(child: Text(l.name)),
              if ((current == null && l.isUnmarked) || current == l.id)
                const AppIcon(Icons.check_rounded, size: 18),
            ],
          ),
        ),
    ],
  ),
);

/// One claim's details: claim or not, place, status. Also opened from the
/// transaction detail screen.
Future<void> showClaimSheet(
  BuildContext context,
  WidgetRef ref,
  ClaimItem item,
) async {
  final t = item.transaction;
  final db = ref.read(dbProvider);
  final locations = (ref.read(claimLocationsProvider).valueOrNull ?? [])
      .where((l) => !l.isArchived)
      .toList();
  await showAppSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) {
      final theme = Theme.of(sheetContext);
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              item.category?.name ?? tr('Claim'),
              style: theme.textTheme.titleLarge,
            ),
            Text(
              tr('{0} · claims {1}{2}', [
                _date.format(t.date),
                _amount(item.base),
                item.nol.isZero ? '' : ' + Nol ${_amount(item.nol)}',
              ]),
            ),
            const SizedBox(height: 12),
            if (item.category?.nolApplies ?? false)
              AppListTile(
                contentPadding: EdgeInsets.zero,
                leading: const AppIcon(Icons.place_outlined),
                title: Text(item.location?.name ?? tr('Not marked')),
                subtitle: const Tr('Decides the Nol fare'),
                onTap: () async {
                  final picked = await _pickLocation(
                    sheetContext,
                    locations,
                    current: t.claimLocationId,
                  );
                  if (picked == null) return;
                  await db.setTransactionClaim(
                    t.id,
                    claimable: t.claimable,
                    locationId: picked.isUnmarked ? null : picked.id,
                  );
                  if (sheetContext.mounted) Navigator.of(sheetContext).pop();
                },
              ),
            if (item.status != ClaimStatus.none)
              AppListTile(
                contentPadding: EdgeInsets.zero,
                leading: const AppIcon(Icons.undo_rounded),
                title: const Tr('Back to To submit'),
                onTap: () async {
                  await db.unsubmitClaims([t.id]);
                  if (sheetContext.mounted) Navigator.of(sheetContext).pop();
                },
              )
            else
              AppListTile(
                contentPadding: EdgeInsets.zero,
                leading: const AppIcon(Icons.block_rounded),
                title: const Tr("Don't claim this one"),
                onTap: () async {
                  await db.setTransactionClaim(
                    t.id,
                    claimable: false,
                    locationId: t.claimLocationId,
                  );
                  if (sheetContext.mounted) Navigator.of(sheetContext).pop();
                },
              ),
            AppListTile(
              contentPadding: EdgeInsets.zero,
              leading: const AppIcon(Icons.receipt_long_outlined),
              title: const Tr('Open transaction'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                context.push('/transaction/${t.id}');
              },
            ),
          ],
        ),
      );
    },
  );
}

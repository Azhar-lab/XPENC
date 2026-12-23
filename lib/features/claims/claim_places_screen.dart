import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/l10n/l10n.dart';
import '../../core/money.dart';
import '../../core/widgets/app_surfaces.dart';
import '../../data/database.dart';
import '../../data/providers.dart';
import 'claim_math.dart';
import 'claims_providers.dart';

final _date = DateFormat('d MMM yyyy');

/// Fork: the places work trips go to, each with its Metro Nol fare history.
class ClaimPlacesScreen extends ConsumerWidget {
  const ClaimPlacesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final locations = ref.watch(claimLocationsProvider).valueOrNull ?? [];
    final rates = ref.watch(nolRatesProvider).valueOrNull ?? [];
    final today = DateTime.now();
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppTopBar(title: const Tr('Places and Nol fares')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _addPlace(context, ref),
        icon: const AppIcon(Icons.add_rounded),
        label: const Tr('Add place'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
            child: Tr(
              'Each taxi claim adds the Metro Nol fare of its place on the '
              'trip date. A trip with no place uses "Not marked".',
              style: theme.textTheme.bodySmall,
            ),
          ),
          AppCard(
            child: Column(
              children: [
                for (var n = 0; n < locations.length; n++) ...[
                  if (n > 0) const Divider(height: 1),
                  AppListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                    title: Text(
                      locations[n].isArchived
                          ? tr('{0} (archived)', [locations[n].name])
                          : locations[n].name,
                    ),
                    subtitle: Text(
                      tr('Nol {0} today', [
                        MoneyFormat.bare(
                          nolFare(
                            locationId: locations[n].id,
                            unmarkedId: null,
                            date: today,
                            rates: rates,
                          ),
                        ),
                      ]),
                    ),
                    trailing: const AppIcon(Icons.chevron_right_rounded),
                    onTap: () => _openPlace(context, ref, locations[n]),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<String?> _askName(BuildContext context, String title, {String? initial}) {
    final controller = TextEditingController(text: initial);
    return showAppDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(labelText: tr('Name')),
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
  }

  Future<void> _addPlace(BuildContext context, WidgetRef ref) async {
    final name = await _askName(context, tr('New place'));
    if (name == null || name.trim().isEmpty) return;
    final db = ref.read(dbProvider);
    final id = await db.addClaimLocation(name);
    // Starts with the "Not marked" fare; change it on the place.
    await db.addNolRate(id, const Money(750), DateTime(2000));
  }

  Future<void> _openPlace(
    BuildContext context,
    WidgetRef ref,
    ClaimLocationRow place,
  ) async {
    await showAppSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _PlaceSheet(place: place, askName: _askName),
    );
  }
}

class _PlaceSheet extends ConsumerWidget {
  const _PlaceSheet({required this.place, required this.askName});

  final ClaimLocationRow place;
  final Future<String?> Function(BuildContext, String, {String? initial})
  askName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final db = ref.read(dbProvider);
    final rates =
        (ref.watch(nolRatesProvider).valueOrNull ?? [])
            .where((r) => r.locationId == place.id)
            .toList()
          ..sort((a, b) => b.effectiveFrom.compareTo(a.effectiveFrom));
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(place.name, style: theme.textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(tr('Nol fare history'), style: theme.textTheme.labelLarge),
          for (final r in rates)
            AppListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(MoneyFormat.bare(r.amount)),
              subtitle: Text(
                r.effectiveFrom.year <= 2000
                    ? tr('From the start')
                    : tr('From {0}', [_date.format(r.effectiveFrom)]),
              ),
              trailing: rates.length > 1
                  ? IconButton(
                      tooltip: tr('Remove'),
                      icon: const AppIcon(Icons.delete_outline_rounded),
                      onPressed: () => db.deleteNolRate(r.id),
                    )
                  : null,
            ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            icon: const AppIcon(Icons.add_rounded),
            label: const Tr('New fare from a date'),
            onPressed: () => _addFare(context, ref),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextButton(
                  onPressed: () async {
                    final name = await askName(
                      context,
                      tr('Rename'),
                      initial: place.name,
                    );
                    if (name == null || name.trim().isEmpty) return;
                    await db.renameClaimLocation(place.id, name);
                    if (context.mounted) Navigator.of(context).pop();
                  },
                  child: const Tr('Rename'),
                ),
              ),
              if (!place.isUnmarked)
                Expanded(
                  child: TextButton(
                    onPressed: () async {
                      await db.setClaimLocationArchived(
                        place.id,
                        !place.isArchived,
                      );
                      if (context.mounted) Navigator.of(context).pop();
                    },
                    child: Text(place.isArchived ? tr('Restore') : tr('Archive')),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _addFare(BuildContext context, WidgetRef ref) async {
    final amount = TextEditingController();
    var from = DateTime.now();
    final result = await showAppDialog<({Money amount, DateTime from})>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Tr('New Nol fare'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: amount,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(labelText: tr('Fare per trip')),
              ),
              const SizedBox(height: 8),
              AppListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('From {0}', [_date.format(from)])),
                trailing: const AppIcon(Icons.calendar_today_outlined),
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: from,
                    firstDate: DateTime(2020),
                    lastDate: DateTime(2100),
                  );
                  if (picked != null) setState(() => from = picked);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Tr('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final m = Money.tryParse(amount.text.trim());
                if (m == null || m.isNegative) return;
                Navigator.of(dialogContext).pop((amount: m, from: from));
              },
              child: const Tr('Save'),
            ),
          ],
        ),
      ),
    );
    if (result == null) return;
    await ref.read(dbProvider).addNolRate(place.id, result.amount, result.from);
  }
}

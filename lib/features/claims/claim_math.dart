import '../../core/money.dart';
import '../../data/currency_conversion.dart';
import '../../data/database.dart';
import '../../data/tables.dart';

/// Fork: how a work claim is worked out — the same rules as Tracker v2's
/// Claims sheet.
///
/// - A claim is an expense that is claimable: set on the transaction, or
///   else by its category's "claimable by default".
/// - Each claims its amount in the parent currency, up to the category's
///   cap (food: 20.00).
/// - Where the category says so (taxis), each trip also claims the Metro
///   Nol fare of its location on the trip date — the newest fare on or
///   before that date. A trip with no location uses the "Not marked" fare.

/// Whether [t] is a claim.
bool isClaim(TransactionRow t, CategoryRow? category) =>
    t.type == TxType.expense &&
    (t.claimable ?? (category?.claimDefault ?? false));

/// What [t] claims before any Nol: its amount, capped by the category.
Money claimBase(TransactionRow t, CategoryRow? category) {
  final amount = t.baseAmount;
  final cap = category?.claimCap;
  if (cap == null || amount <= cap) return amount;
  return cap;
}

/// The Nol fare for a trip to [locationId] on [date]; [unmarkedId] stands
/// in when the trip has no location. Zero when no fare applies yet.
Money nolFare({
  required int? locationId,
  required int? unmarkedId,
  required DateTime date,
  required List<NolRateRow> rates,
}) {
  final loc = locationId ?? unmarkedId;
  if (loc == null) return const Money.zero();
  NolRateRow? best;
  for (final r in rates) {
    if (r.locationId != loc || r.effectiveFrom.isAfter(date)) continue;
    if (best == null || !r.effectiveFrom.isBefore(best.effectiveFrom)) {
      best = r;
    }
  }
  return best?.amount ?? const Money.zero();
}

/// One claim line.
class ClaimItem {
  const ClaimItem({
    required this.transaction,
    required this.category,
    required this.location,
    required this.base,
    required this.nol,
  });

  final TransactionRow transaction;
  final CategoryRow? category;

  /// The trip's location, or null when not marked.
  final ClaimLocationRow? location;
  final Money base;
  final Money nol;

  Money get total => base + nol;
  ClaimStatus get status => transaction.claimStatus;
  int? get batchId => transaction.claimBatchId;
  bool get capped => base < transaction.baseAmount;
}

/// Every claim among [transactions], newest first.
List<ClaimItem> buildClaimItems({
  required List<TransactionRow> transactions,
  required Map<int, CategoryRow> categories,
  required List<ClaimLocationRow> locations,
  required List<NolRateRow> rates,
}) {
  final byId = {for (final l in locations) l.id: l};
  final unmarked = locations.where((l) => l.isUnmarked).firstOrNull?.id;
  final items = <ClaimItem>[];
  for (final t in transactions) {
    final c = t.categoryId == null ? null : categories[t.categoryId];
    if (!isClaim(t, c)) continue;
    items.add(
      ClaimItem(
        transaction: t,
        category: c,
        location: t.claimLocationId == null ? null : byId[t.claimLocationId],
        base: claimBase(t, c),
        nol: (c?.nolApplies ?? false)
            ? nolFare(
                locationId: t.claimLocationId,
                unmarkedId: unmarked,
                date: t.date,
                rates: rates,
              )
            : const Money.zero(),
      ),
    );
  }
  items.sort((a, b) {
    final d = b.transaction.date.compareTo(a.transaction.date);
    return d != 0 ? d : b.transaction.id.compareTo(a.transaction.id);
  });
  return items;
}

/// Sum of [items]' totals.
Money claimTotal(Iterable<ClaimItem> items) =>
    items.fold(const Money.zero(), (sum, i) => sum + i.total);

/// The ERPNext expense type for a claim line, as Azhar files them:
/// taxis under "Taxi Charges", food under "food Expenses", anything else
/// under its category name. The Nol fare goes on its own "Travel" line.
String erpExpenseType(CategoryRow? category) {
  final name = (category?.name ?? '').toLowerCase();
  if (name.startsWith('taxi')) return 'Taxi Charges';
  if (name.startsWith('food')) return 'food Expenses';
  return category?.name ?? 'Expense';
}

/// Tab-separated lines (date, expense type, amount, description) ready to
/// paste into the ERPNext expense table, oldest first, each Nol fare on its
/// own Travel line after its trip.
String erpLines(List<ClaimItem> items) {
  String day(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-${d.year}';
  String amt(Money m) => m.rupees.toStringAsFixed(2);
  final sorted = [...items]
    ..sort((a, b) => a.transaction.date.compareTo(b.transaction.date));
  final lines = <String>[];
  for (final i in sorted) {
    final t = i.transaction;
    final desc = (t.payee?.trim().isNotEmpty ?? false)
        ? t.payee!.trim()
        : (t.note?.trim() ?? '');
    lines.add('${day(t.date)}\t${erpExpenseType(i.category)}\t${amt(i.base)}\t$desc');
    if (!i.nol.isZero) {
      final where = i.location?.name ?? 'Not marked';
      lines.add('${day(t.date)}\tTravel\t${amt(i.nol)}\tMetro Nol ($where)');
    }
  }
  return lines.join('\n');
}

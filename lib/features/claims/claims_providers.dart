import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database.dart';
import '../../data/providers.dart';
import 'claim_math.dart';

final claimLocationsProvider = StreamProvider<List<ClaimLocationRow>>(
  (ref) => ref.watch(dbProvider).watchClaimLocations(),
);

final nolRatesProvider = StreamProvider<List<NolRateRow>>(
  (ref) => ref.watch(dbProvider).watchNolRates(),
);

final claimBatchesProvider = StreamProvider<List<ClaimBatchRow>>(
  (ref) => ref.watch(dbProvider).watchClaimBatches(),
);

final _claimCandidatesProvider = StreamProvider<List<TransactionRow>>(
  (ref) => ref.watch(dbProvider).watchClaimCandidates(),
);

final _allCategoriesProvider = StreamProvider<List<CategoryRow>>(
  (ref) => ref.watch(dbProvider).watchAllCategories(),
);

/// Every claim, newest first (see claim_math.dart). Null while loading.
final claimItemsProvider = Provider<List<ClaimItem>?>((ref) {
  final txs = ref.watch(_claimCandidatesProvider).valueOrNull;
  final cats = ref.watch(_allCategoriesProvider).valueOrNull;
  final locations = ref.watch(claimLocationsProvider).valueOrNull;
  final rates = ref.watch(nolRatesProvider).valueOrNull;
  if (txs == null || cats == null || locations == null || rates == null) {
    return null;
  }
  return buildClaimItems(
    transactions: txs,
    categories: {for (final c in cats) c.id: c},
    locations: locations,
    rates: rates,
  );
});

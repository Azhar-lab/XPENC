import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xpenc/core/money.dart';
import 'package:xpenc/data/database.dart';
import 'package:xpenc/data/tables.dart';
import 'package:xpenc/features/claims/claim_math.dart';

/// Fork, Phase 1 step 2: the claim tracker — same rules as Tracker v2's
/// Claims sheet (food capped at 20.00, Metro Nol per taxi by place and
/// date).
void main() {
  late AppDatabase db;
  late int bank;
  late int taxi;
  late int foodClaim;
  late int groceries;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    bank = (await db.watchAccounts().first).first.id;
    Future<int> cat(String name) => db.addCategory(
      name: name,
      kind: CategoryKind.expense,
      colorValue: 0,
      iconKey: 'other',
    );
    taxi = await cat('Taxi - Claimable');
    foodClaim = await cat('Food - Claimable');
    groceries = await cat('Groceries here');
    await db.seedClaimDefaults();
  });
  tearDown(() => db.close());

  Future<int> spend(int category, int fils, DateTime on) => db.addTransaction(
    type: TxType.expense,
    amount: Money(fils),
    accountId: bank,
    categoryId: category,
    date: on,
  );

  Future<List<ClaimItem>> items() async {
    final cats = {for (final c in await db.watchAllCategories().first) c.id: c};
    return buildClaimItems(
      transactions: await db.watchClaimCandidates().first,
      categories: cats,
      locations: await db.watchClaimLocations().first,
      rates: await db.watchNolRates().first,
    );
  }

  Future<int> place(String name) async =>
      (await db.watchClaimLocations().first).firstWhere((l) => l.name == name).id;

  test('the starting set-up: four places and the claimable categories', () async {
    final places = await db.watchClaimLocations().first;
    expect(places.map((p) => p.name), [
      'Al Quoz Industrial 4',
      'DIP 2',
      'Al Barsha 1',
      'Not marked',
    ]);
    expect(places.last.isUnmarked, isTrue);
    final cats = {for (final c in await db.watchAllCategories().first) c.id: c};
    expect(cats[taxi]!.claimDefault, isTrue);
    expect(cats[taxi]!.nolApplies, isTrue);
    expect(cats[foodClaim]!.claimCap, const Money(2000));
    expect(cats[groceries]!.claimDefault, isFalse);

    // Calling it again changes nothing.
    await db.seedClaimDefaults();
    expect((await db.watchClaimLocations().first).length, 4);
  });

  test('food is capped at 20.00; a taxi adds the Nol of its place and date',
      () async {
    await spend(foodClaim, 3550, DateTime(2026, 12, 2)); // 35.50 -> 20.00
    final early = await spend(taxi, 2750, DateTime(2026, 9, 1));
    final late = await spend(taxi, 2750, DateTime(2026, 12, 2));
    final dip = await spend(taxi, 4000, DateTime(2026, 12, 3));
    final unmarked = await spend(taxi, 1000, DateTime(2026, 12, 4));
    await spend(groceries, 9999, DateTime(2026, 12, 2)); // not a claim

    final alQuoz = await place('Al Quoz Industrial 4');
    await db.setClaimLocation([early, late], alQuoz);
    await db.setClaimLocation([dip], await place('DIP 2'));

    final byId = {for (final i in await items()) i.transaction.id: i};
    expect(byId.length, 5);
    expect(byId.values.firstWhere((i) => i.capped).base, const Money(2000));
    expect(byId[early]!.nol, const Money(750)); // before 21 Sep
    expect(byId[late]!.nol, const Money(300)); // from 21 Sep
    expect(byId[dip]!.nol, const Money(750));
    expect(byId[unmarked]!.nol, const Money(750)); // Not marked
    expect(byId[late]!.total, const Money(3050));
    expect(claimTotal(byId.values), const Money(2000 + 3500 + 3050 + 4750 + 1750));
  });

  test('an item can be left out, and any expense can be claimed', () async {
    final t = await spend(taxi, 2000, DateTime(2026, 12, 2));
    final g = await spend(groceries, 500, DateTime(2026, 12, 2));
    await db.setTransactionClaim(t, claimable: false, locationId: null);
    await db.setTransactionClaim(g, claimable: true, locationId: null);
    final ids = {for (final i in await items()) i.transaction.id};
    expect(ids, {g});
  });

  test('submit, receive, and send back', () async {
    final a = await spend(taxi, 2000, DateTime(2026, 12, 2));
    final b = await spend(foodClaim, 1500, DateTime(2026, 12, 2));
    final batch = await db.submitClaims([a, b], reference: ' HR-EXP-1 ');

    var all = await items();
    expect(all.every((i) => i.status == ClaimStatus.submitted), isTrue);
    expect((await db.watchClaimBatches().first).single.reference, 'HR-EXP-1');

    await db.markClaimBatchReceived(batch, on: DateTime(2026, 12, 20));
    all = await items();
    expect(all.every((i) => i.status == ClaimStatus.received), isTrue);

    await db.unsubmitClaims([a]);
    all = await items();
    expect(
      all.firstWhere((i) => i.transaction.id == a).status,
      ClaimStatus.none,
    );
    // The batch still holds b, so it stays.
    expect(await db.watchClaimBatches().first, hasLength(1));
    await db.unsubmitClaims([b]);
    expect(await db.watchClaimBatches().first, isEmpty);
  });

  test('status imported from Tracker v2, batched by reference', () async {
    final a = await spend(taxi, 2000, DateTime(2026, 11, 12));
    final b = await spend(taxi, 2000, DateTime(2026, 11, 13));
    final c = await spend(foodClaim, 1000, DateTime(2026, 12, 9));
    final result = await db.importClaimStatus([
      {'ref': a, 'status': 'submitted', 'reference': 'HR-EXP-2026-00091', 'location': 'dip 2'},
      {'ref': '$b', 'status': 'submitted', 'reference': 'HR-EXP-2026-00091'},
      {'ref': c, 'status': 'none'},
      {'ref': 999999, 'status': 'received'},
    ]);
    expect(result, (applied: 3, skipped: 1));
    final batches = await db.watchClaimBatches().first;
    expect(batches.single.reference, 'HR-EXP-2026-00091');
    final byId = {for (final i in await items()) i.transaction.id: i};
    expect(byId[a]!.batchId, batches.single.id);
    expect(byId[b]!.batchId, batches.single.id);
    expect(byId[a]!.location?.name, 'DIP 2');
    expect(byId[c]!.status, ClaimStatus.none);
  });

  test('ERPNext lines put each Nol fare on its own Travel line', () async {
    final t = await spend(taxi, 2750, DateTime(2026, 12, 2));
    await spend(foodClaim, 2500, DateTime(2026, 12, 1));
    await db.setClaimLocation([t], await place('DIP 2'));
    expect(
      erpLines(await items()),
      '01-12-2026\tfood Expenses\t20.00\t\n'
      '02-12-2026\tTaxi Charges\t27.50\t\n'
      '02-12-2026\tTravel\t7.50\tMetro Nol (DIP 2)',
    );
  });

  test('claims survive a backup and restore', () async {
    final t = await spend(taxi, 2000, DateTime(2026, 12, 2));
    await db.setClaimLocation([t], await place('DIP 2'));
    await db.submitClaims([t], reference: 'R1');
    final dump = jsonDecode(jsonEncode(await db.exportAll()))
        as Map<String, dynamic>;

    final fresh = AppDatabase(NativeDatabase.memory());
    addTearDown(fresh.close);
    await fresh.importAll(dump);
    final places = await fresh.watchClaimLocations().first;
    expect(places, hasLength(4));
    final batches = await fresh.watchClaimBatches().first;
    expect(batches.single.reference, 'R1');
    final restored = (await fresh.watchClaimCandidates().first).single;
    expect(restored.claimStatus, ClaimStatus.submitted);
    expect(
      places.firstWhere((p) => p.id == restored.claimLocationId).name,
      'DIP 2',
    );
  });

  test('a backup without claim tables gets the starting set-up', () async {
    final dump = jsonDecode(jsonEncode(await db.exportAll()))
        as Map<String, dynamic>
      ..remove('claimLocations')
      ..remove('nolRates')
      ..remove('claimBatches');
    final fresh = AppDatabase(NativeDatabase.memory());
    addTearDown(fresh.close);
    await fresh.importAll(dump);
    expect(await fresh.watchClaimLocations().first, hasLength(4));
    expect(await fresh.watchNolRates().first, hasLength(5));
  });
}

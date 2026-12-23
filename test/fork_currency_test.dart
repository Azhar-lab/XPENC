import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xpenc/core/fx/rate_service.dart';
import 'package:xpenc/core/money.dart';
import 'package:xpenc/data/currency_conversion.dart';
import 'package:xpenc/data/database.dart';
import 'package:xpenc/data/tables.dart';

/// Fork, Phase 1 step 1: changing an account's currency after it has
/// history (re-label), hand-set transaction rates, and the buy-rate spread.
/// The parent currency in a fresh test database is INR, so USD plays the
/// foreign currency here.
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<int> account(String name, {String? currency, int opening = 0}) =>
      db.addAccount(
        name: name,
        type: AccountType.bank,
        colorValue: 0xFF000000,
        iconKey: 'bank',
        openingBalance: Money(opening),
        currencyCode: currency,
      );

  Future<AccountRow> row(int id) =>
      (db.select(db.accounts)..where((a) => a.id.equals(id))).getSingle();

  Future<TransactionRow> tx(int id) =>
      (db.select(db.transactions)..where((t) => t.id.equals(id))).getSingle();

  Future<int> food() async =>
      (await db.watchCategories(CategoryKind.expense).first).first.id;

  Future<void> usd(int micros, DateTime at) => db.addCurrencyRate(
    currencyCode: 'USD',
    rateToBaseMicros: micros,
    effectiveAt: at,
  );

  group('re-label an account with history', () {
    test('amounts stay, currency changes, each takes its date\'s rate',
        () async {
      final bank = await account('Federal', opening: 100000); // 1,000.00
      final f = await food();
      final a = await db.addTransaction(
        type: TxType.expense,
        amount: const Money(2000),
        accountId: bank,
        categoryId: f,
        date: DateTime(2026, 11, 3),
      );
      final b = await db.addTransaction(
        type: TxType.expense,
        amount: const Money(3000),
        accountId: bank,
        categoryId: f,
        date: DateTime(2026, 12, 3),
      );
      await usd(80000000, DateTime(2026, 11, 1));
      await usd(85000000, DateTime(2026, 12, 1));

      final n = await db.setAccountCurrency(bank, 'USD');

      expect(n, 2);
      expect((await row(bank)).currencyCode, 'USD');
      expect((await row(bank)).currentBalance, const Money(95000));
      final ta = await tx(a);
      expect(ta.currencyCode, 'USD');
      expect(ta.amount, const Money(2000));
      expect(ta.fxRateToBaseMicros, 80000000);
      expect((await tx(b)).fxRateToBaseMicros, 85000000);
    });

    test('a missing rate refuses and changes nothing', () async {
      final bank = await account('Federal');
      await db.addTransaction(
        type: TxType.expense,
        amount: const Money(500),
        accountId: bank,
        categoryId: await food(),
        date: DateTime(2026, 12, 3),
      );
      await expectLater(
        db.setAccountCurrency(bank, 'USD'),
        throwsArgumentError,
      );
      expect((await row(bank)).currencyCode, isNull);
    });

    test('a rate set by hand survives a re-label back and forth', () async {
      await usd(80000000, DateTime(2026, 1, 1));
      final bank = await account('USD bank', currency: 'USD');
      final t = await db.addTransaction(
        type: TxType.expense,
        amount: const Money(1000),
        accountId: bank,
        categoryId: await food(),
        date: DateTime(2026, 12, 3),
      );
      await db.setTransactionFx(t, rateToBaseMicros: 81500000);
      expect((await tx(t)).fxRateManual, isTrue);

      // Re-labelling to the same currency is a no-op.
      expect(await db.setAccountCurrency(bank, 'USD'), 0);
      expect((await tx(t)).fxRateToBaseMicros, 81500000);

      // To the parent currency: no rate at all.
      await db.setAccountCurrency(bank, null);
      final back = await tx(t);
      expect(back.currencyCode, isNull);
      expect(back.fxRateToBaseMicros, isNull);
    });

    test('a transfer into the account keeps the amount that arrived',
        () async {
      await usd(80000000, DateTime(2026, 1, 1));
      final from = await account('ADCB', opening: 1000000);
      final to = await account('Federal');
      final t = await db.addTransaction(
        type: TxType.transfer,
        amount: const Money(40000),
        accountId: from,
        toAccountId: to,
        date: DateTime(2026, 12, 3),
      );

      await db.setAccountCurrency(to, 'USD');

      final moved = await tx(t);
      expect(moved.currencyCode, isNull);
      expect(moved.toCurrencyCode, 'USD');
      expect(moved.toAmount, const Money(40000));
      expect(moved.toFxRateToBaseMicros, 80000000);
      expect((await row(to)).currentBalance, const Money(40000));
      expect((await row(from)).currentBalance, const Money(960000));
    });

    test('a linked card cannot set its own currency', () async {
      final bank = await account('ADCB');
      final card = await db.addAccount(
        name: 'Titanium',
        type: AccountType.card,
        cardKind: CardKind.debit,
        linkedAccountId: bank,
        colorValue: 0,
        iconKey: 'card',
        openingBalance: const Money.zero(),
      );
      await usd(80000000, DateTime(2026, 1, 1));
      await expectLater(
        db.setAccountCurrency(card, 'USD'),
        throwsArgumentError,
      );
    });
  });

  group('transaction rates by hand', () {
    test('the amount received moves the receiving balance', () async {
      await usd(80000000, DateTime(2026, 1, 1));
      final from = await account('ADCB', opening: 1000000);
      final to = await account('USD bank', currency: 'USD');
      final t = await db.addTransaction(
        type: TxType.transfer,
        amount: const Money(80000), // 800.00 INR
        accountId: from,
        toAccountId: to,
        date: DateTime(2026, 12, 3),
      );
      // At 80 INR per USD, 10.00 USD arrived.
      expect((await row(to)).currentBalance, const Money(1000));

      await db.setTransactionFx(t, toAmount: const Money(985));

      expect((await row(to)).currentBalance, const Money(985));
      expect((await row(from)).currentBalance, const Money(920000));
      expect((await tx(t)).fxRateManual, isTrue);
    });

    test('a parent-currency transaction has no rate to set', () async {
      final bank = await account('ADCB');
      final t = await db.addTransaction(
        type: TxType.expense,
        amount: const Money(100),
        accountId: bank,
        categoryId: await food(),
        date: DateTime(2026, 12, 3),
      );
      await expectLater(
        db.setTransactionFx(t, rateToBaseMicros: 1000000),
        throwsArgumentError,
      );
    });
  });

  group('fetched rates', () {
    test('a missing rate is fetched before a transaction is refused',
        () async {
      final calls = <String>[];
      db.rateFetcher = (code, from, to) async {
        calls.add(code);
        await db.addCurrencyRate(
          currencyCode: code,
          rateToBaseMicros: 82000000,
          effectiveAt: DateTime(to.year, to.month, to.day),
          isFetched: true,
        );
      };
      final bank = await account('USD bank', currency: 'USD');
      final t = await db.addTransaction(
        type: TxType.expense,
        amount: const Money(100),
        accountId: bank,
        categoryId: await food(),
        date: DateTime(2026, 12, 3, 10),
      );
      expect(calls, ['USD']);
      expect((await tx(t)).fxRateToBaseMicros, 82000000);
      expect(
        await db.fetchedRateDays(
          'USD',
          DateTime(2026, 12, 1),
          DateTime(2026, 12, 5),
        ),
        {DateTime(2026, 12, 3)},
      );
    });

    test('parseRateRow reads a Frankfurter record and nothing else', () {
      final row = {
        'date': '2026-12-01',
        'base': 'INR',
        'quote': 'AED',
        'rate': 0.0431,
      };
      expect(
        parseRateRow(row, base: 'INR', quote: 'AED'),
        (day: DateTime(2026, 12, 1), micros: 43100),
      );
      expect(parseRateRow(row, base: 'USD', quote: 'AED'), isNull);
      expect(
        parseRateRow({...row, 'rate': 0}, base: 'INR', quote: 'AED'),
        isNull,
      );
      expect(parseRateRow('nope', base: 'INR', quote: 'AED'), isNull);
    });
  });

  group('buy rate', () {
    test('spreads round-trip and skip junk', () {
      expect(parseFxSpreads('INR:150, usd:0,bad,XX:5,EUR:99999'), {
        'INR': 150,
        'USD': 0,
      });
      expect(formatFxSpreads({'USD': 0, 'INR': 150}), 'INR:150,USD:0');
      expect(buyRateMicros(1000000, 150), 985000);
    });

    test('net worth values a foreign balance at the buy rate', () async {
      await usd(80000000, DateTime(2020, 1, 1));
      await account('USD wallet', currency: 'USD', opening: 10000); // $100
      final before = await db.watchNetWorth().first;
      await db.setFxSpread('USD', 250); // 2.5%
      final after = await db.watchNetWorth().first;
      // Cash starts at zero in a fresh database; $100 at 80 = 8,000.00,
      // at 78 (2.5% below) = 7,800.00.
      expect(after.paise - before.paise, -20000);
    });
  });

  test('settings carry the new columns with their defaults', () async {
    final s = await db.getSettings();
    expect(s.fxSpreads, '');
    expect(s.autoFetchRates, isTrue);
    expect(s.lastRateFetchAt, isNull);
    await db.markRatesFetched(DateTime(2026, 12, 23));
    expect((await db.getSettings()).lastRateFetchAt, DateTime(2026, 12, 23));
    // Value import keeps drift's companion helpers in use for analyzers.
    expect(const Value(1).present, isTrue);
  });
}

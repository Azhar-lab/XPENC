import '../core/money.dart';
import 'database.dart';

/// [CurrencyRates.rateToBaseMicros] and [Transactions.fxRateToBaseMicros]
/// are both scaled by this so the rate is an exact integer, never a
/// `double` — the same rule [Money] itself follows.
const currencyRateScale = 1000000;

/// Converts [amount] (in some other currency) into the parent currency
/// using [rateToBaseMicros] — units of parent per 1 unit of that currency,
/// scaled by [currencyRateScale].
Money convertUsingRate(Money amount, int rateToBaseMicros) =>
    Money((amount.paise * rateToBaseMicros) ~/ currencyRateScale);

/// A transaction's value in the parent currency — computed, never stored
/// redundantly. Every Reports/Stats/Budget total that must stay stable
/// after a rate changes later (the "snapshot" design decision) folds over
/// this instead of raw [TransactionRow.amount].
extension TransactionBaseValue on TransactionRow {
  Money get baseAmount => currencyCode == null
      ? amount
      : convertUsingRate(amount, fxRateToBaseMicros!);
}

// ── Fork: buy-rate spread ──────────────────────────────────────────────────

/// Parses `Settings.fxSpreads` ("INR:150,USD:0") into code → basis points.
/// Unreadable parts are skipped.
Map<String, int> parseFxSpreads(String raw) {
  final out = <String, int>{};
  for (final part in raw.split(',')) {
    final pieces = part.trim().split(':');
    if (pieces.length != 2) continue;
    final code = pieces[0].trim().toUpperCase();
    final bps = int.tryParse(pieces[1].trim());
    if (code.length != 3 || bps == null || bps < 0 || bps >= 10000) continue;
    out[code] = bps;
  }
  return out;
}

/// The reverse of [parseFxSpreads], codes in alphabetical order.
String formatFxSpreads(Map<String, int> spreads) {
  final codes = spreads.keys.toList()..sort();
  return [for (final c in codes) '$c:${spreads[c]}'].join(',');
}

/// The buy rate: [midMicros] less [spreadBps] basis points. What a bank
/// would give in the parent currency for one unit of the foreign one.
int buyRateMicros(int midMicros, int spreadBps) =>
    (midMicros * (10000 - spreadBps)) ~/ 10000;

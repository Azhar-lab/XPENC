import 'dart:convert';
import 'dart:io';

import '../../data/currency_conversion.dart';
import '../../data/database.dart';

/// Fork: daily exchange rates from Frankfurter (api.frankfurter.dev, free,
/// no key, history back to 1992, sourced from central banks).
///
/// The only place the fork reaches the network (see
/// test/no_network_test.dart). It only ever asks for rates: nothing about
/// the user's money leaves the phone. Rates are stored in the database's
/// own history (`CurrencyRates`, `isFetched` = true), so everything keeps
/// working offline and a back-dated transaction finds its day's rate.
///
/// Rates are mid-market. The buy rate used for balances is applied on top,
/// per currency (`Settings.fxSpreads`, see `buyRateMicros`).
class RateService {
  RateService(this.db, {HttpClient Function()? client})
    : _client = client ?? HttpClient.new;

  final AppDatabase db;
  final HttpClient Function() _client;

  static const host = 'api.frankfurter.dev';

  /// Fetches and stores the daily rate of [code] against the parent
  /// currency for every published day from [from] to [to]. Days already
  /// fetched are skipped. Returns how many days were added.
  Future<int> fetchRange(String code, DateTime from, DateTime to) async {
    final parent = (await db.getSettings()).currencyCode;
    if (code == parent) return 0;
    final have = await db.fetchedRateDays(code, from, to);
    final uri = Uri.https(host, '/v2/rates', {
      'base': code,
      'quotes': parent,
      'from': _day(from),
      'to': _day(to),
    });
    final rows = await _getJson(uri);
    var added = 0;
    for (final row in rows) {
      final parsed = parseRateRow(row, base: code, quote: parent);
      if (parsed == null) continue;
      if (have.contains(parsed.day)) continue;
      await db.addCurrencyRate(
        currencyCode: code,
        rateToBaseMicros: parsed.micros,
        effectiveAt: parsed.day,
        isFetched: true,
      );
      have.add(parsed.day);
      added++;
    }
    return added;
  }

  /// Brings every currency in use up to today, at most once a day unless
  /// [force]. Never throws: no network just means no new rates this time.
  Future<int> refresh({bool force = false}) async {
    final settings = await db.getSettings();
    if (!settings.autoFetchRates && !force) return 0;
    final now = DateTime.now();
    final last = settings.lastRateFetchAt;
    if (!force &&
        last != null &&
        last.year == now.year &&
        last.month == now.month &&
        last.day == now.day) {
      return 0;
    }
    var added = 0;
    var ok = true;
    for (final code in await db.currenciesInUse()) {
      try {
        added += await fetchRange(
          code,
          now.subtract(const Duration(days: 10)),
          now,
        );
      } catch (_) {
        ok = false;
      }
    }
    if (ok) await db.markRatesFetched(now);
    return added;
  }

  Future<List<Object?>> _getJson(Uri uri) async {
    final client = _client()..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) {
        throw HttpException('Rate service: HTTP ${response.statusCode}', uri: uri);
      }
      final decoded = jsonDecode(body);
      if (decoded is List) return decoded;
      if (decoded is Map) return [decoded];
      return const [];
    } finally {
      client.close(force: true);
    }
  }

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

/// One Frankfurter rate record — `{"date": "2026-12-01", "base": "INR",
/// "quote": "AED", "rate": 0.0431}` — as a midnight date and a rate scaled
/// by [currencyRateScale]. Null for anything else (the identity record,
/// another pair, a missing or non-positive rate).
({DateTime day, int micros})? parseRateRow(
  Object? row, {
  required String base,
  required String quote,
}) {
  if (row is! Map) return null;
  if (row['base'] != base || row['quote'] != quote) return null;
  final date = DateTime.tryParse('${row['date']}');
  final rate = row['rate'];
  if (date == null || rate is! num || rate <= 0) return null;
  final micros = (rate * currencyRateScale).round();
  if (micros <= 0) return null;
  return (day: DateTime(date.year, date.month, date.day), micros: micros);
}

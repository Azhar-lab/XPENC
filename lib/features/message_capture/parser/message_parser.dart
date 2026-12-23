import '../../../core/money.dart';
import '../../../data/tables.dart';
import 'bank_message.dart';

/// Parses Indian bank SMS/notifications on-device. Nothing leaves the phone.
///
/// Deliberately conservative: when in doubt it returns a low confidence (so the
/// card waits in the inbox) or rejects outright. A false *reject* costs one
/// manual entry. A false *accept* silently corrupts the ledger.
class MessageParser {
  const MessageParser({this.homeCurrency});

  /// Fork: the parent currency (AED). When a message quotes more than one
  /// currency, the amount in this one is taken; a message only in another
  /// currency is kept but scored lower, so it always waits for review.
  final String? homeCurrency;

  // ── Noise ────────────────────────────────────────────────────────────────

  static final _otp = RegExp(
    r'\b(otp|one[\s-]?time[\s-]?password|verification code|do not share)\b',
    caseSensitive: false,
  );

  /// A transaction that never happened. Booking these invents spending.
  static final _declined = RegExp(
    r'\b(declined|failed|unsuccessful|not processed|could not be|rejected|reversal failed)\b',
    caseSensitive: false,
  );

  static final _promotional = RegExp(
    r'\b(offer|cashback offer|sale|win |congratulations|click here|apply now|'
    r'lowest price|discount|loan offer|pre-?approved|t&c apply|unsubscribe)\b',
    caseSensitive: false,
  );

  // ── Direction ────────────────────────────────────────────────────────────

  /// Money out. `Sent Rs.232.00 From HDFC Bank A/C *1234` is HDFC's UPI
  /// debit (GitHub #165), so a bare "sent" counts.
  static final _debit = RegExp(
    r'\b(debited|debit|spent|withdrawn|withdrawal|paid|purchase|'
    r'deducted|transferred to|sent\b|dr\b|'
    // Fork: UAE wording — "Your Cr.Card XXX1234 was used for AED 45.50".
    r'used for|used at|was used|charged|payment of)',
    caseSensitive: false,
  );

  /// Fork: a card's *name* is not a direction. "Cr.Card", "Credit Card" and
  /// "Debit Card" are blanked before the direction is read, or a credit-card
  /// purchase would read as money in.
  static final _cardName = RegExp(
    r'\b(?:cr\.?|credit|dr\.?|debit)\s*card\b',
    caseSensitive: false,
  );

  /// Fork: currency marks the parser knows, mapped to ISO codes.
  static const _currencyMarks = <String, String>{
    'rs': 'INR', 'rs.': 'INR', 'inr': 'INR', '₹': 'INR',
    'aed': 'AED', 'dhs': 'AED', 'dhs.': 'AED', 'dh': 'AED', 'dh.': 'AED',
    'usd': 'USD', r'$': 'USD', 'eur': 'EUR', '€': 'EUR', 'gbp': 'GBP',
    '£': 'GBP', 'sar': 'SAR', 'qar': 'QAR', 'omr': 'OMR', 'kwd': 'KWD',
    'bhd': 'BHD',
  };

  static const _currencyToken =
      r'(rs\.?|inr|₹|aed|dhs?\.?|usd|\$|eur|€|gbp|£|sar|qar|omr|kwd|bhd)';
  static const _number = r'([0-9][0-9,]*(?:\.[0-9]{1,2})?)';

  /// Fork: `120.00 AED` — the amount before its currency.
  static final _amountAfter = RegExp(
    '$_number\\s*$_currencyToken(?![a-z])',
    caseSensitive: false,
  );

  /// Money in. Refunds and reversals are credits, not expenses.
  static final _credit = RegExp(
    r'\b(credited|credit|received|deposited|refund(ed)?|reversed|'
    r'added to|cr\b)',
    caseSensitive: false,
  );

  // ── Fields ───────────────────────────────────────────────────────────────

  /// `Rs.500`, `Rs 1,234.56`, `INR 1234.00`, `₹1,000`; fork: `AED 45.50`,
  /// `Dhs 75`, `USD 20.00`. Group 1 is the currency, group 2 the amount.
  static final _amount = RegExp(
    '(?<![a-z])$_currencyToken\\s*$_number',
    caseSensitive: false,
  );

  /// `A/c XX1234`, `A/C no. XXXX1234`, `ac ***1234`, `Card ending 5678`.
  static final _accountHint = RegExp(
    r'(?:a/?c(?:count)?(?:\s*no\.?)?|card(?:\s*(?:no\.?|ending|xx))?)'
    r'[\s:.]*[xX*\d]*?(\d{4})\b',
    caseSensitive: false,
  );

  /// `Avl Bal Rs.5000`, `Available Balance: INR 5,000.00`,
  /// `BAL-Rs.1050.95` (Federal Bank, GitHub #211).
  static final _availableBalance = RegExp(
    r'(?:avl\.?\s*bal|available\s*balance|a/?c\s*bal|bal(?:ance)?|'
    // Fork: "Avl Cr.Limit is AED 12,345.67", "Available limit AED …".
    r'avl\.?\s*cr\.?\s*limit|available\s*(?:credit\s*)?limit)'
    r'[\s:.\-a-z]*?(?:rs\.?|inr|₹|aed|dhs?\.?)\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)',
    caseSensitive: false,
  );

  /// `Ref no 9988…`, `UTR 1234…`, `(UPI 123456789012)` (HDFC, GitHub #165).
  static final _reference = RegExp(
    r'(?:ref(?:erence)?(?:\s*(?:no|id|num))?|txn(?:\s*id)?|utr|\(upi)'
    r'[\s.:#no]*([A-Za-z0-9]{6,20})',
    caseSensitive: false,
  );

  /// Merchant / counterparty. Ordered: most specific pattern first.
  static final _merchantPatterns = <RegExp>[
    RegExp(r'\bVPA\s+([a-zA-Z0-9._-]+@[a-zA-Z]+)', caseSensitive: false),
    // `Rs 1158 spent@ WWW AMAZON on 14OCT26` (Federal Bank card, #211).
    RegExp(r'\bspent\s*@\s*([A-Za-z0-9 &._-]{3,40}?)\s+on\b',
        caseSensitive: false),
    RegExp(r'\btrf\s+to\s+([A-Za-z0-9 &._-]{3,40})', caseSensitive: false),
    RegExp(r'\b(?:to|at)\s+([A-Z][A-Za-z0-9 &._-]{2,40}?)\s+on\b'),
    RegExp(r'\bat\s+([A-Za-z0-9 &._-]{3,40}?)(?:\s+on|\.|,|$)',
        caseSensitive: false),
    RegExp(r'\bto\s+([A-Za-z0-9 &._-]{3,40}?)(?:\s+on|\.|,|$)',
        caseSensitive: false),
    RegExp(r'\binfo[:\s]+([A-Za-z0-9 &._*-]{3,40})', caseSensitive: false),
  ];

  // ── Entry point ──────────────────────────────────────────────────────────

  ParseResult parse(RawMessage msg) {
    final body = msg.body;

    if (_otp.hasMatch(body)) return const Rejected(RejectReason.otp);
    if (_declined.hasMatch(body)) return const Rejected(RejectReason.declined);

    final found = _extractAmount(body);
    final amount = found?.$1;
    if (amount == null) {
      // The only figure present was a balance ("Your A/c bal is Rs.5,000") —
      // `_extractAmount` deliberately skips it, so say so precisely.
      if (_availableBalance.hasMatch(body)) {
        return const Rejected(RejectReason.balanceOnly);
      }
      // No amount at all → promotional chatter, not a transaction.
      return _promotional.hasMatch(body)
          ? const Rejected(RejectReason.promotional)
          : const Rejected(RejectReason.noAmount);
    }

    final direction = _extractDirection(body.replaceAll(_cardName, 'card'));
    if (direction == null) {
      // Has an amount but no debit/credit verb: almost always a balance
      // enquiry ("Your A/c bal is Rs.500") or an advert.
      if (_availableBalance.hasMatch(body)) {
        return const Rejected(RejectReason.balanceOnly);
      }
      return _promotional.hasMatch(body)
          ? const Rejected(RejectReason.promotional)
          : const Rejected(RejectReason.noDirection);
    }

    // A promo can still quote an amount ("spend Rs.500, get cashback").
    // Only reject when it has no account hint — a real txn always names one.
    final hint = _accountHintOf(body);
    if (_promotional.hasMatch(body) && hint == null) {
      return const Rejected(RejectReason.promotional);
    }

    final merchant = _extractMerchant(body);
    final reference = _match(_reference, body);
    final balance = _extractBalance(body);

    final currency = found?.$2;
    // Fork: an amount only in a foreign currency can't be booked as is.
    final foreign = homeCurrency != null &&
        currency != null &&
        currency != homeCurrency;
    final score = _score(
      hasHint: hint != null,
      hasMerchant: merchant != null,
      hasRef: reference != null,
      hasBalance: balance != null,
      // Fork: a notification only arrives from an app the user picked.
      senderLooksLikeBank: msg.source == MessageSourceKind.notification ||
          looksLikeBankSender(msg.sender),
    );
    return ParsedMessage(
      amount: amount,
      direction: direction,
      accountHint: hint,
      merchant: merchant,
      reference: reference,
      availableBalance: balance,
      currencyCode: currency,
      confidence: foreign ? (score - 30).clamp(0, 100) : score,
    );
  }

  // ── Helpers ──────────────────────────────────────────────────────────────

  /// Bank sender IDs look like `AD-IPPBNK`, `VM-HDFCBK`, `JD-HDFCBK-S` —
  /// two letters, a dash, an alphabetic short code, and since TRAI's DLT
  /// rules often a `-S`/`-T`/`-G`/`-P` suffix. Never a phone number.
  static bool looksLikeBankSender(String sender) {
    final s = sender.trim().toUpperCase();
    if (RegExp(r'^\+?\d{6,}$').hasMatch(s)) return false; // a person
    return RegExp(r'^[A-Z]{2}-[A-Z0-9]{4,10}(?:-[STPG])?$').hasMatch(s) ||
        RegExp(r'^[A-Z]{4,12}$').hasMatch(s);
  }

  /// The transaction amount and its currency code. Prefers the amount *not*
  /// attached to a balance phrase; fork: then one in [homeCurrency] when the
  /// message quotes several, and an amount written before its currency
  /// (`120.00 AED`) when none comes after one.
  (Money, String?)? _extractAmount(String body) {
    final balanceMatches = _availableBalance.allMatches(body).toList();
    bool inBalance(Match m) => balanceMatches.any(
      (b) => m.start >= b.start && m.end <= b.end,
    );
    final found = <(int, Money, String?)>[];
    for (final m in _amount.allMatches(body)) {
      if (inBalance(m)) continue; // that's the balance, not the txn amount
      final parsed = Money.tryParse(m.group(2)!.replaceAll(',', ''));
      if (parsed == null || !parsed.isPositive) continue;
      found.add((m.start, parsed, _currencyMarks[m.group(1)!.toLowerCase()]));
    }
    if (found.isEmpty) {
      for (final m in _amountAfter.allMatches(body)) {
        if (inBalance(m)) continue;
        final parsed = Money.tryParse(m.group(1)!.replaceAll(',', ''));
        if (parsed == null || !parsed.isPositive) continue;
        found.add((m.start, parsed, _currencyMarks[m.group(2)!.toLowerCase()]));
      }
    }
    if (found.isEmpty) return null;
    final home = homeCurrency;
    if (home != null) {
      for (final f in found) {
        if (f.$3 == home) return (f.$2, f.$3);
      }
    }
    return (found.first.$2, found.first.$3);
  }

  Money? _extractBalance(String body) {
    final m = _availableBalance.firstMatch(body);
    if (m == null) return null;
    return Money.tryParse(m.group(1)!);
  }

  /// Whichever verb appears first wins. "Rs.100 debited ... Avl Bal credited"
  /// style messages are debits.
  TxDirection? _extractDirection(String body) {
    final d = _debit.firstMatch(body)?.start;
    final c = _credit.firstMatch(body)?.start;
    if (d == null && c == null) return null;
    if (d == null) return TxDirection.credit;
    if (c == null) return TxDirection.debit;
    return d < c ? TxDirection.debit : TxDirection.credit;
  }

  String? _accountHintOf(String body) => _match(_accountHint, body);

  String? _extractMerchant(String body) {
    for (final p in _merchantPatterns) {
      final m = p.firstMatch(body);
      final raw = m?.group(1)?.trim();
      if (raw == null || raw.isEmpty) continue;
      final cleaned = raw.replaceAll(RegExp(r'[.,;]+$'), '').trim();
      // Reject things that are obviously not a name.
      if (cleaned.length < 3) continue;
      if (RegExp(r'^\d+$').hasMatch(cleaned)) continue;
      if (RegExp(r'^(your|the|a/?c|account)$', caseSensitive: false)
          .hasMatch(cleaned)) {
        continue;
      }
      // Fork: "credited to your card ending 4321" names no merchant.
      if (RegExp(r'^(your|the)\b', caseSensitive: false).hasMatch(cleaned)) {
        continue;
      }
      return cleaned;
    }
    return null;
  }

  static String? _match(RegExp re, String body) {
    final m = re.firstMatch(body);
    final g = m?.group(1)?.trim();
    return (g == null || g.isEmpty) ? null : g;
  }

  /// Confidence rewards corroborating evidence. Amount + direction alone is
  /// only 40 — never enough to auto-post.
  int _score({
    required bool hasHint,
    required bool hasMerchant,
    required bool hasRef,
    required bool hasBalance,
    required bool senderLooksLikeBank,
  }) {
    var score = 40; // we have an amount and a direction
    if (senderLooksLikeBank) score += 20;
    if (hasHint) score += 20;
    if (hasRef) score += 10;
    if (hasBalance) score += 5;
    if (hasMerchant) score += 5;
    return score.clamp(0, 100);
  }
}

// The banks XPENC knows, and their sender codes: bank_templates.dart.

import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xpenc/core/money.dart';
import 'package:xpenc/data/database.dart';
import 'package:xpenc/data/tables.dart';
import 'package:xpenc/features/message_capture/capture_service.dart';
import 'package:xpenc/features/message_capture/message_source.dart';
import 'package:xpenc/features/message_capture/notification_source.dart';
import 'package:xpenc/features/message_capture/parser/bank_message.dart';
import 'package:xpenc/features/message_capture/parser/message_parser.dart';

/// Fork, Phase 1 step 4: UAE message formats, and notifications from the
/// apps the user picked. The sample texts are written in the style UAE
/// banks use, not copied from real messages.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('parser: UAE formats', () {
    const parser = MessageParser(homeCurrency: 'AED');
    ParsedMessage parse(String body, {bool notification = false}) {
      final r = parser.parse(
        RawMessage(
          body: body,
          sender: notification ? 'Samsung Wallet' : 'ADCBAlert',
          receivedAt: DateTime(2026, 12, 21),
          source: notification
              ? MessageSourceKind.notification
              : MessageSourceKind.sms,
        ),
      );
      expect(r, isA<ParsedMessage>(), reason: body);
      return r as ParsedMessage;
    }

    test('a credit-card purchase is money out, not money in', () {
      final p = parse(
        'Your Cr.Card XXX1234 was used for AED 45.50 on 21/12/2026 at '
        'CAREEM HALA,DUBAI. Avl Cr.Limit is AED 12,345.67',
      );
      expect(p.amount, const Money(4550));
      expect(p.direction, TxDirection.debit);
      expect(p.currencyCode, 'AED');
      expect(p.accountHint, '1234');
      expect(p.availableBalance, const Money(1234567));
    });

    test('debit card, account debit and salary credit', () {
      final a = parse(
        'Purchase of AED 32.00 with Debit Card ending 4321 at TALABAT '
        'DUBAI. Avl Balance: AED 2,500.00',
      );
      expect(a.amount, const Money(3200));
      expect(a.direction, TxDirection.debit);
      expect(a.availableBalance, const Money(250000));

      final b = parse(
        'AED 1,200.00 has been debited from your account XXX5678 on '
        '21-DEC-26. Available balance AED 3,456.10',
      );
      expect(b.amount, const Money(120000));
      expect(b.direction, TxDirection.debit);

      final c = parse(
        'Your a/c XXX5678 has been credited with AED 15,000.00 on '
        '01/12/2026. Avl Bal AED 18,456.10',
      );
      expect(c.amount, const Money(1500000));
      expect(c.direction, TxDirection.credit);
    });

    test('Dhs, an amount before its currency, and a refund', () {
      expect(parse('Dhs 75.00 spent on Card 1234 at ENOC on 21/12').amount,
          const Money(7500));
      final r = parse(
        'Refund of AED 32.00 from AMAZON.AE has been credited to your card '
        'ending 4321',
      );
      expect(r.direction, TxDirection.credit);
      expect(r.merchant, isNot(startsWith('your')));
      expect(
        parse('Payment of 120.00 AED at CARREFOUR with card 1234').amount,
        const Money(12000),
      );
    });

    test('a foreign spend takes the AED amount when the message has one', () {
      final p = parse(
        'Your Credit Card ending 1234 was used for USD 20.00 (AED 74.10) '
        'at NETFLIX.COM',
      );
      expect(p.amount, const Money(7410));
      expect(p.currencyCode, 'AED');

      final only = parse('Your card 1234 was used for USD 20.00 at NETFLIX');
      expect(only.currencyCode, 'USD');
      final home = parse('Your card 1234 was used for AED 20.00 at NETFLIX');
      expect(only.confidence, lessThan(home.confidence));
    });

    test('Indian bank messages still read as before', () {
      final p = const MessageParser().parse(
        RawMessage(
          body: 'Sent Rs.232.00 From HDFC Bank A/C *1234 To SWIGGY On '
              '20/12/26 Ref 634512345678',
          sender: 'VM-HDFCBK',
          receivedAt: DateTime(2026, 12, 20),
        ),
      ) as ParsedMessage;
      expect(p.amount, const Money(23200));
      expect(p.direction, TxDirection.debit);
      expect(p.currencyCode, 'INR');
    });
  });

  group('settings and queue lines', () {
    test('capture settings round-trip', () {
      const s = CaptureSettings(
        apps: [CaptureApp(package: 'com.samsung.android.spay', label: 'Samsung Wallet')],
        cardRules: [CardNameRule(pattern: 'Switch', accountId: 7)],
      );
      final again = CaptureSettings.parse(s.toJson());
      expect(again.apps.single.label, 'Samsung Wallet');
      expect(again.accountFor('Paid AED 10 with SWITCH card'), 7);
      expect(again.accountFor('Paid AED 10'), isNull);
      expect(CaptureSettings.parse('junk').apps, isEmpty);
    });

    test('a queue line becomes a notification message', () {
      final m = rawMessageFromQueueLine(
        jsonEncode({
          'package': 'com.adcb',
          'label': 'ADCB',
          'title': 'Transaction alert',
          'text': 'AED 12.00 spent',
          'postTime': DateTime(2026, 12, 21, 9).millisecondsSinceEpoch,
        }),
      )!;
      expect(m.sender, 'ADCB');
      expect(m.body, 'Transaction alert\nAED 12.00 spent');
      expect(m.source, MessageSourceKind.notification);
      expect(m.receivedAt, DateTime(2026, 12, 21, 9));
      expect(rawMessageFromQueueLine('not json'), isNull);
    });
  });

  group('scan with notifications', () {
    late AppDatabase db;
    late List<String> queue;
    late List<String> packages;
    const channel = MethodChannel('xpenc/notification_capture');

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      await db.setMessageCaptureEnabled(true);
      queue = [];
      packages = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            switch (call.method) {
              case 'accessGranted':
                return true;
              case 'readQueue':
                return queue;
              case 'setPackages':
                packages = List<String>.from(
                  (call.arguments as Map)['packages'] as List,
                );
                return null;
              case 'clearQueue':
                final upTo = (call.arguments as Map)['upTo'] as int;
                queue.removeWhere(
                  (l) => (jsonDecode(l) as Map)['postTime'] as int <= upTo,
                );
                return null;
            }
            return null;
          });
    });
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      return db.close();
    });

    String line(String label, String text, DateTime at) => jsonEncode({
      'package': 'pkg.$label',
      'label': label,
      'title': '',
      'text': text,
      'postTime': at.millisecondsSinceEpoch,
    });

    Future<List<PendingTxnRow>> cards() => db.watchAllPendingTxns().first;

    test('reads, flags the second copy, keeps the unreadable, pairs a '
        'transfer, and clears the queue', () async {
      final adcb = (await db.watchAccounts().first).first.id;
      final najab = await db.addAccount(
        name: 'Najab',
        type: AccountType.bank,
        colorValue: 0,
        iconKey: 'bank',
        openingBalance: const Money.zero(),
      );
      await (db.update(db.accounts)..where((a) => a.id.equals(adcb))).write(
        const AccountsCompanion(last4: Value('1234')),
      );
      await db.setCaptureJson(
        CaptureSettings(
          apps: const [
            CaptureApp(package: 'pkg.Samsung Wallet', label: 'Samsung Wallet'),
            CaptureApp(package: 'pkg.ADCB', label: 'ADCB'),
          ],
          cardRules: [CardNameRule(pattern: 'Najab', accountId: najab)],
        ).toJson(),
      );
      final t = DateTime(2026, 12, 21, 9);
      queue
        ..add(line('Samsung Wallet', 'Paid AED 45.50 with card 1234 at CAREEM', t))
        ..add(line('ADCB', 'Your card 1234 was used for AED 45.50 at CAREEM', t.add(const Duration(minutes: 1))))
        ..add(line('ADCB', 'Something new happened on your card', t.add(const Duration(minutes: 2))))
        ..add(line('ADCB', 'AED 500.00 debited from your account 1234 transferred to Najab', t.add(const Duration(minutes: 10))))
        ..add(line('Samsung Wallet', 'AED 500.00 credited to Najab account', t.add(const Duration(minutes: 12))))
        ..add(line('ADCB', 'Your OTP is 123456. Do not share', t.add(const Duration(minutes: 13))));

      final service = CaptureService(
        db: db,
        source: const NullMessageSource(),
        notifications: const NotificationCapture(),
      );
      final result = await service.scan();

      expect(result.didRun, isTrue);
      expect(result.scanned, 6);
      expect(result.rejected, 1); // the OTP
      expect(packages, ['pkg.Samsung Wallet', 'pkg.ADCB']);
      expect(queue, isEmpty);

      final all = await cards();
      expect(all, hasLength(5));
      final careem = all.where((c) => c.parsedAmount == const Money(4550));
      expect(careem.map((c) => c.status), contains(PendingStatus.duplicate));

      final unread = all.singleWhere((c) => c.parsedAmount == null);
      expect(unread.status, PendingStatus.pending);
      await db.fillPending(unread.id, const Money(999), TxDirection.debit);
      expect(
        (await cards()).singleWhere((c) => c.id == unread.id).parsedAmount,
        const Money(999),
      );

      final out = all.singleWhere(
        (c) =>
            c.parsedAmount == const Money(50000) &&
            c.parsedDirection == TxDirection.debit,
      );
      final into = all.singleWhere(
        (c) =>
            c.parsedAmount == const Money(50000) &&
            c.parsedDirection == TxDirection.credit,
      );
      expect(into.matchedAccountId, najab); // by card name
      expect(out.pairedPendingId, into.id);
      expect(into.pairedPendingId, out.id);

      final txId = await db.approvePendingAsTransfer(into.id);
      final tx = (await db.watchTransactions().first).singleWhere(
        (t) => t.id == txId,
      );
      expect(tx.type, TxType.transfer);
      expect(tx.accountId, adcb);
      expect(tx.toAccountId, najab);
      final after = await cards();
      expect(
        after.where((c) => c.id == out.id || c.id == into.id).map((c) => c.status),
        everyElement(PendingStatus.approved),
      );
    });

    test('without apps picked, a scan is the SMS scan alone', () async {
      final result = await CaptureService(
        db: db,
        source: const NullMessageSource(),
        notifications: const NotificationCapture(),
      ).scan();
      expect(result.didRun, isFalse);
    });
  });
}

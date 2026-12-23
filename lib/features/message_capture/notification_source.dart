import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../data/tables.dart';
import 'parser/bank_message.dart';

/// Fork: one app notification capture reads.
class CaptureApp {
  const CaptureApp({required this.package, required this.label});

  final String package;
  final String label;

  Map<String, Object?> toJson() => {'package': package, 'label': label};
}

/// Fork: "this card name in a notification means that account" — for
/// wallets such as Samsung Wallet that name a card ("Najab Switch") rather
/// than its last four digits.
class CardNameRule {
  const CardNameRule({required this.pattern, required this.accountId});

  final String pattern;
  final int accountId;

  bool matches(String text) =>
      pattern.trim().isNotEmpty &&
      text.toLowerCase().contains(pattern.trim().toLowerCase());

  Map<String, Object?> toJson() => {'pattern': pattern, 'accountId': accountId};
}

/// Fork: notification capture settings, stored as JSON in
/// `Settings.captureJson`.
class CaptureSettings {
  const CaptureSettings({this.apps = const [], this.cardRules = const []});

  final List<CaptureApp> apps;
  final List<CardNameRule> cardRules;

  static CaptureSettings parse(String raw) {
    if (raw.trim().isEmpty) return const CaptureSettings();
    try {
      final j = jsonDecode(raw);
      if (j is! Map) return const CaptureSettings();
      return CaptureSettings(
        apps: [
          for (final a in (j['apps'] as List? ?? const []))
            if (a is Map && a['package'] is String)
              CaptureApp(
                package: a['package'] as String,
                label: '${a['label'] ?? a['package']}',
              ),
        ],
        cardRules: [
          for (final r in (j['cardRules'] as List? ?? const []))
            if (r is Map && r['pattern'] is String && r['accountId'] is int)
              CardNameRule(
                pattern: r['pattern'] as String,
                accountId: r['accountId'] as int,
              ),
        ],
      );
    } catch (_) {
      return const CaptureSettings();
    }
  }

  String toJson() => jsonEncode({
    'apps': [for (final a in apps) a.toJson()],
    'cardRules': [for (final r in cardRules) r.toJson()],
  });

  CaptureSettings copyWith({
    List<CaptureApp>? apps,
    List<CardNameRule>? cardRules,
  }) => CaptureSettings(
    apps: apps ?? this.apps,
    cardRules: cardRules ?? this.cardRules,
  );

  /// The account a card-name rule points [text] at, if any.
  int? accountFor(String text) {
    for (final r in cardRules) {
      if (r.matches(text)) return r.accountId;
    }
    return null;
  }
}

/// One queued notification, as `NotificationCaptureService.kt` wrote it.
@visibleForTesting
RawMessage? rawMessageFromQueueLine(String line) {
  try {
    final j = jsonDecode(line);
    if (j is! Map) return null;
    final title = '${j['title'] ?? ''}'.trim();
    final text = '${j['text'] ?? ''}'.trim();
    final at = j['postTime'];
    if (at is! int || (title.isEmpty && text.isEmpty)) return null;
    return RawMessage(
      body: [title, text].where((s) => s.isNotEmpty).join('\n'),
      sender: '${j['label'] ?? j['package'] ?? 'App'}',
      receivedAt: DateTime.fromMillisecondsSinceEpoch(at),
      source: MessageSourceKind.notification,
    );
  } catch (_) {
    return null;
  }
}

/// Fork: talks to `NotificationCaptureChannel.kt`. Android only; elsewhere
/// every call answers "nothing".
class NotificationCapture {
  const NotificationCapture([
    this._channel = const MethodChannel('xpenc/notification_capture'),
  ]);

  final MethodChannel _channel;

  bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<bool> accessGranted() async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('accessGranted') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<void> openAccessSettings() => _call('openAccessSettings');
  Future<void> openBatterySettings() => _call('openBatterySettings');

  Future<List<CaptureApp>> launchableApps() async {
    if (!supported) return const [];
    final raw = await _channel.invokeListMethod<Map>('launchableApps') ?? [];
    return [
      for (final m in raw)
        CaptureApp(package: '${m['package']}', label: '${m['label']}'),
    ];
  }

  Future<void> setPackages(List<String> packages) =>
      _call('setPackages', {'packages': packages});

  /// Every queued notification, oldest first.
  Future<List<RawMessage>> readQueue() async {
    if (!supported) return const [];
    try {
      final lines = await _channel.invokeListMethod<String>('readQueue') ?? [];
      final out = [for (final l in lines) ?rawMessageFromQueueLine(l)]
        ..sort((a, b) => a.receivedAt.compareTo(b.receivedAt));
      return out;
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    }
  }

  /// Drops queued notifications posted at or before [upTo].
  Future<void> clearQueue(DateTime upTo) =>
      _call('clearQueue', {'upTo': upTo.millisecondsSinceEpoch});

  Future<void> _call(String method, [Object? args]) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod<void>(method, args);
    } on PlatformException {
      // Best-effort: the screen shows the state it can read back.
    } on MissingPluginException {
      // Not on this platform.
    }
  }
}

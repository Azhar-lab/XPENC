import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n/l10n.dart';
import '../../core/widgets/app_surfaces.dart';
import '../../data/providers.dart';
import '../../data/tables.dart';
import 'notification_source.dart';

/// Fork: Settings → Advanced Features → Notification capture.
///
/// Pick the apps whose notifications become Review Inbox cards (Samsung
/// Wallet, the ADCB app), grant Android's Notification access, keep the
/// listener alive on Samsung's battery saver, map a wallet's card names to
/// accounts, and copy the capture log to build bank reading rules from.
class NotificationCaptureScreen extends ConsumerStatefulWidget {
  const NotificationCaptureScreen({super.key});

  @override
  ConsumerState<NotificationCaptureScreen> createState() =>
      _NotificationCaptureScreenState();
}

class _NotificationCaptureScreenState
    extends ConsumerState<NotificationCaptureScreen>
    with WidgetsBindingObserver {
  static const _capture = NotificationCapture();
  bool? _granted;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Coming back from Android's settings page: read the switch again.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final granted = await _capture.accessGranted();
    if (mounted) setState(() => _granted = granted);
  }

  CaptureSettings get _config => CaptureSettings.parse(
    ref.read(settingsProvider).valueOrNull?.captureJson ?? '',
  );

  Future<void> _save(CaptureSettings next) async {
    await ref.read(dbProvider).setCaptureJson(next.toJson());
    await _capture.setPackages([for (final a in next.apps) a.package]);
  }

  Future<void> _addApp() async {
    final apps = await _capture.launchableApps();
    if (!mounted) return;
    final chosen = {for (final a in _config.apps) a.package};
    final picked = await showAppDialog<CaptureApp>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Tr('Read notifications from'),
        children: [
          for (final a in apps)
            if (!chosen.contains(a.package))
              SimpleDialogOption(
                onPressed: () => Navigator.of(dialogContext).pop(a),
                child: Text(a.label),
              ),
        ],
      ),
    );
    if (picked == null) return;
    await _save(_config.copyWith(apps: [..._config.apps, picked]));
  }

  Future<void> _addRule() async {
    final accounts = (ref.read(accountsProvider).valueOrNull ?? const [])
        .where((a) => !a.isArchived)
        .toList();
    final pattern = TextEditingController();
    int? accountId = accounts.isEmpty ? null : accounts.first.id;
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Tr('Card name'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: pattern,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: tr('Text in the notification'),
                  hintText: 'Switch',
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                initialValue: accountId,
                decoration: InputDecoration(labelText: tr('Account')),
                items: [
                  for (final a in accounts)
                    DropdownMenuItem(value: a.id, child: Text(a.name)),
                ],
                onChanged: (v) => setState(() => accountId = v),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Tr('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Tr('Save'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || accountId == null || pattern.text.trim().isEmpty) return;
    await _save(
      _config.copyWith(
        cardRules: [
          ..._config.cardRules,
          CardNameRule(pattern: pattern.text.trim(), accountId: accountId!),
        ],
      ),
    );
  }

  /// Every captured message of the last 60 days as JSON lines, ready to
  /// paste — the material the UAE reading rules are written from.
  Future<void> _copyLog() async {
    final messenger = ScaffoldMessenger.of(context);
    final since = DateTime.now().subtract(const Duration(days: 60));
    final rows = (ref.read(allPendingProvider).valueOrNull ?? const [])
        .where(
          (p) =>
              p.receivedAt.isAfter(since) &&
              (p.source == MessageSourceKind.notification ||
                  p.source == MessageSourceKind.sms),
        )
        .toList();
    final text = [
      for (final p in rows)
        jsonEncode({
          'source': p.source.name,
          'sender': p.sender,
          'at': p.receivedAt.toIso8601String(),
          'text': p.rawBody,
          'read': p.parsedAmount != null,
        }),
    ].join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            tr('Copied {0} messages. Check them before sharing.', [
              '${rows.length}',
            ]),
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final settings = ref.watch(settingsProvider).valueOrNull;
    final config = CaptureSettings.parse(settings?.captureJson ?? '');
    final accounts = ref.watch(accountMapProvider);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Scaffold(
      appBar: AppTopBar(title: const Tr('Notification capture')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          Tr(
            'Notifications from the apps you pick become Review Inbox cards, '
            'like bank SMS. Nothing posts until you approve it, and other '
            'apps are never read.',
            style: muted,
          ),
          const SizedBox(height: 12),
          AppCard(
            child: Column(
              children: [
                AppSwitchListTile(
                  value: settings?.messageCaptureEnabled ?? false,
                  onChanged: settings == null
                      ? null
                      : (v) => ref.read(dbProvider).setMessageCaptureEnabled(v),
                  title: const Tr('Auto money tracking'),
                  subtitle: const Tr('Also turns SMS reading on'),
                ),
                const Divider(height: 1),
                AppListTile(
                  leading: AppIcon(
                    _granted == true
                        ? Icons.check_circle_rounded
                        : Icons.notifications_off_outlined,
                  ),
                  title: Text(
                    _granted == true
                        ? tr('Notification access is on')
                        : tr('Allow notification access'),
                  ),
                  subtitle: Text(
                    tr('Android asks once. Only notifications that arrive '
                        'after this are read.'),
                  ),
                  onTap: _capture.openAccessSettings,
                ),
                const Divider(height: 1),
                AppListTile(
                  leading: const AppIcon(Icons.battery_saver_outlined),
                  title: const Tr('Keep it running'),
                  subtitle: const Tr(
                    'On Samsung phones, set this app to "Unrestricted" '
                    'battery use so capture is not paused.',
                  ),
                  onTap: _capture.openBatterySettings,
                ),
              ],
            ),
          ),
          _header(theme, tr('Apps'), onAdd: _addApp),
          AppCard(
            child: Column(
              children: [
                if (config.apps.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Tr('No apps picked yet.', style: muted),
                  ),
                for (final a in config.apps)
                  AppListTile(
                    title: Text(a.label),
                    subtitle: Text(a.package, style: muted),
                    trailing: IconButton(
                      tooltip: tr('Remove'),
                      icon: const AppIcon(Icons.close_rounded),
                      onPressed: () => _save(
                        config.copyWith(
                          apps: [
                            for (final x in config.apps)
                              if (x.package != a.package) x,
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          _header(theme, tr('Card names'), onAdd: _addRule),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Tr(
              'A wallet often names the card ("Switch") instead of its last 4 '
              'digits. Map each name to its account; last 4 digits set on an '
              'account are matched without a rule.',
              style: muted,
            ),
          ),
          AppCard(
            child: Column(
              children: [
                if (config.cardRules.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Tr('No card names yet.', style: muted),
                  ),
                for (final r in config.cardRules)
                  AppListTile(
                    title: Text('"${r.pattern}"'),
                    subtitle: Text(
                      tr('→ {0}', [accounts[r.accountId]?.name ?? '?']),
                    ),
                    trailing: IconButton(
                      tooltip: tr('Remove'),
                      icon: const AppIcon(Icons.close_rounded),
                      onPressed: () => _save(
                        config.copyWith(
                          cardRules: [
                            for (final x in config.cardRules)
                              if (!identical(x, r)) x,
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            icon: const AppIcon(Icons.copy_rounded),
            label: const Tr('Copy capture log'),
            onPressed: _copyLog,
          ),
          const SizedBox(height: 4),
          Tr(
            'Copies the text of every captured message from the last 60 days, '
            'to build reading rules for your banks. Remove anything private '
            'before you share it.',
            style: muted,
          ),
        ],
      ),
    );
  }

  Widget _header(ThemeData theme, String text, {VoidCallback? onAdd}) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 20, 0, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                text,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (onAdd != null)
              IconButton(
                tooltip: tr('Add'),
                icon: const AppIcon(Icons.add_rounded),
                onPressed: onAdd,
              ),
          ],
        ),
      );
}

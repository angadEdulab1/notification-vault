import 'dart:async';

import 'package:flutter/material.dart';

import 'home_page.dart';
import 'vault.dart';

/// Explains and shows the two things the app needs from the system.
class StatusPage extends StatefulWidget {
  const StatusPage({this.onboarding = false, super.key});

  final bool onboarding;

  @override
  State<StatusPage> createState() => _StatusPageState();
}

class _StatusPageState extends State<StatusPage> {
  Status? _status;
  late final Timer _timer;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _refresh();
    // The settings can change while this page is visible (split screen, adb).
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
    _lifecycle = AppLifecycleListener(onResume: _refresh);
  }

  @override
  void dispose() {
    _timer.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final status = await Vault.status();
    if (mounted) setState(() => _status = status);
  }

  Future<void> _continue() async {
    await Vault.setOnboarded();
    if (!mounted) return;
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(builder: (_) => const HomePage()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.onboarding ? 'Notification Vault' : 'Capture status',
        ),
      ),
      body: status == null
          ? const SizedBox()
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _Step(
                  done: status.granted,
                  title: 'Notification access',
                  state: !status.granted
                      ? 'Not granted'
                      : status.connected
                      ? 'Granted – capturing'
                      : 'Granted – waiting for Android to start the service',
                  body:
                      'Android only lets an app read notifications if you allow it by hand. '
                      'Notification Vault uses this to save each notification on this phone. '
                      'It has no internet permission, so nothing can leave the phone.',
                  button: status.granted ? 'Change' : 'Open settings',
                  onPressed: Vault.openListenerSettings,
                ),
                _Step(
                  done: status.batteryExempt,
                  title: 'Battery optimisation',
                  state: status.batteryExempt
                      ? 'Excluded – may run in the background'
                      : 'Not excluded – the phone may stop capturing',
                  body:
                      'OnePlus, Oppo and similar phones close background apps to save power. '
                      'Exclude Notification Vault so that it keeps capturing.',
                  button: status.batteryExempt
                      ? null
                      : 'Exclude from optimisation',
                  onPressed: Vault.requestIgnoreBattery,
                ),
                _Step(
                  title: 'Auto-launch',
                  state: 'Oppo, OnePlus and Realme only',
                  body:
                      'In the app settings, open “Battery usage” and allow auto-launch and '
                      'background activity. The app cannot check this one for you.',
                  button: 'Open app settings',
                  onPressed: Vault.openAppSettings,
                ),
                if (widget.onboarding)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: status.granted
                        ? FilledButton(
                            onPressed: _continue,
                            child: const Text('Continue'),
                          )
                        : TextButton(
                            onPressed: _continue,
                            child: const Text('Continue without access'),
                          ),
                  ),
              ],
            ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({
    required this.title,
    required this.state,
    required this.body,
    required this.button,
    required this.onPressed,
    this.done,
  });

  /// Null when the app cannot know.
  final bool? done;
  final String title;
  final String state;
  final String body;
  final String? button;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (icon, color) = switch (done) {
      true => (Icons.check_circle, theme.colorScheme.primary),
      false => (Icons.error, theme.colorScheme.error),
      null => (Icons.info_outline, theme.colorScheme.onSurfaceVariant),
    };
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: color),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: theme.textTheme.titleMedium),
                      Text(
                        state,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: color,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(body),
            if (button case final label?) ...[
              const SizedBox(height: 12),
              FilledButton.tonal(onPressed: onPressed, child: Text(label)),
            ],
          ],
        ),
      ),
    );
  }
}

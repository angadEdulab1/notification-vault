import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import 'apps_page.dart';
import 'detail_page.dart' show confirm;
import 'lock_gate.dart';
import 'status_page.dart';
import 'vault.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  ({int rows, int bytes})? _stats;
  int _days = 0;
  bool _lock = false;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final stats = await Vault.stats();
    final days = await Vault.retentionDays();
    final lock = await Vault.lockEnabled();
    if (!mounted) return;
    setState(() {
      _stats = stats;
      _days = days;
      _lock = lock;
    });
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _push(Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  Future<void> _setLock(bool on) async {
    final ok = await authenticate(
      on ? 'Turn on the app lock' : 'Turn off the app lock',
      ifUnsupported: !on,
    );
    if (!ok) {
      _say(
        on
            ? 'Not turned on. The phone needs a screen lock (PIN, pattern or fingerprint).'
            : 'Not turned off.',
      );
      return;
    }
    await Vault.setLockEnabled(on: on);
    await _refresh();
  }

  Future<void> _pickRetention() async {
    final days = await showDialog<int>(
      context: context,
      builder: (_) => _RetentionDialog(days: _days),
    );
    if (days == null || days == _days || !mounted) return;
    if (days > 0) {
      final sure = await confirm(
        context,
        title: 'Delete older than $days ${days == 1 ? 'day' : 'days'}?',
        body:
            'Older notifications are deleted now, and from then on as they reach that age. '
            'Starred ones are kept.',
        action: 'Turn on',
      );
      if (!sure) return;
    }
    await Vault.setRetentionDays(days);
    final deleted = await Vault.applyRetention();
    if (deleted > 0) _say('$deleted deleted');
    await _refresh();
  }

  Future<void> _export({required bool csv}) async {
    setState(() => _exporting = true);
    try {
      final rows = await Vault.export(csv: csv);
      if (rows != null) _say('$rows notifications exported');
    } on PlatformException catch (e) {
      _say('Export failed: ${e.message}');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _deleteAll() async {
    final sure = await confirm(
      context,
      title: 'Delete everything?',
      body:
          'All ${_stats?.rows ?? ''} saved notifications are deleted for good, starred ones too. '
          'Your settings are kept.',
      action: 'Delete all',
    );
    if (!sure) return;
    await Vault.deleteAll();
    _say('Everything deleted');
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final stats = _stats;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: stats == null
          ? const SizedBox()
          : ListView(
              children: [
                ListTile(
                  leading: const Icon(Icons.verified_user_outlined),
                  title: const Text('Capture status'),
                  subtitle: const Text('Notification access and battery'),
                  onTap: () => _push(const StatusPage()),
                ),
                ListTile(
                  leading: const Icon(Icons.toggle_on_outlined),
                  title: const Text('Choose apps'),
                  subtitle: const Text(
                    'Whose notifications are saved and shown',
                  ),
                  onTap: () => _push(const AppsPage()),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.fingerprint),
                  title: const Text('App lock'),
                  subtitle: const Text(
                    'Ask for fingerprint or PIN; also hides the app in recent apps',
                  ),
                  value: _lock,
                  onChanged: _setLock,
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.auto_delete_outlined),
                  title: const Text('Auto-delete'),
                  subtitle: Text(
                    _days == 0
                        ? 'Off'
                        : 'Older than $_days ${_days == 1 ? 'day' : 'days'}',
                  ),
                  onTap: _pickRetention,
                ),
                ListTile(
                  enabled: !_exporting,
                  leading: const Icon(Icons.table_chart_outlined),
                  title: const Text('Export to CSV'),
                  onTap: () => _export(csv: true),
                ),
                ListTile(
                  enabled: !_exporting,
                  leading: const Icon(Icons.data_object),
                  title: const Text('Export to JSON'),
                  onTap: () => _export(csv: false),
                ),
                ListTile(
                  leading: const Icon(Icons.delete_forever_outlined),
                  title: const Text('Delete all'),
                  onTap: _deleteAll,
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.storage),
                  title: Text(
                    '${NumberFormat.decimalPattern().format(stats.rows)} saved',
                  ),
                  subtitle: Text(
                    'Database size ${(stats.bytes / 1048576).toStringAsFixed(1)} MB',
                  ),
                ),
              ],
            ),
    );
  }
}

class _RetentionDialog extends StatefulWidget {
  const _RetentionDialog({required this.days});

  final int days;

  @override
  State<_RetentionDialog> createState() => _RetentionDialogState();
}

class _RetentionDialogState extends State<_RetentionDialog> {
  late final _text = TextEditingController(
    text: widget.days == 0 ? '' : '${widget.days}',
  );

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Auto-delete'),
    content: TextField(
      controller: _text,
      autofocus: true,
      keyboardType: TextInputType.number,
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(4),
      ],
      decoration: const InputDecoration(
        labelText: 'Delete when older than',
        suffixText: 'days',
        helperText: 'Leave empty to keep everything',
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, int.tryParse(_text.text) ?? 0),
        child: const Text('Save'),
      ),
    ],
  );
}

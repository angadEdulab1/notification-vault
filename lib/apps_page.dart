import 'package:flutter/material.dart';

import 'app_icon.dart';
import 'vault.dart';

enum _Show { all, on, off }

/// Every installed app with a switch: on means its notifications are saved and shown.
class AppsPage extends StatefulWidget {
  const AppsPage({super.key});

  @override
  State<AppsPage> createState() => _AppsPageState();
}

class _AppsPageState extends State<AppsPage> {
  List<AppEntry>? _apps;
  final _on = <String>{};
  bool _newAppsOn = true;
  String _query = '';
  _Show _show = _Show.all;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final newAppsOn = await Vault.newAppsCaptured();
    final seen = await Vault.apps();
    final known = {for (final a in seen) a.package};
    final apps = [
      ...seen,
      for (final a in await Vault.launchableApps(captured: newAppsOn))
        if (!known.contains(a.package)) a,
    ]..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    if (!mounted) return;
    setState(() {
      _newAppsOn = newAppsOn;
      _apps = apps;
      _on
        ..clear()
        ..addAll([
          for (final a in apps)
            if (a.captured) a.package,
        ]);
    });
  }

  Future<void> _set(AppEntry app, bool on) async {
    setState(() => on ? _on.add(app.package) : _on.remove(app.package));
    await Vault.setCaptured(app.package, on: on);
  }

  Future<void> _setAll(bool on) async {
    await Vault.setAllCaptured(on: on);
    await _load();
  }

  bool _visible(AppEntry a) =>
      a.label.toLowerCase().contains(_query) &&
      switch (_show) {
        _Show.all => true,
        _Show.on => _on.contains(a.package),
        _Show.off => !_on.contains(a.package),
      };

  @override
  Widget build(BuildContext context) {
    final all = _apps;
    if (all == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Choose apps')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    final apps = all.where(_visible).toList();
    final counts = {
      _Show.all: ('All', all.length),
      _Show.on: ('On', _on.length),
      _Show.off: ('Off', all.length - _on.length),
    };
    return Scaffold(
      appBar: AppBar(
        title: const Text('Choose apps'),
        actions: [
          PopupMenuButton<bool>(
            tooltip: 'More',
            onSelected: _setAll,
            itemBuilder: (_) => const [
              PopupMenuItem(value: true, child: Text('Turn all on')),
              PopupMenuItem(value: false, child: Text('Turn all off')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              onChanged: (t) => setState(() => _query = t.trim().toLowerCase()),
              decoration: const InputDecoration(
                hintText: 'Find an app',
                prefixIcon: Icon(Icons.search),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Row(
              spacing: 8,
              children: [
                for (final MapEntry(:key, value: (name, count))
                    in counts.entries)
                  ChoiceChip(
                    label: Text('$name ($count)'),
                    selected: _show == key,
                    onSelected: (_) => setState(() => _show = key),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              'On: notifications are saved and shown. Off: new ones are not saved, and '
              'old ones are hidden but not deleted. Newly installed apps start '
              '${_newAppsOn ? 'on' : 'off'}.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          Expanded(
            child: apps.isEmpty
                ? const Center(child: Text('No apps here.'))
                : ListView.builder(
                    itemCount: apps.length,
                    itemBuilder: (_, i) {
                      final app = apps[i];
                      return SwitchListTile(
                        key: ValueKey(app.package),
                        secondary: AppIcon(app.package, size: 36),
                        title: Text(app.label),
                        subtitle: app.count > 0
                            ? Text('${app.count} saved')
                            : null,
                        value: _on.contains(app.package),
                        onChanged: (on) => _set(app, on),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

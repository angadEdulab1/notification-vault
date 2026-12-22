import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import 'app_icon.dart';
import 'home_page.dart';
import 'open_app.dart';
import 'vault.dart';

class DetailPage extends StatefulWidget {
  const DetailPage({required this.id, super.key});

  final int id;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  late final Future<Detail?> _detail = Vault.detail(widget.id);

  /// What the user just chose; until then the saved value counts.
  bool? _starred;

  Future<void> _star(bool on) async {
    setState(() => _starred = on);
    await Vault.setStarred(widget.id, on: on);
  }

  String _shareText(Detail d) => [
    d.item.title,
    d.item.sender == d.item.title ? null : d.item.sender,
    d.fullText,
  ].nonNulls.where((s) => s.isNotEmpty).join('\n');

  Future<void> _copy(Detail d) async {
    await Clipboard.setData(ClipboardData(text: d.fullText));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Text copied')));
  }

  Future<void> _delete() async {
    final sure = await confirm(
      context,
      title: 'Delete this notification?',
      body: 'It is removed from the vault for good.',
      action: 'Delete',
    );
    if (!sure) return;
    await Vault.delete(widget.id);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _detail,
    builder: (context, snapshot) {
      final d = snapshot.data;
      final starred = _starred ?? d?.item.starred ?? false;
      return Scaffold(
        appBar: AppBar(
          actions: d == null
              ? null
              : [
                  IconButton(
                    tooltip: 'Open ${d.item.label}',
                    icon: const Icon(Icons.open_in_new),
                    onPressed: () => openOriginal(context, d.item),
                  ),
                  IconButton(
                    tooltip: starred ? 'Remove star' : 'Star',
                    icon: Icon(starred ? Icons.star : Icons.star_border),
                    onPressed: () => _star(!starred),
                  ),
                  IconButton(
                    tooltip: 'Copy text',
                    icon: const Icon(Icons.copy),
                    onPressed: () => _copy(d),
                  ),
                  IconButton(
                    tooltip: 'Share',
                    icon: const Icon(Icons.share),
                    onPressed: () => Vault.share(_shareText(d)),
                  ),
                  IconButton(
                    tooltip: 'Delete',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: _delete,
                  ),
                ],
        ),
        body: d == null
            ? Center(
                child: snapshot.connectionState == ConnectionState.done
                    ? const Text('This notification is no longer in the vault.')
                    : null,
              )
            : SelectionArea(child: _body(context, d)),
      );
    },
  );

  Widget _body(BuildContext context, Detail d) {
    final theme = Theme.of(context);
    final item = d.item;
    final time = DateFormat('EEEE, d MMMM y, HH:mm:ss');
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
      children: [
        Row(
          children: [
            AppIcon(item.package),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.label, style: theme.textTheme.titleMedium),
                  Text(time.format(item.time), style: muted),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        if (item.title case final title?)
          Text(title, style: theme.textTheme.titleLarge),
        if (item.sender != null && item.sender != item.title)
          Text(item.sender!, style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        Text(d.fullText, style: theme.textTheme.bodyLarge),
        if (d.messages.length > 1) ...[
          const SizedBox(height: 24),
          Text(
            'All ${d.messages.length} saved messages in this chat',
            style: theme.textTheme.titleSmall,
          ),
          for (final m in d.messages)
            Container(
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                color: m.id == item.id
                    ? theme.colorScheme.secondaryContainer
                    : theme.colorScheme.surfaceContainer,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${m.sender} · ${dayName(m.time)} ${DateFormat.Hm().format(m.time)}',
                    style: muted,
                  ),
                  Text(m.text),
                ],
              ),
            ),
        ],
        const Divider(height: 40),
        for (final (name, value) in [
          ('Also shown', d.subText),
          (
            'Status',
            !item.removed
                ? 'Still in the notification shade'
                : d.removedTime == null
                ? 'Removed'
                : 'Removed ${time.format(d.removedTime!)}',
          ),
          ('Channel', d.channel),
          ('Category', d.category),
          ('Package', item.package),
        ])
          if (value != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text('$name: $value', style: muted),
            ),
      ],
    );
  }
}

Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String body,
  required String action,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

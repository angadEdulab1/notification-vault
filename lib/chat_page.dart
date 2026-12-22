import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_icon.dart';
import 'detail_page.dart';
import 'home_page.dart' show dayName;
import 'open_app.dart';
import 'vault.dart';

/// All saved messages of one chat, newest at the bottom like in a messenger.
class ChatPage extends StatefulWidget {
  const ChatPage({required this.chat, super.key});

  /// Any message of the chat.
  final Item chat;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  static const _pageSize = 60;

  final _scroll = ScrollController();
  late final StreamSubscription<void> _changes;
  Timer? _changeTimer;

  /// Newest first; the list is drawn upside down.
  List<Item> _items = [];
  bool _loaded = false;
  bool _hasMore = true;
  bool _loadingMore = false;
  bool _newBelow = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _changes = Vault.changes.listen((_) {
      _changeTimer ??= Timer(const Duration(milliseconds: 300), () {
        _changeTimer = null;
        _onChange();
      });
    });
    _reload();
  }

  @override
  void dispose() {
    unawaited(_changes.cancel());
    _changeTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _onChange() async {
    if (!mounted) return;
    if (!_scroll.hasClients || _scroll.offset < 200) return _reload();
    // Reading older messages: say so only if the change was in this chat.
    final newest = await Vault.chat(widget.chat, limit: 1);
    if (!mounted || newest.isEmpty) return;
    if (newest.first.id == _items.firstOrNull?.id) return;
    setState(() => _newBelow = true);
  }

  Future<void> _reload() async {
    final generation = ++_generation;
    final limit = max(_pageSize, _items.length);
    final items = await Vault.chat(widget.chat, limit: limit);
    if (!mounted || generation != _generation) return;
    if (_loaded && items.isEmpty) return Navigator.of(context).pop();
    setState(() {
      _items = items;
      _hasMore = items.length == limit;
      _loaded = true;
      _loadingMore = false;
      _newBelow = false;
    });
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore || _items.isEmpty) return;
    _loadingMore = true;
    final generation = _generation;
    final more = await Vault.chat(
      widget.chat,
      after: _items.last,
      limit: _pageSize,
    );
    if (!mounted || generation != _generation) return;
    setState(() {
      _items.addAll(more);
      _hasMore = more.length == _pageSize;
      _loadingMore = false;
    });
  }

  Future<void> _actions(Item item) async {
    final action = await showModalBottomSheet<Future<void> Function()>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (icon, label, run) in [
              (
                item.starred ? Icons.star : Icons.star_border,
                item.starred ? 'Remove star' : 'Star',
                () => Vault.setStarred(item.id, on: !item.starred),
              ),
              (
                Icons.copy,
                'Copy text',
                () => Clipboard.setData(ClipboardData(text: item.text ?? '')),
              ),
              (
                Icons.info_outline,
                'Details',
                () => Navigator.of(this.context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => DetailPage(id: item.id),
                  ),
                ),
              ),
              (Icons.delete_outline, 'Delete', () => _delete(item)),
            ])
              ListTile(
                leading: Icon(icon),
                title: Text(label),
                onTap: () => Navigator.pop(context, run),
              ),
          ],
        ),
      ),
    );
    if (action == null) return;
    await action();
    if (mounted) await _reload();
  }

  Future<void> _delete(Item item) async {
    final sure = await confirm(
      context,
      title: 'Delete this message?',
      body: 'It is removed from the vault for good.',
      action: 'Delete',
    );
    if (sure) await Vault.delete(item.id);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      titleSpacing: 0,
      title: Row(
        children: [
          AppIcon(widget.chat.package, size: 32),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              widget.chat.title ?? widget.chat.label,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      actions: [
        IconButton(
          tooltip: 'Open ${widget.chat.label}',
          icon: const Icon(Icons.open_in_new),
          onPressed: () =>
              openOriginal(context, _items.firstOrNull ?? widget.chat),
        ),
      ],
    ),
    body: ListView.builder(
      controller: _scroll,
      reverse: true,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
      itemCount: _items.length,
      itemBuilder: (context, i) {
        if (i >= _items.length - 20) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _loadMore());
        }
        final item = _items[i];
        final older = i + 1 < _items.length ? _items[i + 1] : null;
        final newDay =
            older == null || !DateUtils.isSameDay(older.time, item.time);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (newDay)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  dayName(item.time),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              ),
            _Bubble(
              item,
              showSender: newDay || older.sender != item.sender,
              onTap: () => _actions(item),
            ),
          ],
        );
      },
    ),
    floatingActionButton: _newBelow
        ? FloatingActionButton.extended(
            onPressed: () {
              _scroll.jumpTo(0);
              unawaited(_reload());
            },
            icon: const Icon(Icons.arrow_downward),
            label: const Text('New'),
          )
        : null,
  );
}

class _Bubble extends StatelessWidget {
  const _Bubble(this.item, {required this.showSender, required this.onTap});

  final Item item;
  final bool showSender;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    // The capture service stores the phone owner's inline replies under this name.
    final mine = item.sender == 'You';
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.8,
        ),
        child: Card(
          margin: EdgeInsets.only(top: showSender ? 8 : 2),
          elevation: 0,
          clipBehavior: Clip.antiAlias,
          color: mine ? colors.primaryContainer : colors.surfaceContainerHigh,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (showSender && !mine && item.sender != item.title)
                    Text(
                      item.sender ?? '',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colors.primary,
                      ),
                    ),
                  Text(item.text ?? ''),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        TimeOfDay.fromDateTime(item.time).format(context),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      if (item.starred) ...[
                        const SizedBox(width: 4),
                        Icon(Icons.star, size: 14, color: colors.primary),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

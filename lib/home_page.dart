import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'app_icon.dart';
import 'apps_page.dart';
import 'chat_page.dart';
import 'detail_page.dart';
import 'settings_page.dart';
import 'status_page.dart';
import 'vault.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  static const _pageSize = 60;

  final _scroll = ScrollController();
  final _search = TextEditingController();
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _lifecycle;
  Timer? _changeTimer;
  Timer? _searchTimer;

  Filter _filter = const Filter();
  List<Item> _items = [];
  bool _loaded = false;
  bool _hasMore = true;
  bool _loadingMore = false;
  bool _newAbove = false;
  bool _searching = false;
  Status? _status;

  /// Swiped away, but still in the database until Undo is no longer offered.
  final _hidden = <int>{};

  /// Raised by every reload, so that an answer to an older question is dropped.
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _changes = Vault.changes.listen((_) {
      // Apps often post in bursts; one refresh is enough.
      _changeTimer ??= Timer(const Duration(milliseconds: 300), () {
        _changeTimer = null;
        _onChange();
      });
    });
    _lifecycle = AppLifecycleListener(onResume: _onResume);
    _onResume();
    unawaited(Vault.applyRetention());
  }

  @override
  void dispose() {
    unawaited(_changes.cancel());
    _lifecycle.dispose();
    _changeTimer?.cancel();
    _searchTimer?.cancel();
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _onResume() async {
    _onChange();
    // Asking also makes Android restart the service if it had stopped.
    final status = await Vault.status();
    if (mounted) setState(() => _status = status);
  }

  void _onChange() {
    if (!mounted) return;
    if (_scroll.hasClients && _scroll.offset > 200) {
      // Do not move the list under the reader's finger.
      setState(() => _newAbove = true);
    } else {
      unawaited(_reload());
    }
  }

  Future<void> _reload({int limit = _pageSize}) async {
    final generation = ++_generation;
    final items = await Vault.list(_filter, limit: limit);
    if (!mounted || generation != _generation) return;
    setState(() {
      _items = items.where((i) => !_hidden.contains(i.id)).toList();
      _hasMore = items.length == limit;
      _loaded = true;
      _loadingMore = false;
      _newAbove = false;
    });
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore || _items.isEmpty) return;
    _loadingMore = true;
    final generation = _generation;
    final more = await Vault.list(
      _filter,
      after: _items.last,
      limit: _pageSize,
    );
    if (!mounted || generation != _generation) return;
    setState(() {
      _items.addAll(more.where((i) => !_hidden.contains(i.id)));
      _hasMore = more.length == _pageSize;
      _loadingMore = false;
    });
  }

  void _setFilter(Filter filter) {
    setState(() => _filter = filter);
    _toTop();
  }

  void _toTop() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    unawaited(_reload());
  }

  void _onSearch(String text) {
    _searchTimer?.cancel();
    _searchTimer = Timer(
      const Duration(milliseconds: 250),
      () => _setFilter(_filter.withQuery(text)),
    );
  }

  void _closeSearch() {
    _searchTimer?.cancel();
    _search.clear();
    _searching = false;
    _setFilter(_filter.withQuery(''));
  }

  Future<void> _pickApps() async {
    final picked = await showModalBottomSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _AppPicker(selected: _filter.packages),
    );
    if (picked != null) _setFilter(_filter.withPackages(picked));
  }

  Future<void> _pickDates() async {
    final now = DateTime.now();
    final (from, to) = (_filter.from, _filter.to);
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2015),
      lastDate: now,
      initialDateRange: from == null || to == null
          ? null
          : DateTimeRange(start: from, end: to),
    );
    if (range != null) _setFilter(_filter.withDates(range.start, range.end));
  }

  Future<void> _open(Widget page) async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => page));
    if (mounted) await _onResume();
  }

  Future<void> _refreshInPlace() =>
      _reload(limit: max(_pageSize, _items.length));

  Future<void> _swipeDelete(Item item) async {
    final wholeChat = item.isMessage && _filter.groupsChats;
    setState(() {
      _hidden.add(item.id);
      _items.removeWhere((i) => i.id == item.id);
    });
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    final reason = await messenger
        .showSnackBar(
          SnackBar(
            content: Text(
              wholeChat && item.chatCount > 1
                  ? 'Chat deleted (${item.chatCount} messages)'
                  : 'Deleted',
            ),
            duration: const Duration(seconds: 5),
            persist: false,
            action: SnackBarAction(label: 'Undo', onPressed: () {}),
          ),
        )
        .closed;
    if (reason != SnackBarClosedReason.action) {
      await (wholeChat ? Vault.deleteChat(item) : Vault.delete(item.id));
    }
    _hidden.remove(item.id);
    if (mounted) await _refreshInPlace();
  }

  Future<void> _swipeStar(Item item) async {
    await Vault.setStarred(item.id, on: !item.starred);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(item.starred ? 'Star removed' : 'Starred'),
          duration: const Duration(seconds: 1),
        ),
      );
    await _refreshInPlace();
  }

  Future<void> _openItem(Item item) async {
    // Otherwise the search keyboard pops up again on return.
    FocusManager.instance.primaryFocus?.unfocus();
    final asChat = item.isMessage && _filter.groupsChats;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => asChat ? ChatPage(chat: item) : DetailPage(id: item.id),
      ),
    );
    // It may have been starred or deleted; stay at the same place in the list.
    if (mounted) await _refreshInPlace();
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    return PopScope(
      canPop: !_searching,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _closeSearch();
      },
      child: Scaffold(
        appBar: _searching
            ? AppBar(
                leading: BackButton(onPressed: _closeSearch),
                title: TextField(
                  controller: _search,
                  autofocus: true,
                  onChanged: _onSearch,
                  textInputAction: TextInputAction.search,
                  decoration: const InputDecoration(
                    hintText: 'Search title and text',
                    border: InputBorder.none,
                  ),
                ),
                actions: [
                  IconButton(
                    tooltip: 'Clear',
                    icon: const Icon(Icons.close),
                    onPressed: () {
                      _search.clear();
                      _onSearch('');
                    },
                  ),
                ],
              )
            : AppBar(
                title: const Text('Notification Vault'),
                actions: [
                  IconButton(
                    tooltip: 'Search',
                    icon: const Icon(Icons.search),
                    onPressed: () => setState(() => _searching = true),
                  ),
                  IconButton(
                    tooltip: 'Choose apps',
                    icon: const Icon(Icons.toggle_on_outlined),
                    onPressed: () => _open(const AppsPage()),
                  ),
                  IconButton(
                    tooltip: 'Settings',
                    icon: const Icon(Icons.settings_outlined),
                    onPressed: () => _open(const SettingsPage()),
                  ),
                ],
              ),
        body: Column(
          children: [
            if (status != null && !status.granted)
              MaterialBanner(
                leading: const Icon(Icons.notifications_off_outlined),
                content: const Text(
                  'Notification access is off, so nothing is being saved.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => _open(const StatusPage()),
                    child: const Text('Fix'),
                  ),
                ],
              ),
            _filterBar(),
            Expanded(child: _list()),
          ],
        ),
        floatingActionButton: _newAbove
            ? FloatingActionButton.extended(
                onPressed: _toTop,
                icon: const Icon(Icons.arrow_upward),
                label: const Text('New'),
              )
            : null,
      ),
    );
  }

  Widget _filterBar() {
    final (from, to) = (_filter.from, _filter.to);
    final day = DateFormat.MMMd();
    final apps = _filter.packages.length;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        spacing: 8,
        children: [
          FilterChip(
            avatar: Icon(_filter.starred ? Icons.star : Icons.star_border),
            label: const Text('Starred'),
            selected: _filter.starred,
            showCheckmark: false,
            onSelected: (on) => _setFilter(_filter.withStarred(on)),
          ),
          InputChip(
            avatar: const Icon(Icons.apps),
            label: Text(switch (apps) {
              0 => 'All apps',
              1 => '1 app',
              _ => '$apps apps',
            }),
            selected: apps > 0,
            showCheckmark: false,
            onPressed: _pickApps,
            onDeleted: apps > 0
                ? () => _setFilter(_filter.withPackages(const {}))
                : null,
          ),
          InputChip(
            avatar: const Icon(Icons.date_range),
            label: Text(
              from == null || to == null
                  ? 'Any date'
                  : DateUtils.isSameDay(from, to)
                  ? day.format(from)
                  : '${day.format(from)} – ${day.format(to)}',
            ),
            selected: from != null,
            showCheckmark: false,
            onPressed: _pickDates,
            onDeleted: from != null
                ? () => _setFilter(_filter.withDates(null, null))
                : null,
          ),
        ],
      ),
    );
  }

  Widget _list() {
    if (!_loaded) return const SizedBox();
    if (_items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            _filter.isEmpty
                ? 'Nothing saved yet. New notifications will appear here.'
                : 'No notification matches.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.only(bottom: 88),
      itemCount: _items.length,
      itemBuilder: (context, i) {
        if (i >= _items.length - 20) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _loadMore());
        }
        final item = _items[i];
        final tile = Dismissible(
          key: ValueKey(item.id),
          background: _SwipeHint(
            icon: Icons.delete_outline,
            label: 'Delete',
            alignment: Alignment.centerLeft,
            color: Theme.of(context).colorScheme.errorContainer,
          ),
          secondaryBackground: _SwipeHint(
            icon: item.starred ? Icons.star_border : Icons.star,
            label: item.starred ? 'Remove star' : 'Star',
            alignment: Alignment.centerRight,
            color: Theme.of(context).colorScheme.primaryContainer,
          ),
          confirmDismiss: (direction) async {
            if (direction == DismissDirection.startToEnd) return true;
            // Starring leaves the row where it is, so it slides back.
            unawaited(_swipeStar(item));
            return false;
          },
          onDismissed: (_) => _swipeDelete(item),
          child: _ItemTile(item, onTap: () => _openItem(item)),
        );
        final newDay =
            i == 0 || !DateUtils.isSameDay(_items[i - 1].time, item.time);
        if (!newDay) return tile;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text(
                dayName(item.time),
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
            tile,
          ],
        );
      },
    );
  }
}

String dayName(DateTime time) {
  final now = DateTime.now();
  if (DateUtils.isSameDay(time, now)) return 'Today';
  if (DateUtils.isSameDay(time, DateTime(now.year, now.month, now.day - 1))) {
    return 'Yesterday';
  }
  return time.year == now.year
      ? DateFormat('EEEE, d MMMM').format(time)
      : DateFormat('EEEE, d MMMM y').format(time);
}

/// What shows behind a row while it is being swiped.
class _SwipeHint extends StatelessWidget {
  const _SwipeHint({
    required this.icon,
    required this.label,
    required this.alignment,
    required this.color,
  });

  final IconData icon;
  final String label;
  final Alignment alignment;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    color: color,
    alignment: alignment,
    padding: const EdgeInsets.symmetric(horizontal: 24),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [Icon(icon), const SizedBox(width: 8), Text(label)],
    ),
  );
}

class _ItemTile extends StatelessWidget {
  const _ItemTile(this.item, {required this.onTap});

  final Item item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppIcon(item.package),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          item.chatCount > 1
                              ? '${item.label} · ${item.chatCount} messages'
                              : item.label,
                          style: small,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (item.starred) ...[
                        Icon(
                          Icons.star,
                          size: 14,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 4),
                      ],
                      Text(
                        TimeOfDay.fromDateTime(item.time).format(context),
                        style: small,
                      ),
                    ],
                  ),
                  if (item.title case final title?)
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                  if (item.preview.isNotEmpty)
                    Text(
                      item.preview,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AppPicker extends StatefulWidget {
  const _AppPicker({required this.selected});

  final Set<String> selected;

  @override
  State<_AppPicker> createState() => _AppPickerState();
}

class _AppPickerState extends State<_AppPicker> {
  late final Set<String> _selected = {...widget.selected};
  late final Future<List<AppEntry>> _apps = Vault.apps();

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.7,
      child: Column(
        children: [
          Expanded(
            child: FutureBuilder(
              future: _apps,
              builder: (_, snapshot) {
                final apps = [
                  for (final a in snapshot.data ?? const <AppEntry>[])
                    if (a.captured && a.count > 0 ||
                        _selected.contains(a.package))
                      a,
                ];
                if (snapshot.hasData && apps.isEmpty) {
                  return const Center(child: Text('No apps yet.'));
                }
                return ListView.builder(
                  itemCount: apps.length,
                  itemBuilder: (_, i) => CheckboxListTile(
                    secondary: AppIcon(apps[i].package, size: 32),
                    title: Text(apps[i].label),
                    subtitle: Text('${apps[i].count} saved'),
                    value: _selected.contains(apps[i].package),
                    onChanged: (on) => setState(
                      () => on!
                          ? _selected.add(apps[i].package)
                          : _selected.remove(apps[i].package),
                    ),
                  ),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context, <String>{}),
                  child: const Text('All apps'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => Navigator.pop(context, _selected),
                  child: const Text('Show'),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

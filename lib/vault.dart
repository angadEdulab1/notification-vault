import 'package:flutter/services.dart';

/// One saved notification, or one message of a chat, as shown in the list.
class Item {
  Item(Map<Object?, Object?> m)
    : id = m['id']! as int,
      package = m['package']! as String,
      label = m['label']! as String,
      title = m['title'] as String?,
      text = m['text'] as String?,
      sender = m['sender'] as String?,
      time = DateTime.fromMillisecondsSinceEpoch(m['post_time']! as int),
      removed = m['removed'] == 1,
      starred = m['starred'] == 1,
      isMessage = m['is_message'] == 1,
      key = m['sbn_key'] as String? ?? '',
      chatCount = m['chat_count'] as int? ?? 0;

  final int id;
  final String package;
  final String label;
  final String? title;
  final String? text;
  final String? sender;
  final DateTime time;
  final bool removed;
  final bool starred;

  /// Whether it is one message of a chat, rather than a plain notification.
  final bool isMessage;

  /// Android's key of the notification; together with the title it identifies a chat.
  final String key;

  /// Saved messages in the chat, where the list shows a chat as one row.
  final int chatCount;

  /// Group chats need the sender in front; in a one-to-one chat it equals the title.
  String get preview =>
      sender != null && sender != title ? '$sender: ${text ?? ''}' : text ?? '';
}

class ChatMessage {
  ChatMessage(Map<Object?, Object?> m)
    : id = m['id']! as int,
      sender = m['sender'] as String? ?? '',
      text = m['text'] as String? ?? '',
      time = DateTime.fromMillisecondsSinceEpoch(m['post_time']! as int);

  final int id;
  final String sender;
  final String text;
  final DateTime time;
}

class Detail {
  Detail(Map<Object?, Object?> m)
    : item = Item(m),
      bigText = m['big_text'] as String?,
      subText = m['sub_text'] as String?,
      channel = m['channel_id'] as String?,
      category = m['category'] as String?,
      removedTime = switch (m['removed_time']) {
        final int t => DateTime.fromMillisecondsSinceEpoch(t),
        _ => null,
      },
      messages = [
        for (final e in m['messages']! as List)
          ChatMessage(e as Map<Object?, Object?>),
      ];

  final Item item;
  final String? bigText;
  final String? subText;
  final String? channel;
  final String? category;
  final DateTime? removedTime;
  final List<ChatMessage> messages;

  /// The longest version of the text; big text normally repeats the short one.
  String get fullText {
    final short = item.text ?? '';
    final big = bigText ?? '';
    if (big.isEmpty || short.contains(big)) return short;
    return big.contains(short) ? big : '$short\n\n$big';
  }
}

class AppEntry {
  const AppEntry(
    this.package,
    this.label,
    this.count, {
    required this.captured,
  });

  final String package;
  final String label;
  final int count;

  /// Whether its notifications are saved and shown.
  final bool captured;
}

class Filter {
  const Filter({
    this.packages = const {},
    this.from,
    this.to,
    this.query = '',
    this.starred = false,
  });

  final Set<String> packages;
  final DateTime? from;

  /// Last day included.
  final DateTime? to;
  final String query;
  final bool starred;

  /// Chats are one row while browsing. A search or the stars are about single messages.
  bool get groupsChats => !starred && query.trim().isEmpty;

  bool get isEmpty =>
      packages.isEmpty &&
      from == null &&
      to == null &&
      !starred &&
      query.trim().isEmpty;

  Filter withQuery(String q) => Filter(
    packages: packages,
    from: from,
    to: to,
    query: q,
    starred: starred,
  );

  Filter withPackages(Set<String> p) =>
      Filter(packages: p, from: from, to: to, query: query, starred: starred);

  Filter withDates(DateTime? from, DateTime? to) => Filter(
    packages: packages,
    from: from,
    to: to,
    query: query,
    starred: starred,
  );

  Filter withStarred(bool on) =>
      Filter(packages: packages, from: from, to: to, query: query, starred: on);
}

class Status {
  const Status({
    required this.granted,
    required this.connected,
    required this.batteryExempt,
  });

  final bool granted;
  final bool connected;
  final bool batteryExempt;
}

/// The Dart side of the native database and system calls. All SQL lives in `VaultDb.kt`.
abstract final class Vault {
  static const _channel = MethodChannel('vault');

  /// Fires whenever the capture service saved or changed something.
  static final Stream<void> changes = const EventChannel(
    'vault/changes',
  ).receiveBroadcastStream();

  static final _icons = <String, Future<Uint8List?>>{};

  static Future<List<Item>> list(
    Filter f, {
    Item? after,
    required int limit,
  }) async {
    final to = f.to;
    final rows = await _channel
        .invokeListMethod<Map<Object?, Object?>>('list', {
          'packages': f.packages.toList(),
          'from': f.from?.millisecondsSinceEpoch,
          'to': to == null
              ? null
              : DateTime(to.year, to.month, to.day + 1).millisecondsSinceEpoch,
          'query': f.query,
          'starred': f.starred,
          'grouped': f.groupsChats,
          'beforeTime': after?.time.millisecondsSinceEpoch,
          'beforeId': after?.id,
          'limit': limit,
        });
    return [for (final r in rows!) Item(r)];
  }

  /// Messages of the chat that [chat] belongs to, newest first.
  static Future<List<Item>> chat(
    Item chat, {
    String query = '',
    Item? after,
    required int limit,
  }) async {
    final rows = await _channel
        .invokeListMethod<Map<Object?, Object?>>('list', {
          'chatKey': chat.key,
          'chatTitle': chat.title,
          'query': query,
          'beforeTime': after?.time.millisecondsSinceEpoch,
          'beforeId': after?.id,
          'limit': limit,
        });
    return [for (final r in rows!) Item(r)];
  }

  static Future<void> setStarred(int id, {required bool on}) =>
      _channel.invokeMethod('setStarred', {'id': id, 'on': on});

  static Future<bool> openOriginal(Item item) async =>
      (await _channel.invokeMethod<bool>('openOriginal', {
        'package': item.package,
        'key': item.key,
      }))!;

  static Future<Detail?> detail(int id) async {
    final row = await _channel.invokeMapMethod<Object?, Object?>('detail', {
      'id': id,
    });
    return row == null ? null : Detail(row);
  }

  static Future<List<AppEntry>> apps() async {
    final rows = await _channel.invokeListMethod<Map<Object?, Object?>>('apps');
    return [
      for (final r in rows!)
        AppEntry(
          r['package']! as String,
          r['label']! as String,
          r['count']! as int,
          captured: r['captured'] == 1,
        ),
    ];
  }

  /// Installed apps that can be opened, whether or not they ever notified.
  static Future<List<AppEntry>> launchableApps({required bool captured}) async {
    final rows = await _channel.invokeListMethod<Map<Object?, Object?>>(
      'launchableApps',
    );
    return [
      for (final r in rows!)
        AppEntry(
          r['package']! as String,
          r['label']! as String,
          0,
          captured: captured,
        ),
    ];
  }

  static Future<Uint8List?> icon(String package) => _icons[package] ??= _channel
      .invokeMethod<Uint8List>('icon', {'package': package});

  static Future<({int rows, int bytes})> stats() async {
    final m = await _channel.invokeMapMethod<String, int>('stats');
    return (rows: m!['rows']!, bytes: m['bytes']!);
  }

  static Future<void> delete(int id) =>
      _channel.invokeMethod('delete', {'id': id});

  /// Deletes the chat whose newest shown message is [newest]; later arrivals stay.
  static Future<void> deleteChat(Item newest) =>
      _channel.invokeMethod('deleteChat', {
        'key': newest.key,
        'title': newest.title,
        'time': newest.time.millisecondsSinceEpoch,
        'id': newest.id,
      });

  static Future<void> deleteAll() => _channel.invokeMethod('deleteAll');

  static Future<int> applyRetention() async =>
      (await _channel.invokeMethod<int>('applyRetention'))!;

  static Future<void> setCaptured(String package, {required bool on}) =>
      _channel.invokeMethod('setCaptured', {'package': package, 'on': on});

  static Future<void> setAllCaptured({required bool on}) =>
      _channel.invokeMethod('setAllCaptured', {'on': on});

  /// What applies to apps the user has not switched one by one.
  static Future<bool> newAppsCaptured() async =>
      await _setting('capture_default') != '0';

  static Future<int> retentionDays() async =>
      int.tryParse(await _setting('retention_days') ?? '') ?? 0;

  static Future<void> setRetentionDays(int days) =>
      _setSetting('retention_days', '$days');

  static Future<bool> lockEnabled() async => await _setting('app_lock') == '1';

  static Future<void> setLockEnabled({required bool on}) =>
      _setSetting('app_lock', on ? '1' : '0');

  static Future<bool> onboarded() async => await _setting('onboarded') == '1';

  static Future<void> setOnboarded() => _setSetting('onboarded', '1');

  static Future<String?> _setting(String name) =>
      _channel.invokeMethod('getSetting', {'name': name});

  static Future<void> _setSetting(String name, String value) =>
      _channel.invokeMethod('setSetting', {'name': name, 'value': value});

  static Future<Status> status() async {
    final m = await _channel.invokeMapMethod<String, bool>('status');
    return Status(
      granted: m!['granted']!,
      connected: m['connected']!,
      batteryExempt: m['batteryExempt']!,
    );
  }

  static Future<void> openListenerSettings() =>
      _channel.invokeMethod('openListenerSettings');

  static Future<void> requestIgnoreBattery() =>
      _channel.invokeMethod('requestIgnoreBattery');

  static Future<void> openAppSettings() =>
      _channel.invokeMethod('openAppSettings');

  static Future<void> share(String text) =>
      _channel.invokeMethod('share', {'text': text});

  /// Returns the number of rows written, or null if the user cancelled.
  static Future<int?> export({required bool csv}) =>
      _channel.invokeMethod('export', {'csv': csv});
}

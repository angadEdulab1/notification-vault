import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notification_vault/apps_page.dart';
import 'package:notification_vault/main.dart';

void main() {
  testWidgets('home groups by day, names group senders, and pages', (t) async {
    final now = DateTime.now();
    final calls = <Map<Object?, Object?>>[];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('vault'), (c) async {
      switch (c.method) {
        case 'list':
          final args = c.arguments as Map<Object?, Object?>;
          calls.add(args);
          final start = args['beforeId'] == null ? 0 : 60;
          return [
            for (var i = start; i < (start == 0 ? 60 : 70); i++)
              {
                'id': 1000 - i,
                'package': 'p',
                'label': 'Chat',
                'title': 'Family',
                'text': 'message $i',
                'sender': 'Asha',
                'removed': 0,
                'post_time': DateTime(
                  now.year,
                  now.month,
                  now.day - (i < 2 ? 0 : 1),
                ).millisecondsSinceEpoch,
              },
          ];
        case 'status':
          return {'granted': true, 'connected': true, 'batteryExempt': true};
        case 'applyRetention':
          return 0;
      }
      return null;
    });
    messenger.setMockStreamHandler(
      const EventChannel('vault/changes'),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );

    await t.pumpWidget(const VaultApp(locked: false, onboarded: true));
    await t.pumpAndSettle();
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Yesterday'), findsOneWidget);
    expect(find.text('Asha: message 0'), findsOneWidget);

    await t.scrollUntilVisible(
      find.text('Asha: message 69'),
      600,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    );
    expect(calls.last['beforeId'], 1000 - 59);
  });

  testWidgets('choose apps lists installed apps and switches one', (t) async {
    final switched = <Object?>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('vault'),
      (c) async {
        switch (c.method) {
          case 'apps':
            return [
              {'package': 'b', 'label': 'Bank', 'captured': 0, 'count': 3},
            ];
          case 'launchableApps':
            return [
              {'package': 'b', 'label': 'Bank'},
              {'package': 'w', 'label': 'WhatsApp'},
            ];
          case 'setCaptured':
            switched.add(c.arguments);
        }
        return null;
      },
    );
    await t.pumpWidget(const MaterialApp(home: AppsPage()));
    await t.pumpAndSettle();
    expect(find.text('All (2)'), findsOneWidget);

    await t.tap(find.text('Bank'));
    await t.pumpAndSettle();
    expect(switched, [
      {'package': 'b', 'on': true},
    ]);

    await t.tap(find.text('Off (0)'));
    await t.pumpAndSettle();
    expect(find.text('WhatsApp'), findsNothing);
  });

  testWidgets('a chat is one row that opens all its messages', (t) async {
    final calls = <MethodCall>[];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('vault'), (c) async {
      calls.add(c);
      Map<String, Object?> row(int id, String sender, String text) => {
        'id': id,
        'package': 'w',
        'label': 'WhatsApp',
        'title': 'Family',
        'text': text,
        'sender': sender,
        'removed': 0,
        'starred': 0,
        'is_message': 1,
        'sbn_key': 'k',
        'chat_count': 2,
        'post_time': DateTime.now().millisecondsSinceEpoch,
      };
      switch (c.method) {
        case 'list':
          final args = c.arguments as Map<Object?, Object?>;
          return [
            row(2, 'You', 'see you'),
            if (args['chatKey'] == 'k') row(1, 'Asha', 'dinner?'),
          ];
        case 'status':
          return {'granted': true, 'connected': true, 'batteryExempt': true};
        case 'applyRetention':
          return 0;
      }
      return null;
    });
    messenger.setMockStreamHandler(
      const EventChannel('vault/changes'),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    await t.pumpWidget(const VaultApp(locked: false, onboarded: true));
    await t.pumpAndSettle();
    expect(find.text('WhatsApp · 2 messages'), findsOneWidget);

    await t.tap(find.text('Family'));
    await t.pumpAndSettle();
    expect(find.text('dinner?'), findsOneWidget);

    await t.tap(find.text('dinner?'));
    await t.pumpAndSettle();
    await t.tap(find.text('Star'));
    await t.pumpAndSettle();
    final star = calls.singleWhere((c) => c.method == 'setStarred');
    expect(star.arguments, {'id': 1, 'on': true});
  });
}

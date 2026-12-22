import 'package:flutter/material.dart';

import 'vault.dart';

/// Opens the exact chat or page while the notification is still showing, else just the app.
Future<void> openOriginal(BuildContext context, Item item) async {
  final opened = await Vault.openOriginal(item);
  if (opened || !context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text('${item.label} cannot be opened from here')),
  );
}

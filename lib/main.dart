import 'package:flutter/material.dart';

import 'home_page.dart';
import 'lock_gate.dart';
import 'status_page.dart';
import 'vault.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final locked = await Vault.lockEnabled();
  final onboarded = await Vault.onboarded();
  runApp(VaultApp(locked: locked, onboarded: onboarded));
}

class VaultApp extends StatelessWidget {
  const VaultApp({required this.locked, required this.onboarded, super.key});

  final bool locked;
  final bool onboarded;

  static ThemeData _theme(Brightness brightness) => ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: const Color(0xFF0F4C5C),
      brightness: brightness,
    ),
  );

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Notification Vault',
    theme: _theme(Brightness.light),
    darkTheme: _theme(Brightness.dark),
    // Above the navigator, so that the lock covers every screen and dialog.
    builder: (_, child) => LockGate(initiallyLocked: locked, child: child!),
    home: onboarded ? const HomePage() : const StatusPage(onboarding: true),
  );
}

import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';

import 'vault.dart';

/// Asks for the phone's fingerprint, face or PIN. A phone without a screen lock has nothing to
/// ask for: [ifUnsupported] is returned then.
Future<bool> authenticate(String reason, {required bool ifUnsupported}) async {
  final auth = LocalAuthentication();
  try {
    if (!await auth.isDeviceSupported()) return ifUnsupported;
    return await auth.authenticate(
      localizedReason: reason,
      persistAcrossBackgrounding: true,
    );
  } on LocalAuthException catch (e) {
    return e.code == LocalAuthExceptionCode.noCredentialsSet && ifUnsupported;
  }
}

/// Covers the app until it is unlocked, and again after some time in the background.
class LockGate extends StatefulWidget {
  const LockGate({
    required this.initiallyLocked,
    required this.child,
    super.key,
  });

  final bool initiallyLocked;
  final Widget child;

  @override
  State<LockGate> createState() => _LockGateState();
}

class _LockGateState extends State<LockGate> with WidgetsBindingObserver {
  /// Long enough for a trip to the share sheet or file picker.
  static const _grace = Duration(seconds: 30);

  late bool _locked = widget.initiallyLocked;
  bool _asking = false;
  DateTime? _hiddenAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_locked) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _unlock());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_asking) return;
    if (state == AppLifecycleState.hidden) {
      _hiddenAt ??= DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      _onResumed();
    }
  }

  Future<void> _onResumed() async {
    final hiddenAt = _hiddenAt;
    _hiddenAt = null;
    if (_locked || hiddenAt == null) return;
    if (DateTime.now().difference(hiddenAt) < _grace) return;
    if (!await Vault.lockEnabled() || !mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _locked = true);
    await _unlock();
  }

  Future<void> _unlock() async {
    if (_asking) return;
    _asking = true;
    final ok = await authenticate(
      'Unlock Notification Vault',
      ifUnsupported: true,
    );
    _asking = false;
    if (ok && mounted) setState(() => _locked = false);
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      // Kept alive but invisible and out of reach, so unlocking returns to the same place.
      Visibility(visible: !_locked, maintainState: true, child: widget.child),
      if (_locked)
        Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.lock_outline, size: 56),
                const SizedBox(height: 16),
                Text(
                  'Notification Vault is locked',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 24),
                FilledButton.icon(
                  onPressed: _unlock,
                  icon: const Icon(Icons.fingerprint),
                  label: const Text('Unlock'),
                ),
              ],
            ),
          ),
        ),
    ],
  );
}

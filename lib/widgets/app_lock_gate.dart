import 'dart:async';

import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';

import '../services/key_storage_service.dart';
import '../services/ssh_session_manager.dart';
import '../theme/app_theme.dart';

/// App-wide privacy gate. It wraps the Navigator so terminal, SFTP and key
/// screens are all covered when the app returns from the background.
class AppLockGate extends StatefulWidget {
  final Widget child;

  const AppLockGate({super.key, required this.child});

  static const _preferenceKey = 'app_biometric_lock_enabled';
  static final ValueNotifier<bool> enabled = ValueNotifier(false);

  static bool get isEnabled => enabled.value;

  static Future<void> setEnabled(bool value) async {
    await KeyStorageService.writeSetting(_preferenceKey, value.toString());
    enabled.value = value;
  }

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate>
    with WidgetsBindingObserver {
  final LocalAuthentication _auth = LocalAuthentication();
  bool _loaded = false;
  bool _locked = false;
  bool _authenticating = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppLockGate.enabled.addListener(_onEnabledChanged);
    _loadPreference();
  }

  Future<void> _loadPreference() async {
    final enabled =
        await KeyStorageService.readSetting(AppLockGate._preferenceKey) == 'true';
    AppLockGate.enabled.value = enabled;
    if (!mounted) return;
    setState(() {
      _loaded = true;
      _locked = enabled;
    });
    if (enabled) _authenticate();
  }

  void _onEnabledChanged() {
    if (!AppLockGate.isEnabled && mounted && _locked) {
      setState(() {
        _locked = false;
        _error = null;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Re-home active Mosh UDP sessions after Wi-Fi/cellular hand-offs or
      // when the OS suspends the app in the background.
      for (final session in SshSessionManager.activeSessions) {
        final mosh = session.moshSession;
        if (mosh != null) {
          unawaited(mosh.rehome().catchError((_) {}));
        }
      }
    }
    if (!AppLockGate.isEnabled) return;
    if (state == AppLifecycleState.paused) {
      if (mounted) setState(() => _locked = true);
    }
  }

  Future<void> _authenticate() async {
    if (_authenticating || !AppLockGate.isEnabled || !mounted) return;
    _authenticating = true;
    try {
      final supported = await _auth.isDeviceSupported();
      if (!supported) {
        if (mounted) {
          setState(() => _error =
              'Device authentication is unavailable. App access remains locked.');
        }
        return;
      }
      final authenticated = await _auth.authenticate(
        localizedReason: 'Unlock Savun to access SSH sessions and keys',
        options: const AuthenticationOptions(
          biometricOnly: false,
          stickyAuth: true,
        ),
      );
      if (mounted && authenticated) {
        setState(() {
          _locked = false;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Authentication failed: $e');
    } finally {
      _authenticating = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AppLockGate.enabled.removeListener(_onEnabledChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded || !_locked) return widget.child;
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeSemantics(child: AbsorbPointer(child: widget.child)),
        Positioned.fill(
          child: ColoredBox(
            color: AppTheme.bg,
            child: SafeArea(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.lock_outline,
                          color: AppTheme.accent, size: 56),
                      const SizedBox(height: 18),
                      const Text(
                        'Savun is locked',
                        style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontSize: 22,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Authenticate to return to your terminals and SSH keys.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: AppTheme.textSecondary),
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: 16),
                        Text(_error!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: AppTheme.danger)),
                      ],
                      const SizedBox(height: 24),
                      FilledButton.icon(
                        onPressed: _authenticating ? null : _authenticate,
                        icon: const Icon(Icons.fingerprint),
                        label: Text(_authenticating ? 'Checking…' : 'Unlock'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

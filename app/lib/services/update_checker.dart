import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_info.dart';
import 'update_service.dart';

/// Checks for a newer web build on startup, whenever the app returns to the
/// foreground, and every 30 minutes.
///
/// * On a fresh start nothing can be lost, so the app reloads itself straight
///   away — but only once per server build, so a stubborn cache can never
///   cause a reload loop.
/// * While the app is already running, [onUpdateAvailable] is called so the
///   UI can offer an "Update" button instead of interrupting the user.
class UpdateChecker {
  UpdateChecker({required this.onUpdateAvailable});

  final void Function(int latestBuild) onUpdateAvailable;

  static const String _attemptedBuildKey = 'zymo_update_attempted_build';
  static const Duration _minInterval = Duration(minutes: 5);
  static const Duration _periodicInterval = Duration(minutes: 30);

  AppLifecycleListener? _lifecycle;
  Timer? _timer;
  DateTime? _lastCheck;
  bool _checking = false;
  bool _notified = false;

  static int get currentBuild => int.tryParse(AppInfo.buildNumber) ?? 0;

  void start() {
    if (!UpdateService.isSupported) return;
    _lifecycle = AppLifecycleListener(onResume: () => _check(isStartup: false));
    _timer = Timer.periodic(_periodicInterval, (_) => _check(isStartup: false));
    _check(isStartup: true);
  }

  void dispose() {
    _lifecycle?.dispose();
    _timer?.cancel();
  }

  Future<void> _check({required bool isStartup}) async {
    if (_checking) return;
    final now = DateTime.now();
    if (!isStartup &&
        _lastCheck != null &&
        now.difference(_lastCheck!) < _minInterval) {
      return;
    }
    _checking = true;
    _lastCheck = now;
    try {
      final latest = await UpdateService.fetchLatestBuildNumber();
      if (latest == null || latest <= currentBuild) return;

      final prefs = await SharedPreferences.getInstance();
      final attempted = prefs.getInt(_attemptedBuildKey);
      if (isStartup && attempted != latest && !UpdateService.hasPendingDeepLink) {
        debugPrint('[Update] Build $latest available (running $currentBuild), reloading');
        await prefs.setInt(_attemptedBuildKey, latest);
        await UpdateService.reloadToLatest();
        return;
      }

      if (_notified) return;
      _notified = true;
      onUpdateAvailable(latest);
    } finally {
      _checking = false;
    }
  }

  /// Called when the user taps "Update".
  static Future<void> applyUpdate() async {
    final latest = await UpdateService.fetchLatestBuildNumber();
    if (latest != null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_attemptedBuildKey, latest);
    }
    await UpdateService.reloadToLatest();
  }
}

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_info.dart';
import 'native_update_service.dart';
import 'update_service.dart';

/// Checks for a newer build on startup, whenever the app returns to the
/// foreground, and every 30 minutes.
///
/// Web / PWA:
/// * On a fresh start nothing can be lost, so the app reloads itself straight
///   away — but only once per server build, so a stubborn cache can never
///   cause a reload loop.
/// * While the app is already running, [onUpdateAvailable] is called so the
///   UI can offer an "Update" button instead of interrupting the user.
///
/// Android / iOS apps: when `app-version.json` lists a newer build,
/// [onNativeUpdateAvailable] is called so the UI can offer the download.
/// It returns false if the prompt couldn't be shown right now (e.g. during a
/// call), in which case we try again on the next check.
class UpdateChecker {
  UpdateChecker({required this.onUpdateAvailable, this.onNativeUpdateAvailable});

  final void Function(int latestBuild) onUpdateAvailable;
  final bool Function(NativeRelease release)? onNativeUpdateAvailable;

  static const String _attemptedBuildKey = 'zymo_update_attempted_build';
  static const Duration _minInterval = Duration(minutes: 5);
  static const Duration _periodicInterval = Duration(minutes: 30);

  AppLifecycleListener? _lifecycle;
  Timer? _timer;
  DateTime? _lastCheck;
  bool _checking = false;
  bool _notified = false;
  int? _nativePromptedBuild;

  static int get currentBuild => int.tryParse(AppInfo.buildNumber) ?? 0;

  void start() {
    if (!UpdateService.isSupported && !NativeUpdateService.isSupported) return;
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
      if (!UpdateService.isSupported) {
        await _checkNative();
        return;
      }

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

  Future<void> _checkNative() async {
    final callback = onNativeUpdateAvailable;
    if (callback == null) return;
    final release = await NativeUpdateService.fetchLatest();
    if (release == null || release.build <= currentBuild) return;
    if (_nativePromptedBuild == release.build) return; // once per app session
    if (callback(release)) {
      _nativePromptedBuild = release.build;
    } else {
      _lastCheck = null; // couldn't show it now; retry on the next resume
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

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../config/webrtc_config.dart';
import 'signaling_service.dart';

/// Someone's public profile: the name and "about" they chose, and the version
/// of their photo (null when they have none).
class UserProfile {
  const UserProfile({this.name = '', this.about = '', this.avatarVersion, this.fetchedAtMs = 0});

  final String name;
  final String about;
  final int? avatarVersion;
  final int fetchedAtMs;

  Map<String, dynamic> toJson() => {
        'name': name,
        'about': about,
        if (avatarVersion != null) 'v': avatarVersion,
        't': fetchedAtMs,
      };

  factory UserProfile.fromJson(Map<String, dynamic> json) => UserProfile(
        name: '${json['name'] ?? ''}',
        about: '${json['about'] ?? ''}',
        avatarVersion: (json['v'] as num?)?.toInt(),
        fetchedAtMs: (json['t'] as num?)?.toInt() ?? 0,
      );
}

/// Profile names and photos, like WhatsApp: each user sets their own; others
/// see them next to their ID. Profiles are fetched from the server in batches
/// and cached on this device.
class ProfileService {
  ProfileService._();

  static final ProfileService instance = ProfileService._();

  static const String _storageKey = 'zymo_profiles_v1';
  static const Duration _maxAge = Duration(minutes: 30);
  static const int maxNameLength = 25;
  static const int maxAboutLength = 140;

  final ValueNotifier<int> changes = ValueNotifier<int>(0);
  final Map<String, UserProfile> _profiles = {};
  final Set<String> _wanted = {};
  Timer? _batchTimer;
  bool _loaded = false;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        decoded.forEach((id, v) {
          if (v is Map) _profiles[id] = UserProfile.fromJson(Map<String, dynamic>.from(v));
        });
      }
    } catch (e) {
      debugPrint('[Profiles] Could not load cache: $e');
    }
    changes.value++;
  }

  UserProfile? profileOf(String personalId) => _profiles[personalId];

  /// The name someone gave themselves, or null.
  String? nameOf(String personalId) {
    final n = _profiles[personalId]?.name.trim();
    return (n == null || n.isEmpty) ? null : n;
  }

  /// URL of someone's profile photo, or null when they have none.
  String? avatarUrl(String personalId) {
    final v = _profiles[personalId]?.avatarVersion;
    if (v == null) return null;
    return '${WebRtcConfig.signalingServerUrl}/api/profile/avatar/$personalId?v=$v';
  }

  /// Asks for [personalId]'s profile if it is missing or old. Requests made
  /// close together go to the server as one batch.
  void ensure(String personalId) {
    if (personalId.isEmpty) return;
    final p = _profiles[personalId];
    final fresh = p != null &&
        DateTime.now().millisecondsSinceEpoch - p.fetchedAtMs < _maxAge.inMilliseconds;
    if (fresh || !_wanted.add(personalId)) return;
    _batchTimer ??= Timer(const Duration(milliseconds: 400), _fetchWanted);
  }

  Future<void> refresh(Iterable<String> ids) async {
    _wanted.addAll(ids.where((id) => id.isNotEmpty));
    _batchTimer?.cancel();
    await _fetchWanted();
  }

  Future<void> _fetchWanted() async {
    _batchTimer = null;
    if (_wanted.isEmpty) return;
    final ids = _wanted.take(100).toList();
    _wanted.removeAll(ids);
    final res = await SignalingService.instance.getProfiles(ids);
    if (res == null) return; // offline: try again on the next ensure()
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final id in ids) {
      final p = res[id];
      _profiles[id] = p is Map
          ? UserProfile(
              name: '${p['name'] ?? ''}',
              about: '${p['about'] ?? ''}',
              avatarVersion: (p['avatarVersion'] as num?)?.toInt(),
              fetchedAtMs: now,
            )
          : UserProfile(fetchedAtMs: now);
    }
    await _persist();
    changes.value++;
    if (_wanted.isNotEmpty) _batchTimer ??= Timer(const Duration(milliseconds: 400), _fetchWanted);
  }

  /// Saves my own name and "about". Returns null on success, else a message.
  Future<String?> saveMine(String myId, {required String name, required String about}) async {
    final error = await SignalingService.instance.setProfile(
      name: name.trim(),
      about: about.trim(),
    );
    if (error != null) {
      return error == 'NETWORK'
          ? 'Not connected. Check your internet and try again.'
          : 'Could not save your profile ($error).';
    }
    final old = _profiles[myId];
    _profiles[myId] = UserProfile(
      name: name.trim(),
      about: about.trim(),
      avatarVersion: old?.avatarVersion,
      fetchedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _persist();
    changes.value++;
    return null;
  }

  /// Sets my profile photo from any image file ([bytes]): cropped to a square
  /// and scaled to 320×320 on this device first. Null [bytes] removes it.
  Future<String?> setMyPhoto(String myId, Uint8List? bytes) async {
    String? base64Png;
    if (bytes != null) {
      final square = await _squarePng(bytes, 320);
      if (square == null) return 'This picture could not be read. Try a JPG or PNG photo.';
      base64Png = base64Encode(square);
    }
    try {
      final response = await http.post(
        Uri.parse('${WebRtcConfig.signalingServerUrl}/api/profile/avatar'),
        headers: {
          'Content-Type': 'application/json',
          ...await SignalingService.instance.authHeaders(),
        },
        body: jsonEncode(bytes == null ? {'remove': true} : {'base64Data': base64Png}),
      );
      if (response.statusCode == 429) return 'Too many changes. Please try again later.';
      if (response.statusCode != 200) return 'Could not save the photo (${response.statusCode}).';
      final json = jsonDecode(response.body) as Map<String, dynamic>;
      final old = _profiles[myId] ?? const UserProfile();
      _profiles[myId] = UserProfile(
        name: old.name,
        about: old.about,
        avatarVersion: (json['avatarVersion'] as num?)?.toInt(),
        fetchedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      await _persist();
      changes.value++;
      return null;
    } catch (_) {
      return 'Not connected. Check your internet and try again.';
    }
  }

  /// Centre square of the picture, [size]×[size], as PNG.
  static Future<Uint8List?> _squarePng(Uint8List bytes, int size) async {
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final img = frame.image;
      final side = img.width < img.height ? img.width : img.height;
      final src = ui.Rect.fromLTWH(
        (img.width - side) / 2,
        (img.height - side) / 2,
        side.toDouble(),
        side.toDouble(),
      );
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawImageRect(
        img,
        src,
        ui.Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
        ui.Paint()..filterQuality = ui.FilterQuality.high,
      );
      final out = await recorder.endRecording().toImage(size, size);
      final data = await out.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      out.dispose();
      return data?.buffer.asUint8List();
    } catch (e) {
      debugPrint('[Profiles] Could not read picture: $e');
      return null;
    }
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _storageKey,
        jsonEncode(_profiles.map((k, v) => MapEntry(k, v.toJson()))),
      );
    } catch (e) {
      debugPrint('[Profiles] Could not save cache: $e');
    }
  }
}

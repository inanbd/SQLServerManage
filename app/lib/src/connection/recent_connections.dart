import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'connection_profile.dart';

/// Stores the most recently used connection profiles.
///
/// Only [ConnectionProfile] is persisted: passwords and access tokens are
/// never written to disk.
abstract class RecentConnectionsStore {
  Future<List<ConnectionProfile>> load();

  /// Moves [profile] to the front of the list (adding it if new).
  Future<void> remember(ConnectionProfile profile);

  Future<void> forget(ConnectionProfile profile);
}

class SharedPreferencesRecentConnectionsStore
    implements RecentConnectionsStore {
  SharedPreferencesRecentConnectionsStore({this.maxEntries = 10});

  static const _key = 'recent_connections_v1';
  final int maxEntries;

  @override
  Future<List<ConnectionProfile>> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null) return const [];
      final list = jsonDecode(raw) as List<Object?>;
      return [
        for (final item in list)
          if (item is Map<String, Object?>) ConnectionProfile.fromJson(item),
      ];
    } catch (_) {
      // Corrupt or unavailable storage must never block connecting.
      return const [];
    }
  }

  @override
  Future<void> remember(ConnectionProfile profile) async {
    final current = await load();
    final updated = [
      profile,
      ...current.where((p) => p.key != profile.key),
    ].take(maxEntries).toList();
    await _save(updated);
  }

  @override
  Future<void> forget(ConnectionProfile profile) async {
    final current = await load();
    await _save(current.where((p) => p.key != profile.key).toList());
  }

  Future<void> _save(List<ConnectionProfile> profiles) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode([for (final p in profiles) p.toJson()]),
      );
    } catch (_) {
      // Best effort.
    }
  }
}

/// In-memory store, used by tests.
class MemoryRecentConnectionsStore implements RecentConnectionsStore {
  MemoryRecentConnectionsStore([List<ConnectionProfile>? initial])
    : _profiles = [...?initial];

  final List<ConnectionProfile> _profiles;

  @override
  Future<List<ConnectionProfile>> load() async => List.of(_profiles);

  @override
  Future<void> remember(ConnectionProfile profile) async {
    _profiles
      ..removeWhere((p) => p.key == profile.key)
      ..insert(0, profile);
  }

  @override
  Future<void> forget(ConnectionProfile profile) async {
    _profiles.removeWhere((p) => p.key == profile.key);
  }
}

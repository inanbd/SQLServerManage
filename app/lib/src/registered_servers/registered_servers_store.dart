import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../connection/connection_profile.dart';

/// A saved connection in Registered Servers.
class RegisteredServer {
  const RegisteredServer({
    required this.id,
    required this.name,
    required this.profile,
    this.description = '',
  });

  final String id;

  /// Display name (defaults to the server name).
  final String name;
  final String description;

  /// Non-secret connection settings; secrets stay in the keychain.
  final ConnectionProfile profile;

  RegisteredServer copyWith({
    String? name,
    String? description,
    ConnectionProfile? profile,
  }) => RegisteredServer(
    id: id,
    name: name ?? this.name,
    description: description ?? this.description,
    profile: profile ?? this.profile,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    if (description.isNotEmpty) 'description': description,
    'profile': profile.toJson(),
  };

  static RegisteredServer? fromJson(Object? json) {
    if (json is! Map<String, Object?>) return null;
    final profile = json['profile'];
    final id = json['id'];
    if (id is! String || profile is! Map<String, Object?>) return null;
    final p = ConnectionProfile.fromJson(profile);
    return RegisteredServer(
      id: id,
      name: json['name'] as String? ?? p.server,
      description: json['description'] as String? ?? '',
      profile: p,
    );
  }
}

/// A folder of registered servers.
class ServerGroup {
  const ServerGroup({
    required this.id,
    required this.name,
    this.servers = const [],
  });

  final String id;
  final String name;
  final List<RegisteredServer> servers;

  ServerGroup copyWith({String? name, List<RegisteredServer>? servers}) =>
      ServerGroup(
        id: id,
        name: name ?? this.name,
        servers: servers ?? this.servers,
      );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'servers': [for (final s in servers) s.toJson()],
  };

  static ServerGroup? fromJson(Object? json) {
    if (json is! Map<String, Object?>) return null;
    final id = json['id'];
    if (id is! String) return null;
    return ServerGroup(
      id: id,
      name: json['name'] as String? ?? 'Group',
      servers: [
        for (final s in (json['servers'] as List<Object?>? ?? const []))
          ?RegisteredServer.fromJson(s),
      ],
    );
  }
}

/// Everything in Registered Servers.
class RegisteredServersData {
  const RegisteredServersData(this.groups);

  final List<ServerGroup> groups;

  static const schemaVersion = 1;

  Map<String, Object?> toJson() => {
    'version': schemaVersion,
    'groups': [for (final g in groups) g.toJson()],
  };

  /// Parses stored JSON; unknown future versions and corrupt data yield
  /// `null` so the caller can fall back to defaults without losing them.
  static RegisteredServersData? fromJson(Object? json) {
    if (json is! Map<String, Object?>) return null;
    final version = json['version'];
    if (version is! int || version > schemaVersion) return null;
    return RegisteredServersData([
      for (final g in (json['groups'] as List<Object?>? ?? const []))
        ?ServerGroup.fromJson(g),
    ]);
  }
}

/// Persistence for Registered Servers.
abstract class RegisteredServersStore {
  /// `null` when nothing has been saved yet.
  Future<RegisteredServersData?> load();
  Future<void> save(RegisteredServersData data);
}

class SharedPreferencesRegisteredServersStore
    implements RegisteredServersStore {
  static const key = 'registered_servers_v1';

  @override
  Future<RegisteredServersData?> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      return raw == null
          ? null
          : RegisteredServersData.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> save(RegisteredServersData data) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, jsonEncode(data.toJson()));
  }
}

class MemoryRegisteredServersStore implements RegisteredServersStore {
  MemoryRegisteredServersStore([this.data]);

  RegisteredServersData? data;
  int saves = 0;

  @override
  Future<RegisteredServersData?> load() async => data;

  @override
  Future<void> save(RegisteredServersData data) async {
    // Round-trip through JSON like the real store.
    this.data = RegisteredServersData.fromJson(
      jsonDecode(jsonEncode(data.toJson())),
    );
    saves++;
  }
}

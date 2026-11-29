import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../connection/connection_profile.dart';
import '../data/providers.dart';
import 'registered_servers_store.dart';

/// Registered Servers state with CRUD operations. Every change is saved.
class RegisteredServersNotifier extends AsyncNotifier<RegisteredServersData> {
  static const defaultGroupName = 'Local Server Group';

  final _random = Random();

  RegisteredServersStore get _store => ref.read(registeredServersStoreProvider);

  @override
  Future<RegisteredServersData> build() async {
    final loaded = await _store.load();
    if (loaded != null && loaded.groups.isNotEmpty) return loaded;
    return RegisteredServersData([
      ServerGroup(id: _newId('g'), name: defaultGroupName),
    ]);
  }

  String _newId(String prefix) =>
      '$prefix${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
      '${_random.nextInt(1 << 20).toRadixString(36)}';

  Future<RegisteredServersData> _current() async => state.value ?? await future;

  Future<void> _update(
    List<ServerGroup> Function(List<ServerGroup> groups) change,
  ) async {
    final data = await _current();
    final next = RegisteredServersData(change(List.of(data.groups)));
    state = AsyncData(next);
    await _store.save(next);
  }

  Future<String> addGroup(String name) async {
    final id = _newId('g');
    await _update((g) => [...g, ServerGroup(id: id, name: name.trim())]);
    return id;
  }

  Future<void> renameGroup(String groupId, String name) => _update(
    (groups) => [
      for (final g in groups)
        g.id == groupId ? g.copyWith(name: name.trim()) : g,
    ],
  );

  /// Deletes a group and the registrations in it.
  Future<void> deleteGroup(String groupId) => _update(
    (groups) => [
      for (final g in groups)
        if (g.id != groupId) g,
    ],
  );

  Future<RegisteredServer> addServer(
    String groupId,
    ConnectionProfile profile, {
    String? name,
    String description = '',
  }) async {
    final server = RegisteredServer(
      id: _newId('s'),
      name: (name == null || name.trim().isEmpty)
          ? profile.server
          : name.trim(),
      description: description,
      profile: profile,
    );
    await _update(
      (groups) => [
        for (final g in groups)
          g.id == groupId ? g.copyWith(servers: [...g.servers, server]) : g,
      ],
    );
    return server;
  }

  Future<void> updateServer(RegisteredServer server) => _update(
    (groups) => [
      for (final g in groups)
        g.copyWith(
          servers: [for (final s in g.servers) s.id == server.id ? server : s],
        ),
    ],
  );

  Future<void> deleteServer(String serverId) => _update(
    (groups) => [
      for (final g in groups)
        g.copyWith(
          servers: [
            for (final s in g.servers)
              if (s.id != serverId) s,
          ],
        ),
    ],
  );

  Future<void> moveServer(String serverId, String toGroupId) =>
      _update((groups) {
        RegisteredServer? moving;
        for (final g in groups) {
          for (final s in g.servers) {
            if (s.id == serverId) moving = s;
          }
        }
        if (moving == null) return groups;
        return [
          for (final g in groups)
            g.copyWith(
              servers: [
                for (final s in g.servers)
                  if (s.id != serverId) s,
                if (g.id == toGroupId) moving,
              ],
            ),
        ];
      });

  /// The group containing [serverId], if any.
  String? groupOf(String serverId) {
    for (final g in state.value?.groups ?? const <ServerGroup>[]) {
      if (g.servers.any((s) => s.id == serverId)) return g.id;
    }
    return null;
  }
}

final registeredServersProvider =
    AsyncNotifierProvider<RegisteredServersNotifier, RegisteredServersData>(
      RegisteredServersNotifier.new,
    );

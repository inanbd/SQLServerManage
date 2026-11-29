import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../connection/recent_connections.dart';
import 'database_session.dart';

/// Opens database sessions. Tests override this with a fake.
final sessionFactoryProvider =
    Provider<SessionFactory>((ref) => const TdsSessionFactory());

/// Persists recently used connections (never passwords or tokens).
final recentConnectionsStoreProvider = Provider<RecentConnectionsStore>(
  (ref) => SharedPreferencesRecentConnectionsStore(),
);

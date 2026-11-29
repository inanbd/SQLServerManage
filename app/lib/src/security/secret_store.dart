import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Where secrets live: passwords, client secrets and Entra refresh tokens.
///
/// Nothing secret is ever written to shared preferences; profiles keep only
/// a key that points into this store.
abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// The OS keychain is missing, locked or refused the operation.
class SecretStoreUnavailable implements Exception {
  const SecretStoreUnavailable(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() => 'SecretStoreUnavailable: $message';
}

/// Secrets in the platform keychain via flutter_secure_storage:
/// Keychain (macOS/iOS), Android Keystore-backed storage, Windows
/// Credential Manager/DPAPI, and the Secret Service (GNOME Keyring,
/// KWallet) through libsecret on Linux.
class KeychainSecretStore implements SecretStore {
  KeychainSecretStore([FlutterSecureStorage? storage])
    : _storage = storage ?? _defaultStorage();

  static const _prefix = 'sqlservermanage.';

  final FlutterSecureStorage _storage;

  static FlutterSecureStorage _defaultStorage() {
    // The data-protection keychain needs a keychain-access-groups
    // entitlement and provisioning profile on macOS; the legacy keychain
    // does not and is just as private to the signed app.
    if (Platform.isMacOS) {
      return const FlutterSecureStorage(
        mOptions: MacOsOptions(usesDataProtectionKeychain: false),
      );
    }
    return const FlutterSecureStorage();
  }

  Future<T> _guard<T>(Future<T> Function() op) async {
    try {
      return await op();
    } on PlatformException catch (e) {
      throw SecretStoreUnavailable(
        'The system keychain is not available (${e.message ?? e.code}).',
        e,
      );
    } on MissingPluginException catch (e) {
      throw SecretStoreUnavailable(
        'Secure storage is not supported on this platform.',
        e,
      );
    }
  }

  @override
  Future<String?> read(String key) =>
      _guard(() => _storage.read(key: '$_prefix$key'));

  @override
  Future<void> write(String key, String value) =>
      _guard(() => _storage.write(key: '$_prefix$key', value: value));

  @override
  Future<void> delete(String key) =>
      _guard(() => _storage.delete(key: '$_prefix$key'));
}

/// In-memory store for tests (and a fallback when no keychain exists).
class MemorySecretStore implements SecretStore {
  MemorySecretStore({this.available = true});

  /// When `false`, every call throws [SecretStoreUnavailable] (simulates a
  /// locked or missing keychain).
  bool available;
  final Map<String, String> values = {};

  void _check() {
    if (!available) {
      throw const SecretStoreUnavailable('The system keychain is locked.');
    }
  }

  @override
  Future<String?> read(String key) async {
    _check();
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    _check();
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _check();
    values.remove(key);
  }
}

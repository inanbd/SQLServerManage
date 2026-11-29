/// Microsoft Entra ID token acquisition for Azure SQL, in pure Dart.
///
/// ```dart
/// final client = EntraClient(config: const EntraConfig(tenant: 'contoso.com'));
/// final token = await client.acquireByDeviceCode(
///   onCode: (info) => print(info.message),
/// );
/// // Hand token.accessToken to the TDS driver (EntraTokenAuthentication).
/// ```
library;

export 'src/cache.dart';
export 'src/client.dart'
    show BrowserLauncher, DeviceCodeInfo, EntraClient, base64UrlNoPad;
export 'src/config.dart';
export 'src/errors.dart';
export 'src/token.dart';

import 'dart:io';

/// The platform the app runs on, as far as feature availability goes.
/// Injected through a provider so tests can pretend to be Windows or a
/// phone.
class HostPlatform {
  const HostPlatform({required this.isWindows, required this.isDesktop});

  factory HostPlatform.current() => HostPlatform(
    isWindows: Platform.isWindows,
    isDesktop: Platform.isWindows || Platform.isMacOS || Platform.isLinux,
  );

  static const windows = HostPlatform(isWindows: true, isDesktop: true);
  static const linux = HostPlatform(isWindows: false, isDesktop: true);
  static const mobile = HostPlatform(isWindows: false, isDesktop: false);

  final bool isWindows;
  final bool isDesktop;
}

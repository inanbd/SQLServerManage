import 'dart:io' show Platform;

import '../exceptions.dart';
import 'sspi.dart';
import 'windows_sspi.dart';

/// SSPI context for Windows integrated authentication as the current user.
SspiContext createIntegratedSspiContext(String host, int port) {
  if (!Platform.isWindows) {
    throw const SqlUnsupportedException(
        'Windows integrated authentication is only available on Windows. '
        'Use Windows Authentication (NTLM) with a user name and password.');
  }
  return WindowsSspiContext(sqlServerSpn(host, port));
}

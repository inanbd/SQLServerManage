// Windows integrated authentication through SSPI (secur32.dll).
//
// Uses the "Negotiate" package, which picks Kerberos when the SPN is
// registered and falls back to NTLM otherwise, with the credentials of the
// signed-in Windows user. Only loaded on Windows.
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../exceptions.dart';
import 'sspi.dart';

final class _SecHandle extends Struct {
  @IntPtr()
  external int dwLower;
  @IntPtr()
  external int dwUpper;
}

final class _SecBuffer extends Struct {
  @Uint32()
  external int cbBuffer;
  @Uint32()
  external int bufferType;
  external Pointer<Uint8> pvBuffer;
}

final class _SecBufferDesc extends Struct {
  @Uint32()
  external int ulVersion;
  @Uint32()
  external int cBuffers;
  external Pointer<_SecBuffer> pBuffers;
}

typedef _AcquireNative = Int32 Function(
    Pointer<Utf16> principal,
    Pointer<Utf16> package,
    Uint32 credentialUse,
    Pointer<Void> logonId,
    Pointer<Void> authData,
    Pointer<Void> getKeyFn,
    Pointer<Void> getKeyArgument,
    Pointer<_SecHandle> credential,
    Pointer<Int64> expiry);
typedef _AcquireDart = int Function(
    Pointer<Utf16>,
    Pointer<Utf16>,
    int,
    Pointer<Void>,
    Pointer<Void>,
    Pointer<Void>,
    Pointer<Void>,
    Pointer<_SecHandle>,
    Pointer<Int64>);

typedef _InitNative = Int32 Function(
    Pointer<_SecHandle> credential,
    Pointer<_SecHandle> context,
    Pointer<Utf16> targetName,
    Uint32 contextReq,
    Uint32 reserved1,
    Uint32 targetDataRep,
    Pointer<_SecBufferDesc> input,
    Uint32 reserved2,
    Pointer<_SecHandle> newContext,
    Pointer<_SecBufferDesc> output,
    Pointer<Uint32> contextAttr,
    Pointer<Int64> expiry);
typedef _InitDart = int Function(
    Pointer<_SecHandle>,
    Pointer<_SecHandle>,
    Pointer<Utf16>,
    int,
    int,
    int,
    Pointer<_SecBufferDesc>,
    int,
    Pointer<_SecHandle>,
    Pointer<_SecBufferDesc>,
    Pointer<Uint32>,
    Pointer<Int64>);

typedef _HandleNative = Int32 Function(Pointer<_SecHandle>);
typedef _HandleDart = int Function(Pointer<_SecHandle>);
typedef _FreeBufferNative = Int32 Function(Pointer<Void>);
typedef _FreeBufferDart = int Function(Pointer<Void>);

const _secpkgCredOutbound = 2;
const _securityNativeDrep = 0x10;
const _secbufferVersion = 0;
const _secbufferToken = 2;
const _iscReqDelegate = 0x00000001;
const _iscReqMutualAuth = 0x00000002;
const _iscReqAllocateMemory = 0x00000100;
const _iscReqConnection = 0x00000800;
const _secEOk = 0;
const _secIContinueNeeded = 0x00090312;

class _Secur32 {
  _Secur32._(DynamicLibrary lib)
      : acquire = lib.lookupFunction<_AcquireNative, _AcquireDart>(
            'AcquireCredentialsHandleW'),
        initialize = lib.lookupFunction<_InitNative, _InitDart>(
            'InitializeSecurityContextW'),
        deleteContext = lib.lookupFunction<_HandleNative, _HandleDart>(
            'DeleteSecurityContext'),
        freeCredentials = lib.lookupFunction<_HandleNative, _HandleDart>(
            'FreeCredentialsHandle'),
        freeBuffer = lib.lookupFunction<_FreeBufferNative, _FreeBufferDart>(
            'FreeContextBuffer');

  static final instance = _Secur32._(DynamicLibrary.open('secur32.dll'));

  final _AcquireDart acquire;
  final _InitDart initialize;
  final _HandleDart deleteContext;
  final _HandleDart freeCredentials;
  final _FreeBufferDart freeBuffer;
}

/// SSPI "Negotiate" client context for the current Windows user.
class WindowsSspiContext implements SspiContext {
  WindowsSspiContext(this.targetSpn) {
    final api = _Secur32.instance;
    final package = 'Negotiate'.toNativeUtf16();
    try {
      final status = api.acquire(nullptr, package, _secpkgCredOutbound, nullptr,
          nullptr, nullptr, nullptr, _credential, _expiry);
      if (status != _secEOk) {
        _free();
        throw SqlConnectionException(
            'Windows authentication failed: AcquireCredentialsHandle '
            'returned 0x${_hex(status)}.');
      }
      _hasCredential = true;
    } finally {
      calloc.free(package);
    }
  }

  final String targetSpn;
  final Pointer<_SecHandle> _credential = calloc<_SecHandle>();
  final Pointer<_SecHandle> _context = calloc<_SecHandle>();
  final Pointer<Int64> _expiry = calloc<Int64>();
  bool _hasCredential = false;
  bool _hasContext = false;
  bool _complete = false;
  bool _disposed = false;

  @override
  bool get isComplete => _complete;

  @override
  Uint8List initialToken() => _step(null) ?? Uint8List(0);

  @override
  Uint8List? respond(Uint8List serverToken) =>
      _complete ? null : _step(serverToken);

  Uint8List? _step(Uint8List? input) {
    final api = _Secur32.instance;
    final target = targetSpn.toNativeUtf16();
    final outBuffer = calloc<_SecBuffer>()
      ..ref.cbBuffer = 0
      ..ref.bufferType = _secbufferToken
      ..ref.pvBuffer = nullptr;
    final outDesc = calloc<_SecBufferDesc>()
      ..ref.ulVersion = _secbufferVersion
      ..ref.cBuffers = 1
      ..ref.pBuffers = outBuffer;
    Pointer<_SecBuffer> inBuffer = nullptr;
    Pointer<_SecBufferDesc> inDesc = nullptr;
    Pointer<Uint8> inData = nullptr;
    final attributes = calloc<Uint32>();
    try {
      if (input != null) {
        inData = calloc<Uint8>(input.length);
        inData.asTypedList(input.length).setAll(0, input);
        inBuffer = calloc<_SecBuffer>()
          ..ref.cbBuffer = input.length
          ..ref.bufferType = _secbufferToken
          ..ref.pvBuffer = inData;
        inDesc = calloc<_SecBufferDesc>()
          ..ref.ulVersion = _secbufferVersion
          ..ref.cBuffers = 1
          ..ref.pBuffers = inBuffer;
      }
      final status = api.initialize(
        _credential,
        _hasContext ? _context : nullptr,
        target,
        _iscReqDelegate |
            _iscReqMutualAuth |
            _iscReqAllocateMemory |
            _iscReqConnection,
        0,
        _securityNativeDrep,
        inDesc,
        0,
        _context,
        outDesc,
        attributes,
        _expiry,
      );
      if (status != _secEOk && status != _secIContinueNeeded) {
        throw SqlConnectionException(
            'Windows authentication failed: InitializeSecurityContext '
            'returned 0x${_hex(status)} for $targetSpn.');
      }
      _hasContext = true;
      _complete = status == _secEOk;
      final size = outBuffer.ref.cbBuffer;
      final data = outBuffer.ref.pvBuffer;
      if (size == 0 || data == nullptr) return null;
      final token = Uint8List.fromList(data.asTypedList(size));
      api.freeBuffer(data.cast());
      return token;
    } finally {
      calloc.free(target);
      calloc.free(outBuffer);
      calloc.free(outDesc);
      calloc.free(attributes);
      if (inData != nullptr) calloc.free(inData);
      if (inBuffer != nullptr) calloc.free(inBuffer);
      if (inDesc != nullptr) calloc.free(inDesc);
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final api = _Secur32.instance;
    if (_hasContext) api.deleteContext(_context);
    if (_hasCredential) api.freeCredentials(_credential);
    _free();
  }

  void _free() {
    calloc.free(_credential);
    calloc.free(_context);
    calloc.free(_expiry);
  }

  static String _hex(int status) =>
      (status & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0').toUpperCase();
}

/// Struct sizes, exposed for tests (must match the Windows x64 ABI).
({int secHandle, int secBuffer, int secBufferDesc}) sspiStructSizes() => (
      secHandle: sizeOf<_SecHandle>(),
      secBuffer: sizeOf<_SecBuffer>(),
      secBufferDesc: sizeOf<_SecBufferDesc>(),
    );

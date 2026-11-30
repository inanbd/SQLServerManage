# Architecture

SQLServerManage is a Flutter take on SQL Server Management Studio. It is a
monorepo of pure-Dart packages (no Flutter dependency) and one Flutter app:

```
SQLServerManage/
├── packages/sqlserver_tds/        SQL Server driver (TDS wire protocol)
├── packages/sqlserver_entra/      Microsoft Entra ID sign-in flows
├── packages/tsql_language/        Lexer, IntelliSense, formatter, SQLCMD, showplan
├── packages/sqlserver_scripting/  Script As, Table Designer, Generate Scripts
├── packages/sqlserver_admin/      Backup/restore, security, Activity Monitor,
│                                  Agent, Query Store, Extended Events
└── app/                           Flutter application (desktop first, adaptive to mobile)
```

The packages above the driver take a `SqlRunner` (a function that runs a
batch and returns its results) rather than a connection, so they are tested
against a real server and faked in widget tests the same way.

## Why a pure-Dart driver

The app talks to SQL Server directly over the TDS wire protocol, implemented
in Dart. There is no ODBC driver to install and no companion service to run:
the desktop and mobile builds are single self-contained apps.

Trade-offs we accepted:

- **Web needs a relay.** Browsers cannot open TCP sockets. The web build is
  deferred; when it comes, the same `sqlserver_tds` package can run inside a
  small Dart server that the browser reaches over WebSocket.
- **Windows and Entra logins are ours to implement.** SQL logins, Entra
  access tokens and NTLMv2 are implemented in Dart; Windows integrated
  login calls SSPI through `dart:ffi` on Windows.

## Driver layers (`packages/sqlserver_tds/lib/src`)

| Layer | Files | Responsibility |
|---|---|---|
| Public API | `connection.dart`, `options.dart`, `auth.dart`, `results.dart`, `values.dart`, `exceptions.dart`, `sql_text.dart`, `server_name.dart` | What apps use. Stable surface. |
| Session | `connection.dart` (`_TdsConnection`) | Login sequence, Azure routing, request queue (no MARS), event streaming, ATTENTION/cancel, transaction descriptor and database tracking. |
| Transport | `protocol/transport.dart` | TCP, packet framing, backpressure, TLS. |
| Messages | `protocol/prelogin.dart`, `protocol/login7.dart` | PRELOGIN and LOGIN7 encoding (incl. FEDAUTH feature extension). |
| Tokens | `protocol/tokens.dart` | Incremental token-stream parser (COLMETADATA, ROW, NBCROW, DONE*, ERROR/INFO, ENVCHANGE, LOGINACK, ...). |
| Types | `protocol/types.dart`, `protocol/collation.dart`, `protocol/codepages.g.dart` | TYPE_INFO and value decoding for every common SQL Server type; varchar decoding by collation code page. |

### Encryption

| `EncryptMode` | Wire behaviour |
|---|---|
| `optional` | PRELOGIN `ENCRYPT_OFF`. If the server supports TLS, only LOGIN7 is encrypted, then the session continues in plaintext (what MS-TDS calls login-only encryption). If the server forces encryption, everything is encrypted. |
| `mandatory` | PRELOGIN `ENCRYPT_ON`; TLS for the whole session. The certificate is validated unless *Trust server certificate* is set. |
| `strict` | TDS 8.0: TLS with ALPN `tds/8.0` before any TDS byte. |

TDS 7.x carries the TLS handshake *inside* PRELOGIN packets. Dart's
`SecureSocket` can only wrap a real socket, so the transport runs the TLS
client on one end of a loopback socket pair. `_TlsTunnel` sits between the
other end and the server: it wraps handshake records in PRELOGIN packets,
unwraps the server's, and switches to raw pass-through once the handshake
completes. It tracks TLS record boundaries to switch at exactly the right
record for both TLS 1.2 and TLS 1.3.

#### One TDS packet per TLS record

SQL Server drops the connection if a TDS packet is split across TLS
records, or if two packets share one record. Dart encrypts whatever
contiguous plaintext sits in its internal 8 KiB ring buffer, which does not
rewind, so large or unlucky writes get split. The transport therefore:

- writes one packet at a time and waits until the tunnel has seen its TLS
  record before writing the next one;
- caps the packet size at 4096 bytes under TLS, so full packets tile the
  ring exactly;
- tracks the ring position. Before a message whose packets would straddle
  the ring's end, it sends filler messages flagged `IGNORE` to realign (the
  server answers each with a `DONE`, which is discarded). It also keeps room
  for an 8-byte ATTENTION packet after every request;
- pads LOGIN7 with trailing bytes in the rare case where it would straddle,
  because fillers are not allowed before login.

If a packet is ever split anyway (for example, after a Dart SDK change to the
buffer size), the tunnel detects it and fails with a clear error instead of
a silent disconnect. The integration suite exercises every ring position with
random batch sizes and cancels.

### Streaming and cancellation

`SqlConnection.execute()` returns a `Stream<QueryEvent>` that follows the
server order: `ResultSetStarted`, `RowsReceived` (batched per network packet),
`StatementCompleted`, `MessageReceived`, `DatabaseChanged`, and so on. SQL
errors are events, not stream errors, because a batch keeps running after
most errors. Pausing the subscription pauses the socket (TCP backpressure).
Cancelling it, or calling `cancel()`, sends ATTENTION and drains until the
server acknowledges, so the session remains usable.

Partial tokens are buffered. `NeedMoreData` carries a lower bound on the
bytes needed, so large `max` values are not re-parsed once per packet.

## App (`app/`)

Flutter, Riverpod for state, Material 3. Each query tab owns its own
`SqlConnection`, as in SSMS, and Object Explorer uses a separate connection.
All database access goes through an app-level session interface so widget
tests run against an in-memory fake. See `app/README.md`.

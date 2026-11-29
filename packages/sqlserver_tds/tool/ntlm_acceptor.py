"""NTLM acceptor used by test/ntlm_interop_test.dart (needs pyspnego).

Reads hex tokens line by line on stdin and answers on stdout:
  line 1: NEGOTIATE  -> prints CHALLENGE
  line 2: AUTHENTICATE -> prints "OK <user>" or "FAIL <error>"
Credentials come from NTLM_USER_FILE (DOMAIN:USER:PASSWORD per line).
Optional argv[1]: hex application data for channel bindings.
"""
import sys

import spnego
from spnego.channel_bindings import GssChannelBindings

cb = None
if len(sys.argv) > 1:
    cb = GssChannelBindings(application_data=bytes.fromhex(sys.argv[1]))

server = spnego.server(protocol="ntlm", channel_bindings=cb)
negotiate = bytes.fromhex(sys.stdin.readline().strip())
print(server.step(negotiate).hex(), flush=True)
auth = bytes.fromhex(sys.stdin.readline().strip())
try:
    server.step(auth)
    print("OK " + str(server.client_principal), flush=True)
except Exception as e:  # noqa: BLE001
    print("FAIL " + type(e).__name__ + ": " + str(e).replace("\n", " "), flush=True)

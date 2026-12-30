#!/usr/bin/env bash
# Run in the disposable purchase directory alongside the installed peers.
set -euo pipefail
out=$1
cat > invalid-id-buyer <<'PEER'
#!/usr/bin/env bash
printf '{"id":%s,"method":"server/discover"}\n' "$REQUEST_ID"
PEER
cat > observing-seller <<'PEER'
#!/usr/bin/env bash
if read -r frame; then
  printf '%s\n' "$frame" > forwarded-request
  printf '{"id":%s,"result":{}}\n' "$REQUEST_ID"
fi
PEER
cat > crlf-buyer <<'PEER'
#!/usr/bin/env bash
set -eu
./buyer "$@" 2>buyer-diagnostics
sed 's/$/\r/' buyer-diagnostics >&2
PEER
chmod +x invalid-id-buyer observing-seller crlf-buyer
for shape in array object; do
  case $shape in array) id='[2]' ;; object) id='{"value":2}' ;; esac
  rc=0
  REQUEST_ID=$id timeout 45 ../hekate-conversations ./invalid-id-buyer ./observing-seller >"$out/$shape-id.log" 2>&1 || rc=$?
  test "$rc" = 1
  grep -Fq 'invalid request ID' "$out/$shape-id.log"
  test ! -e forwarded-request
done
timeout 45 ../hekate-conversations ./crlf-buyer ./seller >"$out/crlf-purchase.log"
grep -Fq 'review 0 750\r\nconfirmed 750' "$out/crlf-purchase.log"
grep -Fxq 'PASS eleven independent installed conversations' "$out/crlf-purchase.log"
# The final unterminated notification must be forwarded byte-for-byte.
printf '%s' '{"method":"notifications/initialized"}' > expected-notification
printf '#!/bin/sh\ncat expected-notification\n' > partial-buyer
printf '#!/bin/sh\ncat > received-notification\n' > capturing-seller
chmod +x partial-buyer capturing-seller
rc=0
timeout 45 ../hekate-conversations ./partial-buyer ./capturing-seller >"$out/partial-frame.log" 2>&1 || rc=$?
test "$rc" = 1
grep -Fq 'unexpected seller effects' "$out/partial-frame.log"
cmp expected-notification received-notification

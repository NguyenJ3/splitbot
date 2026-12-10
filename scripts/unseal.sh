#!/usr/bin/env bash
# Unseal OpenBao after a reboot or restart. OpenBao asks for an unseal key
# for each key it still needs (typing is hidden). Use different keys each time.
set -uo pipefail

ADDR="${BAO_HOST_ADDR:-http://127.0.0.1:8200}"

kubectl -n openbao rollout status deploy/openbao --timeout=120s >/dev/null || exit 1

# Prints "sealed", "unsealed" or "uninitialized". Fails if OpenBao can't be reached.
seal_state() {
  curl -fsS "$ADDR/v1/sys/seal-status" 2>/dev/null | python3 -c '
import json, sys
s = json.load(sys.stdin)
print("uninitialized" if not s["initialized"] else "sealed" if s["sealed"] else "unsealed")' 2>/dev/null
}

state=$(seal_state) || { echo "Can't reach OpenBao at $ADDR." >&2; exit 1; }

case "$state" in
  unsealed)
    echo "OpenBao is already unsealed."
    exit 0 ;;
  uninitialized)
    echo "OpenBao hasn't been initialized yet. See step 4 in terraform/openbao/README.md." >&2
    exit 1 ;;
esac

# Ask for keys until it's unsealed (at most 3 tries)
for attempt in 1 2 3; do
  echo "Paste an unseal key:"
  kubectl -n openbao exec -it deploy/openbao -- bao operator unseal >/dev/null || exit 1
  if [ "$(seal_state)" = "unsealed" ]; then
    echo "OpenBao is unsealed."
    exit 0
  fi
done

echo "Still sealed. Check that you used different, correct unseal keys." >&2
exit 1

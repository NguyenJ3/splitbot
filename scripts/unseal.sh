#!/usr/bin/env bash
# Unseal OpenBao after a reboot or restart. OpenBao asks for an unseal key
# twice (typing is hidden). Use two different keys of the three.
set -uo pipefail

kubectl -n openbao rollout status deploy/openbao --timeout=120s >/dev/null || exit 1

sealed() {
  kubectl -n openbao exec deploy/openbao -- bao status -format=json 2>/dev/null | grep -q '"sealed": true'
}

if ! sealed; then
  echo "OpenBao is already unsealed."
  exit 0
fi

for n in 1 2; do
  echo "Unseal key $n of 2:"
  kubectl -n openbao exec -it deploy/openbao -- bao operator unseal >/dev/null || exit 1
done

if sealed; then
  echo "Still sealed. Check that you used two different, correct keys." >&2
  exit 1
fi
echo "OpenBao is unsealed."

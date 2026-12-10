#!/usr/bin/env bash
# Copy every KEY=value line from .env into OpenBao at secret/splitbot,
# without the values ever appearing on screen or in shell history.
# Run from the splitbot folder, after logging in to OpenBao (see terraform/openbao/README.md).
set -euo pipefail

ENV_FILE="${1:-.env}"
[ -f "$ENV_FILE" ] || { echo "No $ENV_FILE here. Run this from the splitbot folder." >&2; exit 1; }

result=$(python3 - "$ENV_FILE" <<'PY' | kubectl -n openbao exec -i deploy/openbao -- bao kv put -format=json secret/splitbot -
import json, sys
data = {}
for line in open(sys.argv[1]):
    line = line.strip()
    if line and not line.startswith("#") and "=" in line:
        key, value = line.split("=", 1)
        data[key.strip()] = value.strip()
print(json.dumps(data))
PY
)
version=$(printf '%s' "$result" | python3 -c 'import json, sys; print(json.load(sys.stdin)["data"]["version"])')

echo "Saved to secret/splitbot. Keys stored:"
kubectl -n openbao exec deploy/openbao -- bao kv get -format=json secret/splitbot \
  | python3 -c 'import json, sys; print("  " + "\n  ".join(sorted(json.load(sys.stdin)["data"]["data"])))'

cat <<EOF

This is version $version of secret/splitbot.
To push it to SplitBot: set  secrets_revision = $version  in terraform/terraform.tfvars,
then run terraform apply in the terraform folder.
EOF

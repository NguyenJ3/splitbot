# OpenBao on k3s

OpenBao is a secrets vault (an open-source fork of HashiCorp Vault). This folder
runs it in k3s, so SplitBot's settings (Google secret, session secret, API key)
can live in OpenBao instead of a `.env` file.

```
k3s namespace "openbao"
  openbao pod ── data ──> /srv/homelab/openbao (encrypted)
     │
     └── 127.0.0.1:8200 on the server only (not reachable from the network)
```

This guide gets OpenBao running and your secrets into it. SplitBot's Terraform
(in the `terraform` folder) then reads them from `secret/splitbot` on each run.

## Before you start: how unsealing works

OpenBao keeps its data encrypted. When you set it up, it gives you **3 unseal
keys** and a **root token**:

- Every time OpenBao starts (after a reboot, a restart, or a move), it's
  **sealed**. It can't read its own data until you enter **2 of the 3 unseal
  keys**. `scripts/unseal.sh` does this.
- SplitBot keeps running while OpenBao is sealed. You only need OpenBao unsealed
  when you run Terraform.
- **If you lose the unseal keys, everything stored in OpenBao is gone for good.**
  Store the keys and the root token in a password manager, not on the server and
  never in git.

## Step 1: Get the latest code

```bash
cd ~/splitbot && git pull
```

## Step 2: Create OpenBao's data folder

OpenBao runs as user 10002 inside its container, so it needs to own this folder:

```bash
sudo mkdir -p /srv/homelab/openbao && sudo chown 10002:10002 /srv/homelab/openbao && sudo chmod 700 /srv/homelab/openbao
```

## Step 3: Deploy OpenBao with Terraform

```bash
cd ~/splitbot/terraform/openbao
```

```bash
terraform init
```

```bash
terraform plan
```

The plan should add 4 resources: the `openbao` namespace, its config, the
deployment and a service. If it looks right:

```bash
terraform apply
```

Type `yes`. Then check the pod is running:

```bash
kubectl -n openbao get pods
```

You want `1/1 Running`. Then check that OpenBao answers on the server:

```bash
curl -s http://127.0.0.1:8200/v1/sys/seal-status
```

You should see JSON containing `"initialized":false` and `"sealed":true`. That's
expected for a brand-new OpenBao.

## Step 4: Initialize OpenBao (only once, ever)

```bash
kubectl -n openbao exec deploy/openbao -- bao operator init -key-shares=3 -key-threshold=2
```

It prints **3 unseal keys** and an **initial root token**. This is the only
time you'll see them.

1. Copy all of them into your password manager right now.
2. Double-check you saved all 4 lines correctly.
3. Clear the screen: `clear`.

## Step 5: Unseal

```bash
cd ~/splitbot && ./scripts/unseal.sh
```

It asks for an unseal key twice. Paste two **different** keys. Typing is hidden.
It should end with `OpenBao is unsealed.`

## Step 6: Log in with the root token

```bash
kubectl -n openbao exec -it deploy/openbao -- bao login
```

Paste the root token when asked. It's hidden while you type. This login only
lasts until the OpenBao pod restarts.

## Step 7: Turn on the secrets store

```bash
kubectl -n openbao exec deploy/openbao -- bao secrets enable -path=secret kv-v2
```

It should say `Success! Enabled the kv-v2 secrets engine at: secret/`.

## Step 8: Copy your `.env` into OpenBao

Fill in `~/splitbot/.env` first if you haven't (main README, step 5). Then:

```bash
cd ~/splitbot && ./scripts/env-to-openbao.sh
```

It stores every setting from `.env` at `secret/splitbot` and lists the key
names it saved. It never shows the values.

To change a setting later: edit `.env` and run the script again. OpenBao keeps
the old version as history. The script prints the new version number: set
`secrets_revision` to it in `terraform/terraform.tfvars` and run `terraform apply`
in the `terraform` folder.

## Step 9: Make a read-only token for Terraform

Terraform shouldn't use the root token. Create a policy that can only read
`secret/splitbot` (and swap its token for a short-lived one, which Terraform's
OpenBao provider does on every run). If you uploaded this policy before, run
this again: the policy was updated.

```bash
cd ~/splitbot/terraform/openbao && kubectl -n openbao exec -i deploy/openbao -- bao policy write terraform-splitbot - < policies/terraform-splitbot.hcl
```

Then create a token with that policy, valid for one year, and save it in a
private file on the server:

```bash
mkdir -p ~/.config/splitbot && chmod 700 ~/.config/splitbot
```

```bash
kubectl -n openbao exec deploy/openbao -- bao token create -policy=terraform-splitbot -ttl=8760h -display-name=terraform-splitbot -field=token > ~/.config/splitbot/bao-token && chmod 600 ~/.config/splitbot/bao-token
```

Test that the token can read the settings. This prints the key names only:

```bash
curl -s -H "X-Vault-Token: $(cat ~/.config/splitbot/bao-token)" http://127.0.0.1:8200/v1/secret/data/splitbot | python3 -c 'import json,sys; print(sorted(json.load(sys.stdin)["data"]["data"]))'
```

## Step 10: Log out the root token

You're done with the root token for now. It stays in your password manager.
Remove it from the pod:

```bash
kubectl -n openbao exec deploy/openbao -- sh -c 'rm -f /tmp/.vault-token /tmp/.bao-token'
```

## Step 11: Pin the OpenBao version

The deployment starts with the `latest` image. Check which version you got:

```bash
kubectl -n openbao exec deploy/openbao -- bao version
```

Create `terraform/openbao/terraform.tfvars` with that version, for example:

```hcl
openbao_image = "quay.io/openbao/openbao:2.4.1"
```

Use the version number your output shows. Then run `terraform apply`. The pod
restarts, so run `./scripts/unseal.sh` again afterward. From now on, OpenBao only
changes version when you change this line.

---

## After every reboot

```bash
cd ~/splitbot && ./scripts/unseal.sh
```

Check whether OpenBao is sealed at any time:

```bash
curl -s http://127.0.0.1:8200/v1/sys/seal-status
```

## Backups

`/srv/homelab/openbao` is backed up with the rest of `/srv/homelab`. The data is
encrypted, so a backup is useless without the unseal keys. Keep the keys in your
password manager, separate from the backup.

## Troubleshooting

| What you see | What to do |
|---|---|
| Pod stuck in `ContainerCreating` | `/srv/homelab/openbao` doesn't exist. Redo step 2. |
| Pod in `CrashLoopBackOff` | Run `kubectl -n openbao logs deploy/openbao`. "permission denied" means the folder isn't owned by 10002: redo step 2. |
| `ImagePullBackOff` | The image tag doesn't exist. Check `openbao_image` in `terraform.tfvars`. |
| `curl` to 127.0.0.1:8200 says connection refused | k3s didn't bind the port on the server. Use `kubectl -n openbao port-forward deploy/openbao 8200:8200` in a second terminal while you work, and tell me so we can fix it properly. |
| `permission denied` from a `bao` command | The login expired (the pod restarted). Redo step 6. |
| `Vault is sealed` / `OpenBao is sealed` | Run `./scripts/unseal.sh`. |
| Token test in step 9 prints a `KeyError` | The token can't read the secret. Check step 7 used `-path=secret` and redo step 9. |

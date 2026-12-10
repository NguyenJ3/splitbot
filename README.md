# SplitBot

Split shared expenses 50/50 between two people and tell the other person how
much to Zelle.

1. Whoever paid opens SplitBot on their phone and signs in with Google.
2. They take a photo of the receipt. SplitBot reads the total.
3. They check the amount (and fix it if needed) and hit **Send**.
4. The other person's phone gets a push notification:
   > **Jade paid $84.21, your half is $42.11**
   > Jade paid $84.21 at Costco.
   > You owe Jade $42.11.

It works the same in both directions. SplitBot keeps one running balance, so
you can Zelle once a week instead of after every receipt, then tap
**"I Zelled Jade $X"** to record the payment.

Only the two Google accounts you list can sign in.

---

## How it works

```
                      your Linux server (Kubernetes, namespace "home")
 phone ──Tailscale HTTPS──> :443  ──> splitbot ──> SQLite (on a persistent volume)
                                         │
                                         ▼ in-cluster
 phone <──push──── :8443 ─────────── ntfy
```

- **Sign-in:** Google OAuth. After sign-in, the app checks the Google account's
  email against `PERSON_1` and `PERSON_2` and turns everyone else away.
- **Reading receipts:** Tesseract runs locally for free. If you set
  `ANTHROPIC_API_KEY`, it uses Claude vision instead, which copes much better with
  crumpled or angled receipts and picks the final total after tax and tip. It
  costs a fraction of a cent per receipt. Either way, you always see the total
  and can edit it before sending.
- **Notifications:** SplitBot posts to a self-hosted ntfy server in the same
  cluster. Each person subscribes to their own topic in the ntfy phone app.
- **Access:** Tailscale gives the server an HTTPS address that only your devices
  can reach. Nothing is exposed to the public internet.

### The math

- Whoever pays enters the receipt total. The other person owes half, rounded up
  to the cent: $84.21 → $42.11.
- Every receipt and every Zelle moves one running balance. Each notification
  shows the real net amount ("You owe Jade $32.11").
- **I Zelled X $…** records a payment and notifies the other person.
- **Undo my last entry** deletes your most recent entry and notifies the other person.

---

## Project layout

| Path | What it is |
|---|---|
| `app.py` | The whole app: sign-in, receipt reading, balance, notifications |
| `templates/` | The pages (sign-in, home, confirm total) |
| `requirements.txt` | Python dependencies |
| `.env.example` | Settings template, copied to `.env` |
| `Dockerfile` | Builds the container image (Python and Tesseract) |
| `terraform/` | Everything that runs on Kubernetes, managed by Terraform |
| `terraform/splitbot.tf` | SplitBot: deployment, service, and a Secret made from `.env` |
| `terraform/ntfy.tf` | ntfy server and its config |
| `terraform/jellyfin.tf` | Jellyfin. Optional and off by default, see the end |
| `terraform/variables.tf` | Settings you can change in `terraform.tfvars` |
| `terraform/backend.tf` | Where Terraform keeps its state: `/srv/homelab/terraform/terraform.tfstate` |
| `terraform/versions.tf` | Terraform version, the Kubernetes provider, and which kubeconfig it uses |
| `terraform/openbao/` | OpenBao secrets vault, with its own guide: [terraform/openbao/README.md](terraform/openbao/README.md) |
| `scripts/unseal.sh` | Unseals OpenBao after a reboot |
| `scripts/env-to-openbao.sh` | Copies `.env` into OpenBao |

## Settings (`.env`)

| Setting | What to put |
|---|---|
| `BASE_URL` | The HTTPS address phones use: `https://j-server.tail4aad0f.ts.net`. No trailing slash. |
| `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET` | From your Google OAuth client (step 2) |
| `SESSION_SECRET` | A long random string: `python3 -c "import secrets; print(secrets.token_urlsafe(48))"` |
| `PERSON_1`, `PERSON_2` | `email\|display name\|ntfy topic`, e.g. `jade@gmail.com\|Jade\|splitbot-jade-8f3k2q` |
| `ANTHROPIC_API_KEY` | Optional. Turns on Claude receipt reading. |
| `NTFY_TOKEN` | Only if you add authentication to your ntfy server |

Terraform reads `.env` and turns it into a Kubernetes Secret. `NTFY_URL` and
`DB_PATH` are skipped because Terraform sets them for the cluster. Don't put
quotes around values.

---

## Setup

Run these on the server, from the `splitbot` folder. `SERVER` means your
Tailscale name, `j-server.tail4aad0f.ts.net`.

### Step 1: Tailscale

Install Tailscale on the server and on both phones, all signed into the same account.

```bash
curl -fsSL https://tailscale.com/install.sh | sh
```

```bash
sudo tailscale up
```

In the Tailscale admin console, under **DNS**, turn on **MagicDNS** and
**HTTPS Certificates**. Then check the server's name:

```bash
tailscale status --json | grep -m1 DNSName
```

### Step 2: Google sign-in

1. Go to <https://console.cloud.google.com/> and create a project.
2. **APIs & Services → OAuth consent screen:** choose External and name the app
   "SplitBot". Add both Gmail addresses as **Test users**. You can leave it in
   Testing mode, which needs no Google review.
3. **Credentials → Create credentials → OAuth client ID → Web application.**
   Under Authorized redirect URIs, add `https://SERVER/auth/callback`.
4. Copy the client ID and client secret. You'll need them in step 5.

### Step 3: Install k3s

k3s is a single-node Kubernetes that includes storage and networking.

```bash
curl -sfL https://get.k3s.io | sh -s - --write-kubeconfig-mode 644 --tls-san j-server.tail4aad0f.ts.net
```

Point `kubectl` (and Terraform) at the cluster:

```bash
mkdir -p ~/.kube && cp /etc/rancher/k3s/k3s.yaml ~/.kube/config && chmod 600 ~/.kube/config
```

Check it. The node should be `Ready`, and the storage class should be `local-path (default)`:

```bash
kubectl get nodes
```

```bash
kubectl get storageclass
```

Only if `ufw` is active **and** apps can't reach each other later (for example,
SplitBot can't send to ntfy): the cluster's internal networks need to be allowed
with `sudo ufw allow from 10.42.0.0/16 to any && sudo ufw allow from 10.43.0.0/16 to any`.

### Step 4: Install Docker and Terraform

Docker builds the SplitBot image:

```bash
sudo apt update && sudo apt install -y docker.io
```

Terraform, from HashiCorp's apt repository:

```bash
wget -O- https://apt.releases.hashicorp.com/gpg | sudo gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg
```

```bash
echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(lsb_release -cs) main" | sudo tee /etc/apt/sources.list.d/hashicorp.list
```

```bash
sudo apt update && sudo apt install -y terraform
```

```bash
terraform version
```

### Step 5: Settings

```bash
cp .env.example .env && chmod 600 .env && nano .env
```

Fill it in using the Settings table above. Pick long random ntfy topic names.

Then the Terraform settings:

```bash
cp terraform/terraform.tfvars.example terraform/terraform.tfvars && nano terraform/terraform.tfvars
```

`tailscale_host` is already set to `j-server.tail4aad0f.ts.net`. Leave
`enable_jellyfin = false` for now.

Create the data folder. All app data and Terraform's state live here, outside
k3s, so it's the one folder to back up or move:

```bash
sudo mkdir -p /srv/homelab/splitbot /srv/homelab/terraform
```

```bash
sudo chown 10001:10001 /srv/homelab/splitbot && sudo chown $USER /srv/homelab/terraform
```

(SplitBot runs as user 10001 inside its container, so it needs to own its folder.)

### Step 6: Build the image and load it into k3s

You don't need an image registry. Build the image, then import it straight into k3s:

```bash
sudo docker build -t splitbot:1 .
```

```bash
sudo docker save splitbot:1 | sudo k3s ctr images import -
```

```bash
sudo k3s crictl images | grep splitbot
```

The tag (`:1`) must match `splitbot_image` in `terraform.tfvars`.

### Step 7: Deploy with Terraform

```bash
cd terraform
```

```bash
terraform init
```

```bash
terraform plan
```

The plan should list 7 resources to add: the namespace, ntfy's config,
deployment and service, and SplitBot's Secret, deployment and service. Nothing
should be changed or destroyed. If that looks right:

```bash
terraform apply
```

Type `yes` when asked. It waits until both apps are running, which usually takes
under a minute. Then check:

```bash
kubectl -n home get pods
```

Both pods should show `1/1 Running`, and `/srv/homelab/splitbot/splitbot.db` should now exist.

**About Terraform state:** Terraform records what it deployed in
`/srv/homelab/terraform/terraform.tfstate`. That file includes your `.env`
values, like the Google secret, so keep it private and never commit it.

### Step 8: Publish over HTTPS

Terraform prints the exact commands. To see them again:

```bash
terraform output -raw tailscale_serve_commands
```

Run each line it prints. They are:

```bash
sudo tailscale serve --bg --https 443 http://localhost:30800
```

```bash
sudo tailscale serve --bg --https 8443 http://localhost:30080
```

These settings survive reboots. To check them, run `tailscale serve status`.

### Step 9: Set up the phones

On **both** phones:

1. Install the **ntfy** app. In Settings → Default server, enter `https://SERVER:8443`.
2. Subscribe to **your own** topic, the one next to your email in `.env`.
3. Open `https://SERVER` in the browser, sign in with Google, then use
   **Share → Add to Home Screen** so it opens like an app.

### Step 10: Test it

Send yourself a push from the server:

```bash
curl -d "hello" http://localhost:30080/<your-topic>
```

Then the real thing. You enter a small test amount, like $2.00. Your partner
should get a push saying their half is $1.00. Tap **Undo my last entry** to
remove it.

---

## Working on the code

### Run it on your laptop

You don't need Kubernetes for development.

```bash
python3 -m venv venv && . venv/bin/activate && pip install -r requirements.txt
```

Tesseract is needed for photo uploads unless you set `ANTHROPIC_API_KEY`
(`sudo apt install tesseract-ocr` or `brew install tesseract`).

Make a separate `.env` for development:

- `BASE_URL=http://localhost:8000`
- `NTFY_URL=https://ntfy.sh` (public server, fine for testing with random topic names)
- `DB_PATH=dev.db`

In your Google OAuth client, also add `http://localhost:8000/auth/callback` as a
redirect URI. Google allows plain HTTP for localhost.

```bash
uvicorn app:app --reload
```

Open <http://localhost:8000>.

### Ship a change to the server

Bump the image tag every time, so Kubernetes notices the new version. For example, `:2`:

```bash
sudo docker build -t splitbot:2 . && sudo docker save splitbot:2 | sudo k3s ctr images import -
```

Set `splitbot_image = "splitbot:2"` in `terraform/terraform.tfvars`, then:

```bash
cd terraform && terraform apply
```

### Change settings

Edit `.env` or `terraform.tfvars`, then run `terraform apply` from the
`terraform` folder. When `.env` changes, Terraform updates the Secret and
restarts SplitBot automatically.

Always change things through Terraform, not with `kubectl edit`. Otherwise
the next `terraform apply` will undo your change.

### Logs

```bash
kubectl -n home logs deploy/splitbot -f
```

### Backups

Everything that matters is in two places:
- `/srv/homelab`: the SplitBot database (the whole history and balance), ntfy's
  cache, Jellyfin's config if you use it, and Terraform's state.
- The `splitbot` project folder, including your `.env`.

Copy both somewhere safe, for example:

```bash
sudo tar czf ~/homelab-backup-$(date +%F).tar.gz /srv/homelab ~/splitbot
```

### Remove everything

From the `terraform` folder, `terraform destroy` removes the apps from k3s.
The data in `/srv/homelab` stays, so a later `terraform apply` brings everything
back with its history.

---

## Troubleshooting

| What you see | What to do |
|---|---|
| `kubectl` or Terraform tries `localhost:8080` | `~/.kube/config` is missing. Redo the `cp` command in step 3. |
| `terraform apply` sits on the splitbot deployment, then times out | Run `kubectl -n home get pods`. Usually `ErrImageNeverPull`: the image tag in `terraform.tfvars` isn't imported into k3s. Redo step 6. |
| `Error in function call ... file` about `.env` | Terraform can't find `.env`. It looks for `../.env`, relative to the `terraform` folder. |
| Pod shows `CrashLoopBackOff` | Check the logs. Usually a bad `.env` line, such as `PERSON_1` without both `\|` separators. |
| splitbot pod stuck in `ContainerCreating` | `/srv/homelab/splitbot` doesn't exist. Create it as shown in step 5. |
| splitbot logs say `unable to open database file` | The folder isn't owned by user 10001. Run `sudo chown 10001:10001 /srv/homelab/splitbot`. |
| `terraform init` complains about the backend path | `/srv/homelab/terraform` is missing or isn't yours. Redo the folder commands in step 5. |
| Google says `redirect_uri_mismatch` | The redirect URI in Google must be exactly `BASE_URL` + `/auth/callback`. |
| "isn't allowed here" after sign-in | That Gmail isn't `PERSON_1` or `PERSON_2`. |
| Sending works but no push arrives | Make sure each phone uses `https://SERVER:8443` as its ntfy server and is subscribed to its own topic. Test with the `curl` in step 10. |
| Wrong total read from a photo | Edit it before sending. For better reading, set `ANTHROPIC_API_KEY`. |

---

## Changing IP, or moving the server

Nothing in SplitBot depends on the server's IP address. Phones, Google sign-in
and ntfy all use the Tailscale name `j-server.tail4aad0f.ts.net`, which stays
the same on any network. You don't need a static IP for this setup.

**Getting a new IP (for example, a permanent one):** nothing to change. If the
apps don't come back on their own, restart k3s:

```bash
sudo systemctl restart k3s
```

```bash
kubectl -n home get pods
```

**Moving the server to a new place:**

1. Back up first (see Backups).
2. Shut down cleanly: `sudo shutdown now`.
3. At the new place, plug it in and turn it on. Tailscale and k3s start by
   themselves, and the apps come back with their data.
4. Check that `tailscale status` shows the server online and `kubectl -n home get pods`
   shows both pods `Running`.
5. Do the $2 test from step 10.

**Moving to a new machine, or reinstalling k3s:**

1. On the old machine, back up `/srv/homelab` and the `splitbot` folder.
2. On the new machine, do steps 1, 3 and 4 of Setup. For Tailscale, either sign
   in as the old machine's name or rename the new one to `j-server` in the admin
   console, so the address stays the same.
3. Restore `/srv/homelab` and the `splitbot` folder to the same paths.
4. Rebuild and import the image (step 6), then run `terraform init` and
   `terraform apply` from the `terraform` folder.
5. Run the `tailscale serve` commands from step 8 again.

### If Terraform ever loses track of what's deployed

That happens if the state file is lost but the apps are still running. Instead
of deleting and recreating them, `terraform import` re-adopts them. From the
`terraform` folder:

```bash
terraform import kubernetes_namespace_v1.home home
```

```bash
terraform import kubernetes_config_map_v1.ntfy home/ntfy-config
```

```bash
terraform import kubernetes_deployment_v1.ntfy home/ntfy
```

```bash
terraform import kubernetes_service_v1.ntfy home/ntfy
```

```bash
terraform import kubernetes_secret_v1.splitbot_env home/splitbot-env
```

```bash
terraform import kubernetes_deployment_v1.splitbot home/splitbot
```

```bash
terraform import kubernetes_service_v1.splitbot home/splitbot
```

Then run `terraform plan`. It should show few or no changes.

---

## Secrets in OpenBao (in progress)

To keep SplitBot's secrets in a vault instead of `.env`, set up OpenBao by
following [terraform/openbao/README.md](terraform/openbao/README.md). Making
SplitBot's Terraform read its settings from OpenBao is the next step. Until
then, SplitBot keeps using `.env` as described above.

After every reboot, once OpenBao is set up:

```bash
cd ~/splitbot && ./scripts/unseal.sh
```

---

## Optional: Jellyfin on the same cluster

Jellyfin is unrelated to SplitBot and off by default. To turn it on:

1. In `terraform/terraform.tfvars`, set `enable_jellyfin = true`. Set
   `jellyfin_media_path` to your movies and shows folder (it must exist), and
   set `timezone`. Jellyfin's settings are kept in `/srv/homelab/jellyfin`.
2. Run `terraform apply`, then publish it:

```bash
sudo tailscale serve --bg --https 10000 http://localhost:30096
```

3. Open `https://SERVER:10000`, or `http://<server LAN IP>:30096` at home, and
   run the setup wizard. Add libraries from **`/media`**.

For hardware transcoding on Intel/AMD, check that `ls /dev/dri` shows
`renderD128`, then set `jellyfin_hw_transcode = true` and run `terraform apply`.

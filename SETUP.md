# Setup Guide

## Prerequisites

- K3s cluster with kubectl configured (see [K3s](#k3s))
- Tailscale for remote access
- `az`, `helm`, `kubectl` and `terraform` on the machine you bootstrap from
- Azure subscription. Terraform creates the rest: resource group, Key Vault, storage account for
  its own state and the GitHub identity (see [Terraform Setup](#terraform-setup))
- GitHub repository secrets configured (see [CI/CD Setup](#cicd-setup))
- Azure Key Vault secrets configured (see [Azure Key Vault Secrets](#azure-key-vault-secrets))

## K3s

The node joins the tailnet by itself. `/etc/k3s-vpn-auth.env` holds `name=tailscale,joinKey=<auth-key>`
and must be readable only by root:

```bash
curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION=v1.34.13+k3s1 sh -s - server \
  --vpn-auth-file=/etc/k3s-vpn-auth.env
```

## Terraform Setup

For local Terraform runs, sign in with `az login` first. The backend uses Microsoft Entra ID;
GitHub Actions uses OIDC. The first apply must be run by an Azure identity allowed to manage the
resource group and its role assignments. The GitHub identity is limited to Contributor and User
Access Administrator at that resource-group scope; it is not a subscription Owner.

The GitHub `production` environment is restricted to `main` and requires an approval.
Use a dedicated storage account for Terraform state; its containers are private and shared-key
authentication is disabled.

The storage account for the state is created by this same code, so the very first run keeps its state
on your disk:

```bash
cd infra/terraform
cp terraform.tfvars.example terraform.tfvars   # edit values
terraform init
terraform plan
terraform apply
```

Give your own account the "Storage Blob Data Contributor" role on the new storage account (Terraform
gives it only to the GitHub identity), wait a few minutes, then move the state there:

```bash
cp terraform.tf.example terraform.tf           # edit values
terraform init -migrate-state
rm terraform.tfstate terraform.tfstate.backup  # they contain secrets
```

Later runs need only `terraform init`, `plan` and `apply`.

## Azure Key Vault Secrets

Required secrets in Azure Key Vault:

| Secret                   | Description            |
| ------------------------ | ---------------------- |
| `grafana-admin-user`     | Grafana admin username |
| `grafana-admin-password` | Grafana admin password |

## Bootstrap

Install the local tooling, ArgoCD and External Secrets Operator:

```bash
pip install -r requirements.txt
pre-commit install
kubectl create namespace argocd
kubectl create namespace monitoring   # Grafana's ExternalSecret needs it before the chart does
helm install argocd argo-cd --repo https://argoproj.github.io/argo-helm \
  --version 10.20.14 --namespace argocd -f bootstrap/argocd/values.yaml
helm install external-secrets external-secrets --repo https://charts.external-secrets.io \
  --version 2.15.0 --namespace external-secrets --create-namespace \
  -f bootstrap/external-secrets/values.yaml
```

Create the secret store ([External Secrets](#external-secrets-azure-key-vault)), then hand the
cluster over to GitOps:

```bash
kubectl apply -f bootstrap/projects.yaml
kubectl apply -f bootstrap/application-homelab.yaml
```

`bootstrap/projects.yaml` lists the chart repositories, namespaces and cluster-wide kinds ArgoCD may
use. A new chart from another place needs a line there first, applied by hand.

### ArgoCD access

ArgoCD has no NodePort. Publish it to the tailnet from the K3s host:

```bash
ARGOCD_IP=$(kubectl -n argocd get svc argocd-server -o jsonpath='{.spec.clusterIP}')
sudo tailscale serve --bg --https=8444 "https+insecure://$ARGOCD_IP:443"
```

### Grafana access

```bash
GRAFANA_IP=$(kubectl -n monitoring get svc kube-prometheus-stack-grafana -o jsonpath='{.spec.clusterIP}')
sudo tailscale serve --bg --https=8445 "http://$GRAFANA_IP:80"
```

Repeat this if the Service is ever recreated, because its ClusterIP changes.

### Upgrades of ArgoCD and External Secrets

ArgoCD does not manage these two, so upgrade them by hand:

1. Read the notes for every minor version in between
   ([ArgoCD](https://argo-cd.readthedocs.io/en/stable/operator-manual/upgrading/overview/),
   [External Secrets](https://github.com/external-secrets/external-secrets/releases)) and check that the
   target supports the K3s version.
2. Back up to a directory outside the repository, because the files contain secrets:
   `argocd admin export -n argocd` and `kubectl get clustersecretstore,externalsecret -A -o yaml`.
3. Run the `helm install` command from [Bootstrap](#bootstrap) with `helm upgrade` instead, the new
   `--version` and `--rollback-on-failure`, then update the version in this file.

ArgoCD 3 recognizes its resources by an annotation. Resources created before that and later removed from
Git stay in the cluster, so check after removing something, and delete the leftovers by hand.

## External Secrets (Azure Key Vault)

Remove `.example` from file and edit values:
platform/external-secrets/clustersecretstore-azure-key-vault.yaml.example -> platform/external-secrets/clustersecretstore-azure-key-vault.yaml

```bash
kubectl apply -f platform/external-secrets/clustersecretstore-azure-key-vault.yaml
```

The store authenticates with the Kubernetes Secret `external-secrets/azure-creds`. ESO cannot
fetch this from Key Vault (it is the key to Key Vault), so it is created by hand. Recreate it the
same way on a fresh cluster or restore, and after every password rotation:

```bash
KV=<key-vault-name>
kubectl -n external-secrets create secret generic azure-creds \
  --from-literal=ClientID="$(az keyvault secret show --vault-name "$KV" -n azure-client-id --query value -o tsv)" \
  --from-literal=ClientSecret="$(az keyvault secret show --vault-name "$KV" -n azure-client-secret --query value -o tsv)" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl get clustersecretstore azure-key-vault-store   # STATUS must be Valid / READY True
```

### Password rotation

- Terraform rotates the ESO password only when an apply runs after
  `terraform output external_secrets_password_rotation_due`. The old password is revoked in that
  same apply, so update `azure-creds` (above) immediately after it.
- `terraform output external_secrets_password_expires` is the hard deadline. Put a calendar
  reminder a month before `rotation_due` and run plan/apply then, not on the expiry day.

## Alerts on the phone

Alertmanager posts critical and warning alerts to a Home Assistant webhook, which forwards them to the
phone. The webhook address works like a password, so it lives only in a Kubernetes Secret. Create it
before the first sync, because the Alertmanager pod does not start without it:

```bash
read -rsp "Webhook URL: " URL   # http://<LAN address>:8123/api/webhook/<long random ID>
printf '%s' "$URL" | kubectl -n monitoring create secret generic alertmanager-webhook --from-file=url=/dev/stdin
```

In Home Assistant, add an automation with a `webhook` trigger using the same ID (`local_only: true`) and
a `notify.mobile_app_<phone>` action that reads `trigger.json.alerts`.

### When the whole server is down

Nothing on the server can report that, so `host-services/heartbeat/heartbeat.sh` pings an outside monitor
such as healthchecks.io while containers, K3s, the disk and the backups are fine. Create a check there
with a 5 minute period and a 15 minute grace time, then on the host:

```bash
(umask 077; read -rp "Ping URL: " URL; printf '%s' "$URL" > ~/.config/heartbeat-url)
(crontab -l; echo '*/5 * * * * $HOME/homelab/host-services/heartbeat/heartbeat.sh >> $HOME/backups/heartbeat.log 2>&1') | crontab -
```

## CI/CD Setup

The public workflow reports only whether the plan has changes. It does not publish plan output or
upload plan artifacts; apply creates a fresh plan after environment approval. Review the
infrastructure change locally before merging; the apply job does not apply the previously displayed
plan because its details are intentionally not public.

Configure these GitHub repository secrets:

| Secret                           | Description                        |
| -------------------------------- | ---------------------------------- |
| `AZURE_CLIENT_ID`                | User Assigned Identity Client ID   |
| `AZURE_TENANT_ID`                | Azure Tenant ID                    |
| `AZURE_SUBSCRIPTION_ID`          | Azure Subscription ID              |
| `AZURE_RESOURCE_GROUP`           | Resource Group name                |
| `AZURE_STORAGE_ACCOUNT`          | Storage Account name               |
| `AZURE_TFSTATE_CONTAINER`        | Blob container for tfstate         |
| `AZURE_KEY_VAULT_NAME`           | Key Vault name                     |
| `TF_LOCATION`                    | Azure region (e.g., `northeurope`) |
| `TF_USER_ASSIGNED_IDENTITY_NAME` | Identity name                      |
| `TF_GITHUB_ORG`                  | GitHub organization/user           |
| `TF_GITHUB_REPO`                 | Repository name                    |

## Home Automation Setup

Remove .example from file and edit values:
.env.example -> .env

Create Mosquitto password file:

```bash
cd host-services/home-automation
source .env
mkdir -p secrets
(
  umask 077
  read -rsp "MQTT password: " MQTT_PASSWORD || {
    printf '\nFailed to read MQTT password.\n' >&2
    exit 1
  }
  printf '\n'
  if [ -z "$MQTT_PASSWORD" ]; then
    printf 'MQTT password must not be empty.\n' >&2
    exit 1
  fi
  printf '%s' "$MQTT_PASSWORD" > secrets/mqtt_password
)
docker run --rm -it -v "$(pwd):/out" eclipse-mosquitto:2 \
  mosquitto_passwd -c /out/passwd "$MQTT_USER"
sudo chown 1883:1883 passwd   # the broker's user; without this it stops at startup
```

The first prompt creates the local-only Compose secret; the second sets the broker password hash.
Use the same password both times. Neither command places it in process arguments.

Start stack:

```bash
docker compose up -d
```

Merging an update to a Compose file does not deploy it. On the host, in the service directory:

```bash
git pull
docker compose up -d
```

After a change to `mosquitto.conf` alone, recreate the broker, because Compose does not notice it:
`docker compose up -d --force-recreate mosquitto`.

## KOReader Sync Setup

WebDAV target for KOReader's reading statistics. The e-reader syncs over the LAN only.

Remove .example from file and set the host's LAN address:
.env.example -> .env

Create the WebDAV login (bcrypt hash; the password is read from the prompt, not from arguments):

```bash
cd host-services/koreader-sync
mkdir -p data secrets
docker run --rm -it --user "$(id -u):$(id -g)" -v "$PWD/secrets:/out" httpd:2.4-alpine \
  htpasswd -cB /out/htpasswd koreader
chmod 600 secrets/htpasswd
docker compose up -d
```

In KOReader: Reading statistics → Settings → Cloud sync → WebDAV at `http://<LAN address>:8090/`,
then Profiles → new profile with the action "Reading statistics: synchronize", auto-executed
on book closing and on wake-up.

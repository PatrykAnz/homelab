# Homelab

Personal Kubernetes homelab running on K3s with GitOps.

## Stack

**Kubernetes:** K3s

**GitOps:** ArgoCD

**IaC:** Terraform (Azure)

**Delivery:** PR-driven workflows with OIDC

**Secrets:** Azure Key Vault + External Secrets Operator

**Networking:** Tailscale

**Observability:** Prometheus and Grafana, Loki with Alloy for pod and Docker logs (14 days), alerts to the phone through Home Assistant

**Home Automation:** Mosquitto, Zigbee2MQTT, Home Assistant (Docker on host)

See [SETUP.md](SETUP.md) for prerequisites and bootstrap instructions.

## Infrastructure

Terraform modules: Key Vault, storage (tfstate), user-assigned identity (OIDC), federated credentials, RBAC.

## Delivery

PR-driven Terraform workflows via GitHub Actions with OIDC (no stored credentials). Validate on PR; plan on merge, then apply after approval.

## Services

**Home Automation:** Mosquitto (MQTT), Zigbee2MQTT, Home Assistant (Docker on host)

**KOReader Sync:** WebDAV (rclone) for e-reader reading statistics (Docker on host, LAN only)

## Access

| Service        | Address                 | Reachable from |
| -------------- | ----------------------- | -------------- |
| ArgoCD         | `8444` (HTTPS)          | Tailscale      |
| Home Assistant | `8123`, `8443` (HTTPS)  | Tailscale      |
| Grafana        | `grafana.homelab.local` | Tailscale, LAN |
| KOReader Sync  | `8090`                  | LAN            |
| MQTT           | `127.0.0.1:1884`        | Host only      |
| Zigbee2MQTT    | `127.0.0.1:8080`        | Host only      |

HTTPS ports are published with `tailscale serve`. Reach Zigbee2MQTT through an SSH tunnel:
`ssh -L 8080:127.0.0.1:8080 <user>@homelab01`.

KOReader Sync WebDAV (`8090`) listens on the LAN address only, for the e-reader.

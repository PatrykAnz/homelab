#!/usr/bin/env bash
# Pings an outside monitor (e.g. healthchecks.io) while this server is healthy, so silence means it is down.
# Setup: put the ping URL in ~/.config/heartbeat-url (chmod 600) and run this from cron every 5 minutes.
# Only the ping leaves the server. What is wrong goes to stdout.
set -uo pipefail
url_file="${HEARTBEAT_URL_FILE:-$HOME/.config/heartbeat-url}"
[ -r "$url_file" ] || exit 0
problems=()

containers=$(docker ps -a --format '{{.Names}} {{.Status}}') || problems+=("docker does not answer")
bad=$(grep -E '\(unhealthy\)|Restarting' <<< "$containers" | cut -d' ' -f1)
[ -z "$bad" ] || problems+=("containers: ${bad//$'\n'/ }")

kubectl --kubeconfig "$HOME/.kube/config" --request-timeout=10s get --raw=/readyz >/dev/null 2>&1 || problems+=("K3s API")

used=$(df --output=pcent / | tail -1 | tr -dc 0-9)
[ "$used" -lt 90 ] || problems+=("disk ${used}%")

for dir in homelab/host-services/home-automation/homeassistant/backups backups/z2m apps/dailyquest/backups; do
  [ -n "$(find "$HOME/$dir" -maxdepth 1 -type f ! -name '*.log' -mmin -1560 -print -quit)" ] || problems+=("no fresh backup in $dir")
done

suffix=""
if [ ${#problems[@]} -gt 0 ]; then
  suffix="/fail"
  printf '%s %s\n' "$(date '+%F %T')" "$(IFS=';'; echo "${problems[*]}")"
fi
curl -fsS -m 10 --retry 3 -o /dev/null "$(<"$url_file")$suffix"

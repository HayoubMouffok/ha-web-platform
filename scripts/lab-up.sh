#!/usr/bin/env bash
# Crée 5 machines Debian 12 avec systemd (conteneurs privilégiés), comme des VM :
#   lb1 (HAProxy + Varnish), web1/web2 (nginx + PHP-FPM), db1/db2 (MariaDB primaire / réplique)
set -euo pipefail
# shellcheck source=env.sh
source "$(dirname "$0")/env.sh"
docker network inspect "$NET" >/dev/null 2>&1 || docker network create "$NET"
for h in "${HOSTS[@]}"; do
  docker rm -f "$h" >/dev/null 2>&1 || true
  ports=()
  [ "$h" = lb1 ] && ports=(-p 8080:80 -p 8443:443 -p 8404:8404)
  docker run -d --name "$h" --hostname "$h" --network "$NET" "${ports[@]}" \
    --privileged --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw --tmpfs /run --tmpfs /run/lock "$IMAGE" >/dev/null
done
for h in "${HOSTS[@]}"; do
  until docker exec "$h" systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded'; do sleep 1; done
  docker exec "$h" bash -c 'apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq python3 python3-apt >/dev/null'
done
docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'

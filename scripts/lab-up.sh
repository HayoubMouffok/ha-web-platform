#!/usr/bin/env bash
# Crée 11 machines Debian 12 avec systemd (conteneurs privilégiés), comme des VM :
#   lb1 (HAProxy + Varnish), web1/web2 (nginx + PHP-FPM), db1/db2 (MariaDB primaire / réplique)
# systemd dans un conteneur dépend de l'hôte : on essaie le mode cgroup « host » (Linux, CI),
# puis le mode « private » (Docker Desktop sous Windows/macOS).
set -euo pipefail
# shellcheck source=env.sh
source "$(dirname "$0")/env.sh"
docker network inspect "$NET" >/dev/null 2>&1 || docker network create "$NET" >/dev/null

run() { # nom mode
  local h=$1 mode=$2 ports=() cg=()
  [ "$h" = lb1 ] && ports=(-p 8080:80 -p 8443:443 -p 8404:8404)
  [ "$h" = mon1 ] && ports=(-p 8081:80 -p 3000:3000)
  case $mode in
    nosystemd)
      docker rm -f "$h" >/dev/null 2>&1 || true
      docker run -d --name "$h" --hostname "$h" --network "$NET" "${ports[@]}" --privileged debian:12 sleep infinity >/dev/null
      return ;;
    host) cg=(--cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw) ;;
    private) cg=(--cgroupns=private) ;;
    private-rw) cg=(--cgroupns=private -v /sys/fs/cgroup:/sys/fs/cgroup:rw) ;;
  esac
  docker rm -f "$h" >/dev/null 2>&1 || true
  docker run -d -t --name "$h" --hostname "$h" --network "$NET" "${ports[@]}" --privileged "${cg[@]}" \
    --tmpfs /run --tmpfs /run/lock "$IMAGE" >/dev/null
}
booted() { # nom : attend systemd jusqu'à 60 s
  for _ in $(seq 1 30); do
    docker exec "$1" systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded' && return 0
    [ "$(docker inspect -f '{{.State.Running}}' "$1")" = true ] || return 1
    sleep 2
  done
  return 1
}

docker pull -q "$IMAGE" >/dev/null
MODE=""
for m in host private private-rw; do
  run lb1 "$m"
  if booted lb1; then MODE=$m; break; fi
  echo "Mode $m : échec"; docker logs lb1 2>&1 | tail -n 6
done
if [ -z "$MODE" ]; then
  # Dernier recours (Docker Desktop) : pas de vrai systemd, mais docker-systemctl-replacement,
  # un systemctl en Python conçu pour tester Ansible dans des conteneurs.
  MODE=nosystemd
fi
echo "Mode cgroup retenu : $MODE"
for h in "${HOSTS[@]}"; do
  [ "$h" = lb1 ] && [ "$MODE" != nosystemd ] || run "$h" "$MODE"
done
SYSTEMCTL_URL=https://raw.githubusercontent.com/gdraheim/docker-systemctl-replacement/master/files/docker/systemctl3.py
for h in "${HOSTS[@]}"; do
  if [ "$MODE" = nosystemd ]; then
    docker exec "$h" bash -c "apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq python3 python3-apt curl >/dev/null \
      && dpkg-divert --local --rename --add /bin/systemctl >/dev/null && dpkg-divert --local --rename --add /usr/bin/systemctl >/dev/null && curl -fsSL $SYSTEMCTL_URL -o /usr/bin/systemctl && chmod +x /usr/bin/systemctl && mkdir -p /run/systemd/system && printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d && chmod +x /usr/sbin/policy-rc.d \
      && for s in mariadb haproxy php8.2-fpm redis-server rabbitmq-server elasticsearch ssh grafana-server; do mkdir -p /etc/systemd/system/\$s.service.d \
           && printf '[Service]\nType=simple\n' > /etc/systemd/system/\$s.service.d/lab.conf; done \
      && mkdir -p /etc/systemd/system/tomcat10.service.d && printf '[Service]\nExecStartPre=\n' > /etc/systemd/system/tomcat10.service.d/lab.conf"
    continue
  fi
  booted "$h" || { echo "La machine $h n'a pas démarré :"; docker logs "$h" 2>&1 | tail -n 15; exit 1; }
  docker exec "$h" bash -c 'apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq python3 python3-apt >/dev/null'
done
docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'

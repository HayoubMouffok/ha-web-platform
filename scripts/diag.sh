#!/usr/bin/env bash
# Diagnostic du poste : Docker, cgroups et démarrage de systemd dans un conteneur.
echo "== Docker"; docker version --format '{{.Server.Version}}' 2>&1
echo "== Type de cgroup (cgroup2fs attendu)"; docker run --rm alpine stat -fc %T /sys/fs/cgroup 2>&1
echo "== Démarrage de systemd (10 s)"
docker rm -f diag-systemd >/dev/null 2>&1
docker run -d --name diag-systemd --privileged --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw -t jrei/systemd-debian:12 >/dev/null 2>&1
sleep 10
docker inspect -f 'en marche={{.State.Running}} code={{.State.ExitCode}}' diag-systemd 2>&1
docker logs diag-systemd 2>&1 | tail -n 8
docker rm -f diag-systemd >/dev/null 2>&1

#!/usr/bin/env bash
# Diagnostic du démarrage de MariaDB sur db1 (mode sans systemd).
echo "== Surcharge Type=simple"; docker exec db1 cat /etc/systemd/system/mariadb.service.d/lab.conf 2>&1
echo "== Type vu par systemctl"; docker exec db1 systemctl show mariadb -p Type 2>&1
echo "== Démarrage"; docker exec db1 systemctl start mariadb 2>&1 | tail -n 5
echo "== Processus"; docker exec db1 ps aux 2>&1 | grep -E 'mariadbd|mysqld' | grep -v grep
echo "== Lancement direct (15 s)"; timeout 15 docker exec db1 /usr/sbin/mariadbd --user=mysql 2>&1 | tail -n 15

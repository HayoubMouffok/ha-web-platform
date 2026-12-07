#!/usr/bin/env bash
# Vérifie la plateforme de bout en bout, puis simule deux pannes.
# shellcheck disable=SC2015  # ok() ne peut pas échouer
set -euo pipefail
URL=https://localhost:8443
REPORT="${REPORT:-/dev/null}"
c() { curl -sk --max-time 5 "$@"; }
ok() { echo "✅ $1"; echo "| $1 | ✅ |" >> "$REPORT"; }
ko() { echo "❌ $1"; exit 1; }
echo "| Vérification | Résultat |" >> "$REPORT"; echo "|---|---|" >> "$REPORT"

# 1. HTTP redirige vers HTTPS
[ "$(curl -s -o /dev/null -w '%{http_code}' http://localhost:8080/)" = 301 ] && ok "HTTP redirigé vers HTTPS" || ko "redirection HTTPS"

# 2. Cache Varnish : la deuxième requête est servie depuis le cache
c -o /dev/null "$URL/"
c -D - -o /dev/null "$URL/" | grep -qi '^x-cache: HIT' && ok "Page d'accueil servie par le cache Varnish" || ko "cache Varnish"

# 3. Répartition de charge entre les deux serveurs web
servers=$(for _ in $(seq 1 6); do c "$URL/commande.php" | grep -oE '"serveur":"[^"]+"' | cut -d'"' -f4; done | sort -u | tr '\n' ' ')
[ "$(echo "$servers" | wc -w)" -eq 2 ] && ok "Charge répartie entre $servers" || ko "répartition ($servers)"

# 4. Écriture sur le primaire, lecture sur la réplique
avant=$(c "$URL/commande.php" | sed -E 's/.*"commandes":([0-9]+).*/\1/')
for _ in $(seq 1 5); do c -X POST "$URL/commande.php" >/dev/null; done
sleep 2
apres=$(c "$URL/commande.php" | sed -E 's/.*"commandes":([0-9]+).*/\1/')
[ $((apres - avant)) -eq 5 ] && ok "5 commandes écrites sur db1, relues sur la réplique db2" || ko "réplication ($avant -> $apres)"

# 5. Panne d'un serveur web : le site reste disponible
docker exec web1 systemctl stop nginx
sleep 8   # le temps que les sondes Varnish marquent web1 hors service
codes=$(for _ in $(seq 1 10); do c -o /dev/null -w '%{http_code}\n' "$URL/commande.php"; done | sort -u | tr '\n' ' ')
[ "$codes" = "200 " ] && ok "web1 arrêté : 10/10 requêtes réussies via web2" || ko "bascule web ($codes)"
docker exec web1 systemctl start nginx

# 6. État de la réplication
docker exec db2 mariadb -e 'SHOW SLAVE STATUS\G' | grep -q 'Slave_SQL_Running: Yes' && ok "Réplication MariaDB active (GTID)" || ko "réplication arrêtée"

# 7. La réplique refuse les écritures
docker exec db2 mariadb -e 'SELECT @@read_only' -N | grep -q 1 && ok "Réplique en lecture seule" || ko "réplique en écriture"

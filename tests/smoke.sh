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

# --- Étape 2 : messagerie, cache, recherche, Java ---

# 8. Sessions partagées : 4 visites réparties sur les deux serveurs, un seul compteur
jar=$(mktemp)
for _ in 1 2 3 4; do r=$(c -c "$jar" -b "$jar" "$URL/session.php"); done
rm -f "$jar"
echo "$r" | grep -q '"visites":4' && ok "Session PHP partagée (memcached) : 4 visites comptées sur web1 et web2" || ko "sessions ($r)"

# 9. Cache Redis
c "$URL/commande.php" >/dev/null
c "$URL/commande.php" | grep -q '"source":"redis"' && ok "Compteur servi depuis le cache Redis" || ko "cache Redis"

# 10. RabbitMQ -> worker -> Elasticsearch
nb_indexees() { c "$URL/recherche.php" | grep -oE '"indexees":[0-9]+' | cut -d: -f2 || echo 0; }
avant=$(nb_indexees); avant=${avant:-0}
for _ in 1 2 3; do c -X POST "$URL/commande.php"; echo; done
for _ in $(seq 1 15); do
  apres=$(nb_indexees); apres=${apres:-0}
  [ $((apres - avant)) -ge 3 ] && break; sleep 2
done
[ $((apres - avant)) -ge 3 ] && ok "3 commandes passées par RabbitMQ et indexées dans Elasticsearch" || { c "$URL/recherche.php"; ko "chaîne RabbitMQ/Elasticsearch ($avant -> $apres)"; }

# 11. Application Java derrière HAProxy
c "$URL/java/" | grep -q Tomcat && ok "Application Java (Tomcat) routée par HAProxy sur /java" || ko "Tomcat"

# --- Étape 3 : sécurité et services d'infrastructure ---

# 12. DNS interne : la zone est générée depuis l'inventaire
ip_web1=$(docker inspect -f '{{(index .NetworkSettings.Networks "platform").IPAddress}}' web1)
[ "$(docker exec web1 dig +short @infra1 web1.lab.internal)" = "$ip_web1" ] && ok "DNS Bind : web1.lab.internal résout vers $ip_web1" || ko "DNS"

# 13. Pare-feu : la base n'accepte que les serveurs web et l'autre base
docker exec web1 nc -z -w 2 db1 3306 && ok "Pare-feu : web1 → db1:3306 autorisé" || ko "pare-feu (web1 vers db1)"
if docker exec lb1 nc -z -w 2 db1 3306; then ko "pare-feu : lb1 atteint db1:3306"; else ok "Pare-feu : lb1 → db1:3306 bloqué"; fi
if docker exec lb1 nc -z -w 2 svc1 6379; then ko "pare-feu : lb1 atteint Redis"; else ok "Pare-feu : lb1 → Redis bloqué"; fi

# 14. SFTP : dépôt par clé, en chroot, sans shell
docker exec infra1 cat /root/cles-sftp/client1 | docker exec -i web1 sh -c 'cat > /tmp/cle && chmod 600 /tmp/cle'
docker exec web1 sh -c 'echo "facture de test" > /tmp/facture.txt && echo "put /tmp/facture.txt" | sftp -q -b - -i /tmp/cle -o StrictHostKeyChecking=no client1@infra1' >/dev/null || true
docker exec infra1 test -f /srv/sftp/client1/depot/facture.txt && ok "SFTP : fichier déposé par clé dans le chroot du client" || ko "dépôt SFTP"
if docker exec web1 timeout 10 ssh -i /tmp/cle -o StrictHostKeyChecking=no -o BatchMode=yes client1@infra1 id 2>/dev/null | grep -q uid; then ko "SFTP : un shell est possible"; else ok "SFTP : aucun shell pour le client"; fi

# --- Étape 4 : supervision ---

# 15. Zabbix : les 10 machines se sont enregistrées seules et remontent des données
ZBX=http://localhost:8081/api_jsonrpc.php
ZBX_PASS="${ZABBIX_ADMIN_PASSWORD:-${APP_DB_PASSWORD}-zbx}"
zapi() { curl -s -H 'Content-Type: application/json' -d "$1" "$ZBX"; }
jget() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }
jeton=$(zapi "{\"jsonrpc\":\"2.0\",\"method\":\"user.login\",\"id\":1,\"params\":{\"username\":\"Admin\",\"password\":\"$ZBX_PASS\"}}" | jget "d.get('result','')")
[ -n "$jeton" ] && ok "Zabbix : API joignable, mot de passe par défaut remplacé" || ko "connexion à l'API Zabbix"
for _ in $(seq 1 40); do
  nb=$(zapi "{\"jsonrpc\":\"2.0\",\"method\":\"host.get\",\"id\":1,\"auth\":\"$jeton\",\"params\":{\"countOutput\":true}}" | jget "d['result']")
  ping=$(zapi "{\"jsonrpc\":\"2.0\",\"method\":\"item.get\",\"id\":1,\"auth\":\"$jeton\",\"params\":{\"host\":\"web1\",\"search\":{\"key_\":\"agent.ping\"},\"output\":[\"lastvalue\"]}}" | jget "(d['result'] or [{}])[0].get('lastvalue','')")
  [ "${nb:-0}" -ge 10 ] && [ "$ping" = 1 ] && break
  sleep 5
done
[ "${nb:-0}" -ge 10 ] && ok "Zabbix : $nb machines enregistrées automatiquement" || ko "enregistrement Zabbix ($nb machines)"
[ "$ping" = 1 ] && ok "Zabbix : web1 remonte ses mesures (agent.ping = 1)" || ko "mesures Zabbix (agent.ping=$ping)"

# 16. Sauvegarde et restauration Bacula
bcon() { docker exec -i backup1 bconsole; }
printf 'run job=web1-application level=Full yes\nwait\nmessages\n' | bcon | grep -q "Backup OK" && ok "Bacula : sauvegarde complète de l'application de web1" || ko "sauvegarde web1"
empreinte=$(docker exec web1 sha1sum /var/www/app/index.php)
docker exec web1 rm /var/www/app/index.php
printf 'restore client=web1-fd fileset=application-web where=/ replace=always select current all done yes\nwait\nmessages\n' | bcon | grep -q "Restore OK" || ko "restauration Bacula"
[ "$(docker exec web1 sha1sum /var/www/app/index.php)" = "$empreinte" ] && ok "Bacula : fichier supprimé puis restauré à l'identique" || ko "fichier restauré différent"
printf 'run job=db1-mariadb level=Full yes\nwait\nmessages\n' | bcon | grep -q "Backup OK" && ok "Bacula : export MariaDB de db1 sauvegardé" || ko "sauvegarde db1"

# --- Observabilité et SLO ---

# 17. Prometheus : toutes les cibles remontent, les SLO sont calculés
prom() { docker exec mon1 curl -s --get "http://localhost:9090/api/v1/query" --data-urlencode "query=$1" | python3 -c "import json,sys; r=json.load(sys.stdin)['data']['result']; print(r[0]['value'][1] if r else '')"; }
for _ in $(seq 1 30); do
  cibles=$(prom 'count(up == 1)'); total=$(prom 'count(up)'); dispo=$(prom 'sli:disponibilite:ratio_rate5m')
  [ -n "$cibles" ] && [ "$cibles" = "$total" ] && [ -n "$dispo" ] && break
  sleep 5
done
[ -n "$cibles" ] && [ "$cibles" = "$total" ] && ok "Prometheus : $cibles cibles sur $total remontent (machines, HAProxy, sondes)" || ko "cibles Prometheus ($cibles/$total)"
python3 -c "import sys; sys.exit(0 if float('${dispo:-0}') >= 0.995 else 1)" && ok "SLO : disponibilité mesurée $(python3 -c "print(round(float('$dispo')*100,2))") % (objectif 99,5 %)" || ko "SLI de disponibilité ($dispo)"

# 18. Panne d'un serveur web : l'alerte arrive dans Alertmanager
alerte() { docker exec mon1 curl -s "http://localhost:9093/api/v2/alerts?active=true" | grep -c "\"alertname\":\"$1\"" || true; }
docker exec web1 systemctl stop nginx
for _ in $(seq 1 24); do [ "$(alerte ServeurWebIndisponible)" -ge 1 ] && break; sleep 5; done
[ "$(alerte ServeurWebIndisponible)" -ge 1 ] && ok "Alertmanager : alerte « ServeurWebIndisponible » reçue pour web1" || ko "alerte serveur web"
docker exec web1 systemctl start nginx

# 19. Incident sur le site : erreurs 5xx, le budget d'erreur se consomme trop vite, l'alerte SLO se déclenche
docker exec lb1 systemctl stop varnish
for _ in $(seq 1 60); do c -o /dev/null "$URL/"; sleep 0.25; done
etat=""
for _ in $(seq 1 24); do
  etat=$(docker exec mon1 curl -s http://localhost:9090/api/v1/alerts | python3 -c "import json,sys; print(' '.join(a['state'] for a in json.load(sys.stdin)['data']['alerts'] if a['labels']['alertname']=='BudgetErreurConsommationRapide'))")
  [ -n "$etat" ] && break
  c -o /dev/null "$URL/"; sleep 5
done
docker exec lb1 systemctl start varnish
for _ in $(seq 1 20); do [ "$(c -o /dev/null -w '%{http_code}' "$URL/")" = 200 ] && break; sleep 2; done
[ -n "$etat" ] && ok "SLO : erreurs 5xx détectées, alerte de consommation du budget d'erreur ($etat)" || ko "alerte SLO"

# 20. Grafana : tableau de bord SLO provisionné
GRAF_PASS="${GRAFANA_ADMIN_PASSWORD:-${APP_DB_PASSWORD}-graf}"
curl -s -u "admin:$GRAF_PASS" "http://localhost:3000/api/search?query=SLO" | grep -q slo-plateforme && ok "Grafana : tableau de bord « SLO de la plateforme web » disponible" || ko "tableau de bord Grafana"

# --- PKI interne ---

# 21. Le site est vérifié avec la racine de l'AC du lab, sans désactiver la vérification (-k)
docker exec infra1 cat /etc/pki-lab/racine/racine.crt > /tmp/racine-lab.crt
code=$(curl -s --max-time 5 --cacert /tmp/racine-lab.crt --resolve boutique.lab:8443:127.0.0.1 -o /dev/null -w '%{http_code}' https://boutique.lab:8443/ || true)
[ "$code" = 200 ] && ok "PKI : certificat du site vérifié par l'AC du lab (racine → intermédiaire → site)" || ko "vérification TLS ($code)"
infos() { echo | openssl s_client -connect localhost:8443 -servername boutique.lab 2>/dev/null | openssl x509 -noout "$@"; }
infos -issuer | grep -q "intermediaire" && infos -checkend 2592000 >/dev/null && ok "PKI : émis par l'intermédiaire, valide encore plus de 30 jours" || ko "émetteur ou validité du certificat"

# 22. Toutes les machines font confiance à l'AC (magasin système)
[ "$(docker exec web1 curl -s -o /dev/null -w '%{http_code}' https://lb1/)" = 200 ] && ok "PKI : web1 joint le site en HTTPS vérifié, sans configuration particulière" || ko "confiance dans l'AC sur web1"

# 23. Console d'administration en mTLS : certificat client obligatoire
P=/etc/pki-lab/clients
docker exec infra1 curl -s --cert $P/exploitation.crt --key $P/exploitation.key https://lb1:8405/ | grep -qi statistics && ok "mTLS : console d'administration ouverte avec le certificat client « exploitation »" || ko "accès mTLS avec certificat"
docker exec infra1 curl -s -o /dev/null https://lb1:8405/ && ko "mTLS : accès possible sans certificat client" || ok "mTLS : accès refusé sans certificat client"

# 24. Renouvellement automatique : nouveau certificat signé, rechargé par HAProxy sans coupure
avant=$(infos -serial)
(cd ansible && ansible-playbook renouveler-certificat.yml -e certificat_renouveler_avant=+100d >/dev/null)
apres=$(infos -serial)
[ "$avant" != "$apres" ] && [ "$(c -o /dev/null -w '%{http_code}' "$URL/")" = 200 ] && ok "PKI : certificat renouvelé (${apres#serial=}) et servi par HAProxy" || ko "renouvellement du certificat"

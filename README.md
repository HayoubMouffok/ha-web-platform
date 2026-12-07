# Plateforme web haute disponibilité (Ansible)

Une plateforme d'hébergement web comme on en exploite en infogérance : répartition de charge, cache, deux serveurs web et une base de données répliquée. Tout est déployé par Ansible et **testé à chaque modification**, pannes comprises.

```
                 HTTPS (TLS, HSTS, limite de débit)
                              │
                     ┌────────▼────────┐
                     │ lb1             │
                     │ HAProxy → Varnish (cache, sondes de santé)
                     └───┬─────────┬───┘
                ┌────────▼──┐   ┌──▼────────┐
                │ web1      │   │ web2      │   nginx + PHP-FPM
                └────┬──────┘   └──────┬────┘
           écritures │                 │ lectures
                ┌────▼──────┐   ┌──────▼────┐
                │ db1       │──▶│ db2       │   MariaDB, réplication GTID
                │ primaire  │   │ réplique  │   (lecture seule)
                └───────────┘   └───────────┘
```

## Ce que la CI vérifie à chaque push

| Test | Comment |
|---|---|
| Redirection HTTP → HTTPS | réponse 301 sur le port 80 |
| Cache | la deuxième requête renvoie `X-Cache: HIT` |
| Répartition de charge | les requêtes sont servies par web1 **et** web2 |
| Réplication | 5 commandes écrites sur db1 sont relues sur db2 |
| Panne d'un serveur web | nginx arrêté sur web1 : 10 requêtes sur 10 réussissent via web2 |
| Base de données | réplication active, réplique en lecture seule |
| Idempotence | un deuxième passage d'Ansible ne modifie rien |

## Rôles Ansible

| Rôle | Contenu |
|---|---|
| `common` | paquets de base, fuseau horaire |
| `mariadb` | MariaDB, base applicative, utilisateurs à privilèges minimaux, réplication GTID |
| `web` | nginx, PHP-FPM, application (écritures sur le primaire, lectures sur la réplique) |
| `varnish` | cache, répartition round-robin, sondes de santé `/health.php` |
| `haproxy` | TLS, redirection HTTPS, HSTS, limite de 20 requêtes/s par IP, page de statistiques |

Les mots de passe sont lus dans l'environnement : aucun secret dans le dépôt.

## Lancer en local

Prérequis : Docker, Ansible (`pip install ansible docker`).

```bash
export APP_DB_PASSWORD='...' REPL_PASSWORD='...'
bash scripts/lab-up.sh                                   # 5 machines Debian 12 (systemd)
ansible-galaxy collection install -r ansible/requirements.yml
(cd ansible && ansible-playbook site.yml)
bash tests/smoke.sh
```

Site : https://localhost:8443 · statistiques HAProxy : http://localhost:8404

## Feuille de route

1. **Web et bases de données** (cette étape)
2. Messagerie, cache et recherche : RabbitMQ, Redis, memcached, Elasticsearch, Tomcat
3. Sécurité, sauvegarde et supervision : pare-feu (Shorewall/FERM), Bareos, Zabbix et Centreon, SFTP, Bind

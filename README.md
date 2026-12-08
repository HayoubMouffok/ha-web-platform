# Plateforme web haute disponibilité (Ansible)

Une plateforme d'hébergement web comme on en exploite en infogérance : répartition de charge, cache, deux serveurs web, une base de données répliquée, une file de messages, un moteur de recherche et une application Java. Tout est déployé par Ansible et **testé à chaque modification**, pannes comprises.

```
                       HTTPS (TLS, HSTS, limite de débit)
                                    │
                     ┌──────────────▼──────────────┐
                     │ lb1  HAProxy ── /java ──────┼──────────────┐
                     │        └── Varnish (cache)  │              │
                     └───────┬─────────────┬───────┘       ┌──────▼──────┐
                       ┌─────▼────┐   ┌────▼─────┐          │ app1 Tomcat │
                       │ web1     │   │ web2     │ nginx + PHP-FPM        │
                       └─┬───┬──┬─┘   └─┬──┬───┬─┘          └─────────────┘
          écritures/lectures │  │ sessions, cache, messages
        ┌──────────▼───┐ ┌──────▼──────────────────────────┐
        │ db1 ──▶ db2  │ │ svc1 : memcached, Redis,        │   ┌──────────────────┐
        │ MariaDB GTID │ │ RabbitMQ ──▶ worker Python ─────┼──▶│ search1          │
        └──────────────┘ └─────────────────────────────────┘   │ Elasticsearch    │
                                                               └──────────────────┘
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
| Sessions partagées | 4 visites réparties sur web1 et web2 donnent un seul compteur (memcached) |
| Cache applicatif | le compteur de commandes est servi depuis Redis |
| File de messages | 3 commandes publiées dans RabbitMQ sont indexées dans Elasticsearch par le worker |
| Application Java | HAProxy route `/java` vers Tomcat |
| DNS | `web1.lab.internal` résout vers l'adresse réelle de web1 (zone générée depuis l'inventaire) |
| Pare-feu | web1 joint la base ; lb1 ne joint ni la base ni Redis |
| SFTP | dépôt d'un fichier par clé dans le chroot du client, aucun shell possible |
| Supervision | API Zabbix joignable, mot de passe par défaut remplacé, toutes les machines enregistrées automatiquement, mesures remontées |
| Sauvegarde | Bacula sauvegarde l'application de web1 ; un fichier supprimé est restauré à l'identique (empreinte SHA1) ; export MariaDB de db1 sauvegardé |
| Observabilité | Prometheus collecte les 11 machines, HAProxy et des sondes sur chaque serveur web |
| SLO | disponibilité mesurée sur les requêtes HTTPS (objectif 99,5 %) ; une panne de Varnish provoque des 5xx et déclenche l'alerte de consommation rapide du budget d'erreur |
| Alerting | nginx arrêté sur web1 : l'alerte « ServeurWebIndisponible » arrive dans Alertmanager |
| PKI | le site est vérifié avec la racine de l'AC interne (sans `-k`) ; toutes les machines font confiance à l'AC ; la console d'administration HAProxy exige un certificat client (mTLS) ; le renouvellement automatique émet un nouveau certificat servi sans coupure |
| Idempotence | un deuxième passage d'Ansible ne modifie rien |

## Rôles Ansible

| Rôle | Contenu |
|---|---|
| `common` | paquets de base, fuseau horaire |
| `mariadb` | MariaDB, base applicative, utilisateurs à privilèges minimaux, réplication GTID |
| `web` | nginx, PHP-FPM, application (écritures sur le primaire, lectures sur la réplique) |
| `varnish` | cache, répartition round-robin, sondes de santé `/health.php` |
| `services` | Redis (mot de passe), memcached, RabbitMQ (utilisateur à droits limités), worker Python en service systemd |
| `search` | Elasticsearch 8 (dépôt officiel, nœud unique, mémoire limitée) |
| `tomcat` | Tomcat 10 et une application JSP |
| `dns` | Bind faisant autorité sur `lab.internal`, sans récursion, zone générée depuis l'inventaire |
| `sftp` | OpenSSH en SFTP seul : chroot par client, clés uniquement, pas de shell |
| `firewall` | ferm sur chaque machine : entrées refusées par défaut, ouvertures limitées aux machines qui en ont besoin |
| `zabbix_server` / `zabbix_agent` | Zabbix 6 (MariaDB, nginx) ; agents en mode actif, enregistrement automatique par métadonnées, configuration par l'API |
| `backup_server` / `backup_client` | Bacula : directeur, stockage sur disque, catalogue MariaDB ; clients sur web1 et db1, export `mysqldump` cohérent avant sauvegarde |
| `node_exporter` / `observability` | Prometheus, Alertmanager, sonde blackbox, Grafana ; SLO de disponibilité avec alertes multi-fenêtres sur le taux de consommation du budget d'erreur (méthode SRE de Google), règles testées par `promtool test rules`, tableau de bord provisionné |
| `pki` / `pki_confiance` / `certificat` | AC interne à deux niveaux (racine 10 ans, intermédiaire 3 ans, clés ECC) ; racine ajoutée au magasin de confiance de chaque machine ; certificats de 90 jours dont la clé reste sur la machine (seule la CSR part vers l'AC), renouvelés 30 jours avant l'expiration ; certificat client pour la console d'administration en mTLS |
| `haproxy` | TLS, redirection HTTPS, HSTS, limite de 20 requêtes/s par IP, routage `/java` vers Tomcat, page de statistiques |

Les mots de passe sont lus dans l'environnement : aucun secret dans le dépôt.

## Lancer en local

Prérequis : Docker, Ansible (`pip install ansible docker`). Sous Docker Desktop (Windows, macOS), où systemd ne démarre pas dans un conteneur, `lab-up.sh` bascule automatiquement sur un `systemctl` de remplacement.

```bash
export APP_DB_PASSWORD='...' REPL_PASSWORD='...'
bash scripts/lab-up.sh                                   # 11 machines Debian 12
ansible-galaxy collection install -r ansible/requirements.yml
(cd ansible && ansible-playbook site.yml)
bash tests/smoke.sh
```

Site : https://localhost:8443 · statistiques HAProxy : http://localhost:8404 · Zabbix : http://localhost:8081 · Grafana : http://localhost:3000

## Feuille de route

1. **Web et bases de données** ✅
2. **Messagerie, cache et recherche** ✅ : RabbitMQ, Redis, memcached, Elasticsearch, Tomcat
3. **Sécurité et services d'infrastructure** ✅ : pare-feu ferm sur chaque machine, DNS Bind généré depuis l'inventaire, dépôt SFTP en chroot
4. **Sauvegarde et supervision** ✅ : Bacula avec test de restauration, Zabbix avec enregistrement automatique
5. **Observabilité et SLO** ✅ : Prometheus, Alertmanager, Grafana, SLO de disponibilité et alertes sur le budget d'erreur
6. **PKI interne** ✅ : AC racine et intermédiaire, certificats renouvelés automatiquement, mTLS sur la console d'administration

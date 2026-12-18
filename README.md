# MariaDB — Sauvegarde, restauration et réplication

Atelier d'administration de bases de données réalisé dans le cadre de la formation Administrateur d'infrastructures sécurisées.

L'objectif est de mettre en place deux instances MariaDB, de sauvegarder une base active, de simuler une perte de données, d'étudier une restauration à un instant donné (*Point-In-Time Recovery*, PITR), puis de configurer et contrôler une réplication maître-réplica.

> **Périmètre et honnêteté des résultats :** ce dépôt distingue les opérations réalisées, les résultats observés et les étapes qui n'ont pas été validées. La réplication a fonctionné pendant les contrôles finaux. La restauration PITR, en revanche, n'a pas été validée de bout en bout : l'erreur rencontrée et les vérifications effectuées sont documentées ci-dessous.

## Sommaire

- [Architecture](#architecture)
- [Environnement](#environnement)
- [Déroulement de l'atelier](#déroulement-de-latelier)
- [Bilan technique](#bilan-technique)
- [Arborescence](#arborescence)
- [Sécurité et limites](#sécurité-et-limites)

## Architecture

Deux conteneurs LXC Debian hébergent MariaDB. Le serveur maître reçoit les écritures de la base `boutique`. Un générateur simule l'activité d'une boutique en ajoutant périodiquement des commandes. Le serveur réplica récupère les événements du journal binaire du maître.

```mermaid
flowchart LR
    G["Générateur de commandes"] --> M["Maître\nsrv-bdd-maitre-gg\n10.0.0.10\nMariaDB / server_id 1"]
    M -->|"Dump SQL"| B["Sauvegarde logique"]
    M -->|"Journal binaire"| R["Réplica\nsrv-bdd-replica\n10.0.0.11\nMariaDB / server_id 2"]
```

| Rôle | Nom d'hôte | Adresse IP | `server_id` |
|---|---|---:|---:|
| Maître | `srv-bdd-maitre-gg` | `10.0.0.10` | `1` |
| Réplica | `srv-bdd-replica` | `10.0.0.11` | `2` |

## Environnement

- Debian 13 dans deux conteneurs LXC.
- MariaDB 11.8.9 (version relevée lors des contrôles de l'atelier).
- Base : `boutique`.
- Table : `commandes` (moteur InnoDB).
- Générateur Bash : une insertion toutes les deux secondes.
- Réplication asynchrone basée sur les positions du journal binaire (`Using_Gtid: No`).

## Déroulement de l'atelier

### 1. Préparation des serveurs et installation

Création des deux instances, vérification des noms d'hôtes, des adresses IP et de la connectivité réseau, puis installation de MariaDB sur les deux serveurs.

![Vérification des serveurs et de la connectivité](screenshots/01-infrastructure-serveurs.png)

![Installation de MariaDB](screenshots/02-installation-mariadb.png)

### 2. Création de la base et génération d'activité

Création de la base `boutique`, de la table `commandes` et d'un compte applicatif. Un script Bash génère des commandes afin de simuler une activité continue.

![Création de la base et de la table](screenshots/03-creation-base-boutique.png)

![Script du générateur de commandes](screenshots/03-1-Script%20generateur-commandes.sh.png)

![Activation du service et contrôle du nombre de commandes](screenshots/04-generation-commandes.png)

Les fichiers d'exemple du script et de son unité systemd sont disponibles dans [`scripts/`](scripts/). Ils sont fournis pour un environnement de laboratoire et supposent une authentification MariaDB locale adaptée.

### 3. Activation du journal binaire

Le journal binaire est activé sur le maître afin de conserver les événements nécessaires à la réplication et à une éventuelle restauration PITR. Le maître utilise `server_id = 1` et le format `ROW`.

![Activation et vérification du journal binaire](screenshots/05-activation-binlog.png)

Les exemples de configuration sont disponibles dans [`configuration/`](configuration/). Ils doivent être adaptés à l'environnement et aux règles réseau avant utilisation.

### 4. Sauvegarde logique à chaud

Une sauvegarde logique de la base est réalisée avec :

```bash
mariadb-dump --single-transaction --master-data=2 --databases boutique > /root/boutique.sql
```

`--single-transaction` permet d'obtenir une vue cohérente des tables transactionnelles sans verrouillage global prolongé. `--master-data=2` inscrit en commentaire dans le dump la position du journal binaire à partir de laquelle le rejeu peut être étudié.

La position relevée dans le dump est :

```sql
-- CHANGE MASTER TO MASTER_LOG_FILE='mariadb-bin.000001', MASTER_LOG_POS=14595;
```

Une sauvegarde distincte de la base système `mysql` a également été préparée pour conserver séparément les éléments liés aux comptes et privilèges.

![Sauvegarde à chaud et position du journal](screenshots/06-sauvegarde-a-chaud.png)

### 5. Simulation d'une perte de données et restauration du dump

Le nombre de lignes est relevé avant l'incident, puis la base est supprimée et restaurée depuis le dump.

La capture de cette séquence montre :

- **182 commandes** avant la suppression ;
- **100 commandes** après restauration du dump ;
- soit un écart de **82 commandes** dans les résultats affichés.

![Suppression de la base et restauration depuis le dump](screenshots/07-restauration-apres-inciden.png)

**Réserve sur le comptage :** une inspection ultérieure du fichier SQL a identifié des identifiants allant de 1 à 98 dans les insertions du dump. Cette observation ne concorde pas exactement avec les 100 lignes affichées après restauration du dump seul. L'écart reste à expliquer ; les deux constats sont conservés sans supposer une cause qui n'a pas été vérifiée.

Cette manipulation illustre le principe : une sauvegarde ponctuelle ne contient pas les écritures intervenues après son point de création.

### 6. Étude de la restauration à un instant donné (PITR)

Le principe du PITR consiste à restaurer le dump initial, puis à rejouer les événements du journal binaire jusqu'à un point situé juste avant l'opération destructive.

Le générateur continuait à insérer des commandes pendant les relevés. Le compteur affichait 182 avant la suppression, tandis que l'analyse du journal binaire retrouve des insertions jusqu'à l'identifiant 185 avant l'événement `DROP`. Ces valeurs proviennent de relevés effectués à des instants différents : les trois commandes d'écart sont cohérentes avec l'activité continue du générateur et ne constituent pas, à elles seules, une anomalie de restauration.

Les éléments identifiés pendant l'analyse sont :

| Élément | Valeur relevée |
|---|---|
| Fichier binlog | `mariadb-bin.000001` |
| Position de départ issue du dump | `14595` |
| Position du premier `DROP DATABASE boutique` identifié | `44905` |
| Dernier identifiant de commande observé avant le `DROP` | `185` |

La commande utilisée pour extraire la plage étudiée est de la forme :

```bash
mariadb-binlog \
  --start-position=14595 \
  --stop-position=44905 \
  /var/lib/mysql/mariadb-bin.000001 \
  > /root/rejeu.sql
```

Une première tentative de rejeu a échoué avec une erreur d'ordre GTID :

```text
ERROR: Found out of order GTID. Got 0-1-42 after 0-1-634
```

Le journal a ensuite été analysé plus finement. Une copie de sécurité du dump et du binlog a été conservée dans `/root/pitr-securite/`, puis un fichier de rejeu complémentaire a été extrait en excluant l'événement destructeur identifié. L'analyse de cette plage a retrouvé les événements d'insertion correspondant aux identifiants 99 à 185.

**Résultat : PITR étudié, mais restauration non validée de bout en bout.** Le fichier de rejeu préparé et l'analyse des positions démontrent la démarche de sélection des événements ; ils ne prouvent pas à eux seuls qu'une restauration complète et cohérente a été obtenue. Le contrôle GTID et la validation finale du contenu restauré restent à effectuer dans un environnement isolé.

![Tentative de rejeu du journal binaire et erreur observée](screenshots/08-restauration-pitr.png)

### 7. Configuration de la réplication maître-réplica

Le réplica utilise un identifiant distinct (`server_id = 2`). Il est initialisé à partir d'une sauvegarde du maître, puis configuré pour lire le journal binaire du serveur principal.

![Configuration du serveur réplica](screenshots/09-configuration-replication.png)

La connexion est démarrée et son état contrôlé avec `SHOW SLAVE STATUS\G`.

Les indicateurs relevés pendant les contrôles sont :

- `Slave_IO_Running: Yes` ;
- `Slave_SQL_Running: Yes` ;
- `Seconds_Behind_Master: 0` ;
- `Last_IO_Error` et `Last_SQL_Error` vides.

![Démarrage et état de la réplication](screenshots/10-changemaster%20etsynchronisation-replica.png)

Le contrôle complémentaire réalisé en fin de séance a également montré les deux threads actifs, aucune erreur et des compteurs identiques lorsque les deux bases ont été comparées dans des conditions rapprochées. Les captures antérieures prises pendant la génération continue montrent des écarts temporaires, ce qui est attendu lorsque les requêtes de comptage ne sont pas strictement simultanées.

![Comparaison des compteurs maître et réplica pendant la génération](screenshots/11-demonstrationdelasyncro.png)

### 8. Propagation d'une opération destructive

Une suppression de table est exécutée sur le maître. La capture montre que la table n'est ensuite plus présente sur le réplica : l'opération a été propagée par la réplication.

![Propagation de la suppression](screenshots/12-propagation-suppression.png)

Cette démonstration rappelle qu'une réplication n'est pas une sauvegarde indépendante : elle peut également reproduire une suppression ou une corruption logique.

### 9. Restauration finale et contrôle

Une restauration depuis le dump est ensuite effectuée sur le maître et la table réapparaît sur le réplica. Dans cette capture historique, les compteurs relevés sont de 166 sur le maître et 167 sur le réplica. Les contrôles complémentaires réalisés ensuite ont montré des compteurs identiques lorsque les deux relevés étaient comparables.

![Restauration finale et état observé des deux serveurs](screenshots/12-restauration-finale.png)

## Bilan technique

| Sujet | Résultat observé | État |
|---|---|---|
| Installation MariaDB | MariaDB installée sur les deux nœuds | Réalisé |
| Connectivité réseau | Échanges entre les deux serveurs | Réalisé |
| Génération de commandes | Activité simulée sur `boutique.commandes` | Réalisé |
| Journal binaire | Activation vérifiée sur le maître | Réalisé |
| Sauvegarde logique | Dump créé avec position binlog | Réalisé |
| Restauration du dump | Restauration effectuée ; écart entre certains comptages à réconcilier | Réalisé, contrôle perfectible |
| PITR | Positions identifiées, plage de rejeu préparée, erreur GTID rencontrée | Démarche étudiée, non validé de bout en bout |
| Réplication | Threads IO et SQL actifs, retard affiché à 0, aucune erreur | Fonctionnelle lors des contrôles |
| Propagation d'une suppression | Suppression propagée du maître au réplica | Démontré |
| Restauration finale | Table présente sur les deux nœuds ; contrôles ultérieurs cohérents | Vérifié lors des contrôles complémentaires |

### Enseignements

- Une sauvegarde doit être testée par une restauration réelle et par une vérification du contenu obtenu.
- Une sauvegarde logique et le journal binaire répondent à des besoins complémentaires.
- Le PITR dépend de la cohérence entre le dump, la position de départ, la plage de binlog et les événements GTID.
- Une commande de rejeu qui retourne une erreur ne constitue pas une restauration PITR validée.
- La réplication améliore la disponibilité d'une copie des données, mais réplique aussi les opérations destructrices exécutées sur le maître.
- Une réplication ne remplace donc pas une stratégie de sauvegardes indépendantes, conservées sur un support ou un emplacement distinct.

## Arborescence

```text
mariadb-backup-replication/
├── README.md
├── .gitignore
├── LICENSE
├── configuration/
│   ├── 60-atelier-maitre.cnf.example
│   └── 60-atelier-replica.cnf.example
├── scripts/
│   ├── generateur-commandes.sh
│   └── generateur-commandes.service
└── screenshots/
    ├── 01-infrastructure-serveurs.png
    ├── 02-installation-mariadb.png
    ├── 03-creation-base-boutique.png
    ├── 04-script-generateur-commandes.png
    ├── 05-generation-commandes.png
    ├── 06-activation-binlog.png
    ├── 07-sauvegarde-a-chaud.png
    ├── 08-restauration-apres-incident.png
    ├── 09-tentative-restauration-pitr.png
    ├── 10-configuration-replication.png
    ├── 11-demarrage-replication.png
    ├── 12-comparaison-compteurs.png
    ├── 13-propagation-suppression.png
    └── 14-restauration-finale.png
```

## Sécurité et limites

- Les mots de passe utilisés dans l'atelier sont des valeurs de démonstration et ne doivent pas être réutilisés.
- Aucun mot de passe, dump SQL, journal binaire ou fichier de données ne doit être ajouté au dépôt.
- Les exemples de configuration sont des modèles à adapter. En particulier, `bind-address = 0.0.0.0` expose le service sur les interfaces réseau : il faut limiter l'accès avec le pare-feu et les règles réseau de l'environnement.
- Le paramètre `read_only` du réplica était encore à `OFF` lors du dernier contrôle. Le passage en lecture seule et sa persistance dans la configuration restent des améliorations à apporter.
- Ce dépôt décrit un laboratoire pédagogique ; il ne constitue pas une procédure validée pour un système de production.

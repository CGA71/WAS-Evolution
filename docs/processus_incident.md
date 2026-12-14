# Processus incident : audit et analyse WebSphere

Ce document explique le playbook `traditional_incident_audit.yml` et son rôle
`traditional/incident_audit` : à quoi ils servent, comment les lancer, ce qu'ils font et leurs limites.

## 1. But

Après un incident sur une cellule WebSphere, répondre à quatre questions et envoyer la réponse par mail.

| Question | Réponse donnée |
|---|---|
| **Qui** | les utilisateurs vus par l'audit de sécurité autour de l'incident |
| **Quoi** | le composant mis en cause |
| **Quand** | début de l'incident et rétablissement du service |
| **Comment** | le type d'erreur, une piste de solution et la proposition de Copilot |

## 2. Le processus

```mermaid
flowchart TD
    A[Activer l'audit, une seule fois] --> B[Redémarrer la cellule]
    B --> C[Un incident survient]
    C --> D[Lancer le job avec la plage horaire]
    D --> E[Contrôle du formulaire]
    E --> F[Lecture de l'audit sur le deployment manager]
    F --> G[Commandes système et journaux sur les machines]
    G --> H[Analyse sur le contrôleur]
    H --> I[Proposition Copilot]
    I --> J[Mail : rapport HTML ou package]
```

## 3. Mode d'emploi

### Activer l'audit (une seule fois)

Lancer l'action `enable`, puis **redémarrer** le deployment manager, les node agents et les serveurs.
Le playbook ne redémarre rien. La sécurité globale doit être activée et le compte `wsadmin`
doit avoir le rôle **auditor**.

```sh
ansible-playbook -i inventories/aix \
  ansible_collections/wasevo/websphere/playbooks/traditional_incident_audit.yml \
  -e was_environment=TEST -e incident_audit_action=enable
```

### Rechercher un incident

```sh
ansible-playbook -i inventories/aix \
  ansible_collections/wasevo/websphere/playbooks/traditional_incident_audit.yml \
  -e was_environment=TEST \
  -e '{"incident_audit_start": "10/12/2026 08:00", "incident_audit_end": "10/12/2026 10:00"}' \
  -e incident_audit_mail_to=equipe@example.com \
  -e incident_audit_smtp_host=smtp.example.com
```

Dans AWX, le job s'appelle **WAS AIX - Incident audit and analysis**. Il est créé par
`ci/awx/apply-fixpack.sh`.

### Les actions

| Action | Effet |
|---|---|
| `report` (défaut) | recherche, analyse et envoi |
| `status` | indique si l'audit est activé |
| `enable` | active l'audit |
| `disable` | désactive l'audit |

Sur un environnement `PROD`, `enable` et `disable` demandent `model_allow_production=true`.

### Le formulaire

| Champ | Variable | Si vide |
|---|---|---|
| Action | `incident_audit_action` | `report` |
| Environnement (`TEST`, `DEV01`... `PROD`) | `was_environment` | obligatoire dans AWX |
| Serveur d'applications (séparés par des virgules) | `incident_audit_server` | tous |
| Application | `incident_audit_application` | toutes |
| Incident : de / à | `incident_audit_start`, `incident_audit_end` | les dernières heures |
| Nombre d'heures sans dates | `incident_audit_hours` | 24 |
| Confirmation PRODUCTION | `model_allow_production` | `false` |
| Résultat | `incident_audit_delivery` | `html` |
| Destinataires | `incident_audit_mail_to` | obligatoire si envoi |
| Serveur SMTP | `incident_audit_smtp_host` | `localhost` |
| Analyse | `incident_audit_ai_provider` | `copilot` |

Les dates s'écrivent `10/12/2026 08:00` ou `2026-12-10 08:00`, à l'heure du serveur.
L'environnement ne choisit pas les machines : c'est le rôle de l'inventaire.

## 4. Fonctionnement du playbook

| Étape | Où | Fichier du rôle | Ce qui se passe |
|---|---|---|---|
| 1. Contrôle | contrôleur | `tasks/check.yml` | environnement, noms, dates et type de résultat ; une erreur arrête tout |
| 2. Audit | deployment manager | `tasks/audit.yml` | état, activation ou désactivation ; lecture des 5 journaux d'audit les plus récents |
| 3. Collecte | machines (`was_install`) | `tasks/collect.yml` | commandes système, journaux, applications par serveur, en lecture seule |
| 4. Rapport | contrôleur | `tasks/report.yml`, `files/analyse.py` | analyse, Copilot, mail |

Les étapes 3 et 4 ne s'exécutent que pour l'action `report`. Pour cette action, si le deployment
manager ne répond pas, le rapport part quand même, sans l'audit, et le signale.

L'audit passe par le module `was_audit` et les handlers Jython `audit_policy.py` et `audit_report.py`.

### Ce qui est collecté

- **Système** : date, charge, version, disques, mémoire, processus Java, ports en écoute,
  erreurs système (`errpt` sur AIX), dernières connexions.
- **En root, sur demande** (`incident_audit_privileged=true`) : historique `su` et `sudo`.
- **Journaux** : `SystemOut*`, `startServer`, `stopServer`, `native_stderr` (erreurs, avertissements
  et messages de démarrage), 1500 lignes au plus par fichier.
- **Configuration** : `serverindex.xml`, pour savoir quel serveur porte quelle application.

## 5. Comment l'analyse décide

- **Début d'incident** : premier message grave d'un serveur (niveau E ou F, code finissant par E ou F,
  `OutOfMemory`, threads bloqués `WSVR0605W`).
- **Rétablissement** : le `WSVR0001I` ou `ADMU3000I` suivant (serveur ouvert) ; pour des threads
  bloqués seuls, le `WSVR0606W`. Sinon : « non constaté ».
- **Plage horaire** : elle porte sur le début de l'incident, le rétablissement peut être après.
- **Composant et type** : d'après les codes (`J2CA`, `DSRA`, `SECJ`, `CWPKI`, `WTRN`, `SRVE`...).
  Une saturation mémoire pèse le plus lourd, puis le premier message.
- **Qui** : utilisateurs de l'audit d'une heure avant le début jusqu'au rétablissement
  (ou une heure après le début s'il n'est pas constaté).

## 6. Le résultat

- `html` : `rapport.html`.
- `package` : un zip avec le rapport, `rapport.json`, les extraits de journaux, les commandes système
  et la sortie d'audit.

Le rapport rappelle les critères de recherche et affiche des avertissements : serveur ou application
introuvable, cellule absente des machines, journaux tronqués.

## 7. Prérequis et secrets

- Collection `community.general` (mail).
- CLI GitHub Copilot dans l'Execution Environment pour la proposition Copilot. Sans elle ou sans
  jeton, le rapport garde les pistes intégrées.
- Secrets, par variables d'environnement (credential AWX) : `WAS_AUDITOR_PASSWORD`,
  `WAS_AUDIT_KEYSTORE_PASSWORD`, `SMTP_USER`, `SMTP_PASSWORD`, `COPILOT_GITHUB_TOKEN`.
- Le compte auditeur à déclarer à l'activation se donne par `incident_audit_auditor_id`
  (variable supplémentaire, absente du formulaire).
- Journaux en format français : `incident_audit_log_date_order=DMY` (défaut `MDY`).

## 8. Sécurité des données

Les mots de passe et jetons repérés sont masqués dans le rapport, le package et l'envoi à Copilot.
Pour Copilot, les adresses, noms de machines et utilisateurs repérés sont aussi masqués.
Ce masquage est fait au mieux. Le rapport et le package gardent noms, adresses et utilisateurs :
limiter leur diffusion. `incident_audit_ai_provider=none` n'envoie rien à Copilot.

## 9. Limites

- L'audit ne montre que ce qui a suivi son activation et le redémarrage.
- La présence d'un utilisateur autour d'un incident ne prouve pas sa responsabilité.
- Les commandes système montrent l'état au moment de la collecte ; `errpt` et `last` donnent les
  dernières entrées, sans filtre sur la plage horaire.
- `SystemErr.log` n'est pas lu.
- La proposition Copilot est à valider avant application.
- **Pas encore essayé sur une vraie cellule** : à vérifier en TEST, la lecture de l'état et du rapport
  d'audit, le format des dates des journaux et l'appel à Copilot.

## 10. Dépannage

| Symptôme | À vérifier |
|---|---|
| Aucun incident trouvé | la plage, le format de date des journaux, le filtre serveur ou application |
| « Aucun utilisateur identifié » | audit activé avant l'incident, rôle auditor, mot de passe du keystore |
| « Copilot non interrogé » | `COPILOT_GITHUB_TOKEN` et la CLI dans l'Execution Environment |
| Mail non reçu | serveur SMTP, port, `incident_audit_smtp_secure`, destinataires |

Tests sans cellule : `python3 ci/test-incident-audit.py`.

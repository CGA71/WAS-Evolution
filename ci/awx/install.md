# AWX — ordre d'installation des objets

Ce document donne l'ordre dans lequel lancer les scripts de `ci/awx/` pour créer,
dans un AWX vide, tous les objets du projet WAS Evolution. Ordre validé le
2026-11-23 sur un AWX 24.6.1 vierge, avec le projet sur la branche `features` :
tous les scripts sont passés sans erreur.

Les scripts tournent depuis n'importe quel hôte qui joint AWX. Ils demandent
`bash`, `curl` et `python3`. Ils sont rejouables : chaque objet est retrouvé par
son nom et mis à jour.

## 1. À créer à la main dans AWX, une seule fois

Aucun script ne crée ces objets : ils portent un secret ou un choix de site.

| Objet | Nom attendu | Remarque |
|---|---|---|
| Projet | `WAS Evolution` | Git, `https://github.com/CGA71/WAS-Evolution.git`, **branche `features`**, environnement d'exécution par défaut renseigné |
| Credential machine | `ServeurAIX (ansible)` | clé SSH du compte WAS sur ServeurAIX |
| Environnement d'exécution | — | au moins un job template doit en porter un : `apply-cell-workflow.sh` le reprend (sinon `could not work out which Execution Environment to use`) |
| Credential vault | `WAS AIX vault` | optionnelle, voir `docs/vault.md` ; utile seulement si `sudo su -` demande un mot de passe |
| Credential WAS | type `WAS administrative user` | optionnelle, à créer **après** l'étape 2 qui crée le type ; sans elle les templates la demandent au lancement |

**Branche du projet.** Les playbooks de fix pack (`traditional_jvm_stop.yml`,
`traditional_jvm_start.yml`, `traditional_fixpack_dmgr.yml`,
`traditional_fixpack_ihs.yml`) n'existent que sur `features`. Un projet sur une
autre branche fait échouer l'étape 4 avec
`{"playbook": ["Playbook not found for project."]}`.

## 2. Connexion à AWX

```sh
# Chaque script demande l'instance AWX (menu tiré de ci/awx/awx-instances.properties :
# exp = preprod et prod, fab = dev et val, tst = test), puis le compte AD et son mot de passe.
# Pour répondre à l'avance : export AWX_INSTANCE=fab AWX_USER=<compte AD>
export AWX_TOKEN_FILE=~/.awx-token     # optionnel : jeton AWX, à la place du mot de passe
# export AWX_CA_FILE=/chemin/ca.pem    # optionnel : vérifie le certificat d'AWX, sinon curl -k
```

## 3. Ordre des scripts

Tout d'un coup, dans cet ordre, l'instance AWX, le compte AD et le mot de
passe demandés une seule fois (le mot de passe est vérifié avant la première
étape) :

```sh
bash ci/awx/apply-all.sh                      # menu des phases (Entrée = install)
bash ci/awx/apply-all.sh install              # toutes les étapes, cacerts compris, prérequis contrôlés
bash ci/awx/apply-all.sh transfer             # export d'un AWX, import à blanc puis confirmé dans un autre (§ 6)
bash ci/awx/apply-all.sh --list               # promote cell-workflow templates survey cacerts fixpack application-workflows certificates
bash ci/awx/apply-all.sh --from fixpack       # reprendre là où un échec a arrêté
bash ci/awx/apply-all.sh --only survey,cacerts
AWX_PROMOTE=v0.2.0 bash ci/awx/apply-all.sh   # le projet passé en v0.2.0 d'abord
```

Le premier échec arrête tout et affiche le `--from` qui reprend. `cacerts`
passe avant `fixpack` (que `AWX_FIXPACK_CACERTS_GROUP` y raccorde) ;
`certificates` prend l'inventaire `WAS AIX` sauf `AWX_CERT_INVENTORY` ou
`AWX_PORTAL_INVENTORY`. Ou script par script :

```sh
bash ci/awx/apply-cell-workflow.sh            # 1
bash ci/awx/apply-templates.sh                # 2
bash ci/awx/apply-survey.sh                   # 3
bash ci/awx/apply-fixpack.sh                  # 4
bash ci/awx/apply-application-workflows.sh    # 5
AWX_INVENTORY="WAS AIX" \
  bash ci/awx/apply-certificates.sh           # 6
```

| # | Script | Crée | A besoin de |
|---|---|---|---|
| 1 | `apply-cell-workflow.sh` | inventaire `WAS AIX` et sa source, templates 0 à 8, workflow `WAS AIX - cell on ServeurAIX` ; lance aussi `apply-survey.sh` | projet, un environnement d'exécution |
| 2 | `apply-templates.sh` | templates de configuration 9 à 23, ajoutés au workflow | étape 1 |
| 3 | `apply-survey.sh` | formulaire du workflow et des templates, invite *Job type* (Check) | étapes 1 et 2 — à relancer après 2 pour couvrir les nouveaux templates |
| 4 | `apply-fixpack.sh` | templates fix pack deployment manager et IHS/plugin, arrêt/démarrage des JVM par lot, workflow `WAS AIX - Fix pack WAS by JVM batch` | étape 1 (inventaire, template `WAS AIX - 2. Fix packs: Installation Manager`), projet sur `features` |
| 5 | `apply-application-workflows.sh` | workflows `WAS AIX - Application: deploy` et `decommission`, template `Applications - portal` | étape 1 |
| 6 | `apply-certificates.sh` | templates de certificats et leur planification, par organisation | `AWX_INVENTORY` et/ou `AWX_PORTAL_INVENTORY` **obligatoires** |

Les étapes 4 et 5 s'arrêtent avec `run apply-cell-workflow.sh first` si
l'étape 1 n'a pas été faite.

## 4. Variables utiles

| Variable | Défaut | Script |
|---|---|---|
| `AWX_PROJECT` | `WAS Evolution` | tous |
| `AWX_CELL_INVENTORY` / `AWX_INVENTORY` | `WAS AIX` | 1, 2, 4, 5 |
| `AWX_APP_INVENTORY_ENVIRONMENTS` | vide | 5 — vide : pas de lecture quotidienne planifiée |
| `AWX_WEB_MACHINE_CRED` | `AWX web front (ansible)` | 5 — absente : à rattacher à la main au template du portail |
| `AWX_ORGANIZATION` | `Default` | 6 |
| `AWX_INVENTORY`, `AWX_PORTAL_INVENTORY` | vides | 6 — au moins un des deux |

## 5. Vérifier

```sh
bash ci/awx/apply-cell-workflow.sh --show     # graphe du workflow de la cellule
bash ci/awx/apply-fixpack.sh --show           # nœuds du workflow fix pack
bash ci/awx/apply-survey.sh --show            # formulaires attachés
```

Attendu après les six étapes : le projet, l'inventaire `WAS AIX`, quatre
workflows (cellule, fix pack WAS par lot de JVM, déploiement et
décommissionnement d'application) et leurs templates.

## 6. Copier un projet et ses workflows vers un autre AWX

`awx-transfer.py` (python3 seul) exporte en JSON un projet, des workflows ou
des job templates **avec tout ce dont ils ont besoin** (templates lancés,
workflows imbriqués, inventaires et leurs sources, environnements
d'exécution, types de credential personnalisés, labels, surveys, graphe des
workflows, planifications), puis le rejoue sur un autre AWX. Tout est écrit
par nom, jamais par id : l'import retrouve chaque objet par son nom et le
met à jour, ou le crée. Un rejeu ne change rien.

```sh
# sur l'AWX source
export AWX_API=https://<awx-features>/api/v2
python3 ci/awx/awx-transfer.py export -o awx.json \
    --project "WAS Evolution" --all-workflows

# sur l'AWX cible : d'abord à blanc, puis pour de bon
export AWX_API=https://<awx-fab>/api/v2
python3 ci/awx/awx-transfer.py import awx.json --dry-run
python3 ci/awx/awx-transfer.py import awx.json \
    --project-branch "WAS Evolution=fab" \
    --project-url "WAS Evolution=https://<gitlab>/<groupe>/was-evolution.git"
```

| Option (import) | Effet |
|---|---|
| `--dry-run` | ne fait que lire, dit ce qui serait créé, modifié, supprimé |
| `--project-branch NOM=BRANCHE` | branche ou tag du projet sur la cible |
| `--project-url NOM=URL` | dépôt du projet sur la cible (GitLab interne…) |
| `--map TYPE:ANCIEN=NOUVEAU` | renomme à l'arrivée : `credential:"ServeurAIX (ansible)"="AIX prod"`, `project:…`, `inventory:…`, `organization:…` |
| `--no-survey` | aucun survey : retirés et désactivés sur la cible |
| `--schedules` | rejoue aussi les planifications (`--disable-schedules` : créées désactivées) |
| `--skip-project-update` | ne synchronise pas le projet (les templates peuvent alors être refusés) |

À l'export : `--project NOM` (le projet et tous ses job templates ;
`--project-only` pour le projet seul), `--workflow NOM`, `--job-template NOM`
(répétables), `--all-workflows`, `--no-schedules`.

**Jamais copié** : les credentials (AWX ne rend pas leurs secrets) et les
organisations. Le fichier les liste ; elles doivent exister sur la cible,
l'import dit lesquelles manquent et rattache les autres. Les valeurs par
défaut des questions de type mot de passe sont vidées à l'export.

**Attention** : l'import rend la cible identique au fichier pour ce qu'il
contient. Un nœud de workflow absent du fichier est **supprimé** sur la
cible. Ce qui n'est pas dans le fichier n'est pas touché. Lancer `--dry-run`
d'abord.

Testé contre un faux AWX : `python3 ci/test-awx-transfer.py`.

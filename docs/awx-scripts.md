# Les scripts AWX : fonctionnement

Ce document décrit comment fonctionnent les scripts de [`ci/awx/`](../ci/awx/) :
les scripts shell qui déclarent AWX par son API, le script Python qui copie un
AWX vers un autre, et surtout les **formulaires (surveys) écrits en JSON** et la
façon dont ils arrivent dans AWX.

Ce que les scripts créent et dans quel ordre les lancer à la main :
[`ci/awx/install.md`](../ci/awx/install.md).

---

## 1. Principe

AWX est hébergé ailleurs. Rien n'y est cliqué : tout ce qu'il doit contenir
(inventaires, job templates, workflows, formulaires, planifications) est
**déclaré par un script**, à partir des fichiers du dépôt. Le dépôt répond donc
à la question « qu'y a-t-il dans AWX », et un AWX reconstruit contient la même
chose.

Trois règles valent pour tous les scripts :

| Règle | Conséquence |
|---|---|
| **Par nom, jamais par id** | chaque objet est cherché par son nom (`GET /<type>/?name=…`) ; trouvé, il est mis à jour (`PATCH`), absent, il est créé (`POST`). Un script relancé ne crée pas de doublon et ne change rien à ce qui est déjà juste. |
| **Aucun secret** | aucun script ne crée ni ne rattache de credential : les templates ont `ask_credential_on_launch` et les credentials (Machine, Vault) sont choisies au lancement. |
| **Un rôle, un template** | chaque étape a son propre job template, lançable seul ; les workflows les enchaînent. Rejouer une étape ne coûte qu'une session wsadmin. |

---

## 2. Quel AWX, sous quel compte

### 2.1 `awx-instances.properties`

La liste des AWX. Une instance = deux clés :

```properties
exp.url=https://awx.cloud-exp.siteb/api/v2/
exp.serves=preprod, prod

fab.url=https://awx.cloud-fab.siteb/api/v2/
fab.serves=dev, val

tst.url=https://awx.cloud-tst.siteb/api/v2/
tst.serves=test
```

- `<nom>.url` : l'API de l'AWX, terminée par `/api/v2/`.
- `<nom>.serves` : ce que cet AWX déploie, affiché dans le menu.

Ajouter, renommer ou retirer un AWX : **ce fichier seulement**. Aucun script ne
contient d'URL ni de nom d'instance. Un autre fichier peut être désigné par
`AWX_INSTANCES_FILE`.

### 2.2 `awx-target.sh`

Chargé (`. "$HERE/awx-target.sh"`) au début de chaque script. Il :

1. lit `awx-instances.properties` (lignes `clé=valeur`, `#` = commentaire, fins
   de ligne Windows tolérées) ;
2. affiche le menu des instances et demande laquelle — sauf si `AWX_INSTANCE`
   la donne déjà ; une réponse hors liste arrête le script ;
3. demande le **compte AD** — sauf si `AWX_USER` le donne ;
4. pose `API` et `AWX_USER`, et les **exporte** (`AWX_API`, `AWX_USER`,
   `AWX_INSTANCE`) : un script lancé par un autre trouve tout et ne redemande
   rien.

`AWX_API` déjà positionnée saute le menu : c'est ainsi qu'on vise un AWX absent
de la liste, et c'est ce que voient les scripts enfants.

Les questions sont lues sur `/dev/tty` : sans terminal (CI, cron), le script
s'arrête en disant quelle variable positionner.

### 2.3 Le mot de passe

Demandé ensuite par chaque script, dans cet ordre de préférence :

| Source | Comment |
|---|---|
| `AWX_TOKEN_FILE` | un fichier contenant un jeton personnel AWX (Utilisateur > Tokens). Envoyé en `Authorization: Bearer` depuis un fichier d'en-tête `0600`. Révocable, aucun mot de passe saisi. |
| `AWX_NETRC_FILE` | un netrc déjà écrit par le script appelant (`apply-all.sh`, `apply-cell-workflow.sh`) : le mot de passe n'est saisi qu'une fois par lancement. |
| saisie | `AWX password for <compte>:` — lu sans écho, écrit dans un netrc `0600`. |

Le secret n'atteint **jamais** une ligne de commande (`curl -u` l'exposerait dans
la liste des processus) ni une variable d'environnement. Le netrc et les corps
de requête vivent dans un répertoire temporaire créé par `tempfile.mkdtemp` de
Python (mode `0700`), supprimé à la sortie (`trap … EXIT`).

### 2.4 Réseau

Chaque appel passe par une fonction `api` :

```sh
curl -sS -k --noproxy '*' <auth> -X <méthode> -H "Content-Type: application/json" "$API<chemin>" …
```

- `--noproxy '*'` : AWX est joint en direct ; à travers le proxy HTTP du site son
  API répond **504 Gateway Timeout**.
- `-k`, ou `--cacert "$AWX_CA_FILE"` si l'autorité interne est fournie.

---

## 3. Anatomie d'un script `apply-*.sh`

Tous suivent le même squelette :

```
set -euo pipefail                  arrêt à la première erreur
HERE=… ; . awx-target.sh           quel AWX, quel compte
WORKDIR=$(mkdtemp) ; trap rm EXIT  répertoire privé
authentification                   jeton / netrc hérité / saisie
api()  py()  id_of()  upsert()     les outils
--show                             lecture seule : ce qu'AWX contient
déclarations                       inventaire, templates, formulaires, graphe
```

**`py`** : `python3 -c "<code>" args…`. Tout le JSON est **produit et lu par
Python** (bibliothèque standard), jamais par `sed` ou `jq` : `jq` n'est pas sur
AIX, et `sed -E` non plus. Les valeurs passent en arguments (`sys.argv`), jamais
collées dans le code, ce qui évite tout problème de guillemets.

**`id_of <type> <nom>`** : l'id d'un objet par son nom, vide s'il n'existe pas
(le nom est encodé par `urllib.parse.quote`).

**`upsert <type> <nom>`** : le corps est préparé dans `$BODY` par `py`, puis
`PATCH` si l'objet existe, `POST` sinon ; une réponse sans `id` arrête le script
avec le refus d'AWX (`refused: {...}`).

**Le graphe d'un workflow** : les nœuds sont créés (`workflow_nodes`) puis liés
par `POST /workflow_job_template_nodes/<n>/success_nodes/` avec `{"id": <suivant>}`.
`apply-cell-workflow.sh` retire d'abord les liens périmés ; `apply-fixpack.sh`
reconstruit ses nœuds à chaque passage à partir de sa liste `JVM_BATCHES`.

**`--show`** (cell-workflow, templates, survey, fixpack, application-workflows,
certificates) : n'écrit rien, affiche le graphe ou les formulaires actuels.

### 3.1 Ce que fait chaque script

| Script | Déclare | Formulaire |
|---|---|---|
| `apply-cell-workflow.sh` | inventaire `WAS AIX` et sa source (`inventories/aix/hosts.yml` du projet), templates 0 à 8, workflow `WAS AIX - cell on ServeurAIX` et son graphe ; lance `apply-survey.sh` à la fin | via `apply-survey.sh` |
| `apply-templates.sh` | templates de configuration 9 à 24, ajoutés en bout de workflow (sur la dernière feuille) | via `apply-survey.sh` |
| `apply-survey.sh` | le formulaire du workflow et de **chaque template atteint par son graphe**, l'invite *Job type* (Run / Check) | `was-build.json`, `fixpack.json` |
| `apply-cacerts.sh` | template `WAS AIX - cacerts: update` sur l'inventaire `WAS AIX` (créé par `apply-cell-workflow.sh`, qui passe avant), planification hebdomadaire optionnelle | `cacerts-update.json`, **complété depuis l'inventaire** (§ 4.5) |
| `apply-discover.sh` | template `WAS AIX - Inventory discovery` sur l'inventaire `WAS AIX` : `discover-hosts.sh` sur une liste de serveurs, un `hosts.yml` déposé sur le groupe `discover_report` | `inventory-discovery.json` |
| `apply-fixpack.sh` | fix pack deployment manager, IHS/plugin, come back, arrêt/démarrage JVM par lot, contrôle IHS, audit d'incident, workflow `WAS AIX - Fix pack WAS by JVM batch` (avec cacerts si `AWX_FIXPACK_CACERTS_GROUP`) | plusieurs, **fusionnés** (§ 4.4) |
| `apply-application-workflows.sh` | workflows `Application: deploy` et `Application: decommission` (avec approbation), inventaire applicatif et portail | `application-deploy.json`, `application-decommission.json` |
| `apply-certificates.sh` | templates `Certificates - inventory` / `renew` / `portal` d'une organisation, planification quotidienne | — |
| `promote.sh` | la branche/tag SCM du projet, mise à jour attendue ; remise à la valeur précédente si le tag n'existe pas | — |

---

## 4. Les formulaires (surveys) en JSON

### 4.1 Où ils sont

Un fichier par formulaire dans [`ci/awx/surveys/`](../ci/awx/surveys/). Ce sont
**exactement** les corps qu'attend l'API d'AWX sur
`/api/v2/<job_templates|workflow_job_templates>/<id>/survey_spec/` : un script
les envoie tels quels (ou après une transformation décrite plus bas). Les
modifier dans l'interface d'AWX ne sert à rien : le prochain passage du script
remet le contenu du fichier.

### 4.2 Le format

```json
{
  "name": "WAS AIX JVM batch",
  "description": "Which JVMs this run stops or starts.",
  "spec": [
    {
      "question_name": "JVM batch",
      "question_description": "Texte d'aide affiché sous la question.",
      "variable": "jvm_batch",
      "type": "multiplechoice",
      "required": true,
      "min": 0,
      "max": 1024,
      "default": "512",
      "choices": "512\n1024\n1536\n2048\nALL\nNODEAGENT\nDMGR"
    }
  ]
}
```

| Champ | Rôle |
|---|---|
| `name`, `description` | titre du formulaire (affiché dans AWX, sans effet sur le job) |
| `spec` | la liste ordonnée des questions |
| `question_name` | le libellé affiché |
| `question_description` | l'aide sous la question |
| `variable` | **la variable Ansible** que reçoit le playbook (extra var) |
| `type` | `text`, `textarea`, `password`, `integer`, `float`, `multiplechoice` (une valeur), `multiselect` (plusieurs) |
| `required` | réponse obligatoire |
| `min`, `max` | longueur (texte) ou bornes (nombre) |
| `default` | valeur proposée ; pour `multiselect`, les valeurs séparées par `\n` |
| `choices` | pour `multiplechoice` / `multiselect` : les valeurs **séparées par `\n`** dans une seule chaîne |

Deux comportements d'AWX à connaître :

- **Une question facultative sans réponse envoie `""`**, pas « rien ». Les rôles
  lisent donc ces variables avec `| default(<valeur>, true)` : le `true` fait
  qu'une chaîne vide retombe sur la valeur calculée. C'est ce qui permet aux
  noms d'objets WAS du formulaire de construction d'être facultatifs : vide =
  dérivé, rempli = imposé.
- Une question `integer` avec un `default` envoie ce défaut si elle n'est pas
  remplie (`was_cluster_members_per_node` vaut 1).

Un `multiselect` arrive au playbook comme une **liste** ; un `multiplechoice`
`true`/`false` arrive comme la **chaîne** `"true"`/`"false"` (d'où les `| bool`
dans les rôles).

### 4.3 L'envoi

Toujours deux appels, puis une vérification :

```sh
api POST  "/job_templates/<id>/survey_spec/" --data-binary "@formulaire.json"
api PATCH "/job_templates/<id>/" -d '{"survey_enabled": true}'
```

- Le `POST` sur `survey_spec` **remplace** le formulaire entier : il n'y a pas
  de fusion côté AWX, le fichier est la vérité.
- Sans `survey_enabled: true`, le formulaire existe mais n'est pas posé au
  lancement.
- `apply-survey.sh` relit ensuite le formulaire et s'arrête si AWX n'a enregistré
  aucune question.

Les formulaires des workflows d'application sont posés de la même façon sur
`/workflow_job_templates/<id>/survey_spec/`, le workflow étant créé avec
`survey_enabled: true` et `ask_variables_on_launch: false` (le formulaire
remplace la zone libre d'extra vars).

### 4.4 Plusieurs fichiers fusionnés : `a.json+b.json`

`apply-fixpack.sh` et `apply-cacerts.sh` ont une fonction `form` qui accepte
plusieurs fichiers joints par `+` :

```sh
make_jt "$START_JT" traditional_jvm_start.yml \
        jvm-batch.json+jvm-nodeagent-start.json+jvm-class-cache.json ""
form "workflow_job_templates/$WF_ID" "fixpack-target.json+jvm-class-cache.json" "workflow …"
```

Python charge le premier fichier, **ajoute à la suite** les questions (`spec`)
des suivants, garde le `name` et la `description` du premier, écrit le résultat
dans le répertoire temporaire, et c'est ce fichier fusionné qui est envoyé. Un
nom sans répertoire désigne un fichier de `surveys/`.

Intérêt : une question commune (la purge du cache de classes, la cible du fix
pack) est écrite **une fois** et réutilisée par plusieurs templates et par le
workflow, au lieu d'être recopiée.

### 4.5 Un formulaire complété à l'envoi : cacerts

`cacerts-update.json` déclare `target_env_group` en `text`. Avant l'envoi,
`apply-cacerts.sh` :

1. lit `inventories/aix/hosts.yml` avec PyYAML ;
2. y trouve le groupe `cacerts` (`AWX_CACERTS_PARENT_GROUP`) et retient chacun
   de ses sous-groupes, récursivement : les groupes de la cellule (`dmgr`,
   `nodeagents`…) n'apparaissent pas ;
3. transforme la **première question** en `multiplechoice` dont les `choices`
   sont ces groupes, `default` vide.

Un lancement ne peut donc pas viser un groupe qui n'existe pas, et ajouter un
groupe sous `cacerts` suffit pour qu'il apparaisse dans la liste au prochain
passage du script. Sans PyYAML, la question reste un texte libre (avertissement
`inventory groups not read`) et c'est le playbook qui refuse un groupe inconnu,
ou un groupe dont un hôte n'a pas `cacerts_trusted_certs` (un groupe de la
cellule).

### 4.6 Quel formulaire sur quel template

| Formulaire | Variables | Posé sur |
|---|---|---|
| `was-build.json` | `was_environment`, `was_channel`, `was_topology`, noms `survey_was_*`, `was_cluster_members_per_node`, `model_allow_production` | workflow de la cellule **et** chacun de ses templates (lancés seuls, ils ont le même formulaire) |
| `fixpack.json` | composant, versions WAS / IHS / plugin / SDK, homes | `2. Fix packs: Installation Manager`, `4. Fix packs: WAS` (choisi par `own_spec` dans `apply-survey.sh`) |
| `fixpack-target.json` | `was_environment`, `imcl_server`, `model_allow_production` | fix pack deployment manager, fix pack IHS ; workflow fix pack (avec `jvm-class-cache.json`) |
| `fixpack-imcl.json` | `was_environment`, `imcl_selected_components`, `imcl_server`, `model_allow_production` | formulaire Installation Manager par composant |
| `fixpack-rollback.json` | composant et versions visées, homes | `Fix pack: come back` |
| `jvm-batch.json` | `jvm_batch`, `jvm_node` | arrêt et démarrage JVM par lot |
| `jvm-nodeagent-start.json` | `jvm_nodeagent_start_servers` | démarrage JVM par lot (fusionné) |
| `jvm-class-cache.json` | `jvm_purge_class_cache` | démarrage JVM par lot, workflow fix pack (fusionné) |
| `ihs-control.json` | `ihs_action`, `ihs_instances`, `was_environment`, `model_allow_production` | `IHS: status, stop, start, restart` |
| `incident-audit.json` | action, serveur, application, période, envoi | `Incident audit and analysis` |
| `cacerts-update.json` | `target_env_group` (liste des groupes), `deployment_targets` | `cacerts: update` |
| `inventory-discovery.json` | `discover_servers`, `was_environment`, `discover_was_user`, `discover_was_password` (type password), `survey_discover_report_dir` | `Inventory discovery` |
| `application-deploy.json` | `was_environment`, `application_name`, `application_force_reinstall` | workflow `Application: deploy` |
| `application-decommission.json` | `was_environment`, `application_name`, retrait cluster / nœud / profil | workflow `Application: decommission` |

`model_allow_production` (faux par défaut) est le garde-fou : un environnement
de production n'est accepté que si l'opérateur l'a coché.

### 4.7 Ajouter ou modifier une question

1. Éditer le fichier de `surveys/` (ou en créer un). `variable` doit être le nom
   lu par le rôle ; une question facultative doit être lue avec
   `| default(…, true)`.
2. Valider le JSON : `python3 -m json.tool ci/awx/surveys/<fichier>.json`
   (la phase `install` d'`apply-all.sh` contrôle tous les fichiers avant de
   commencer).
3. Relancer le script qui pose ce formulaire (tableau ci-dessus), ou
   `apply-all.sh` avec la phase concernée.
4. Vérifier : `bash ci/awx/apply-survey.sh --show` liste les questions de
   chaque template du workflow.

Un nouveau template du workflow de la cellule reçoit automatiquement
`was-build.json` : `apply-survey.sh` prend les templates **dans le graphe** du
workflow, pas dans une liste figée.

---

## 5. `apply-all.sh` : le script chapeau

Lance les scripts dans l'ordre, avec **une seule saisie** : la phase, l'instance,
le compte AD, le mot de passe. Le mot de passe est écrit une fois dans un netrc
privé (`AWX_NETRC_FILE`, hérité par tous les scripts) et **vérifié** sur
`/api/v2/me/` avant la première étape : un mauvais mot de passe s'arrête là, pas
au milieu.

### 5.1 Phases

```
$ bash ci/awx/apply-all.sh
Phases:
   1  install       everything, cacerts included (prerequisites checked first)
   2  cell          the cell: workflow, templates 0-23, forms
   3  cacerts       the cacerts job and its inventory
   4  fixpack       cacerts, then the fix packs (JVM batches, IHS, come back, audit)
   5  applications  application workflows, portal, certificates
   6  export        awx-transfer.py: this AWX written to a JSON file
   7  import        awx-transfer.py: a JSON file replayed here (dry run, then confirm)
   8  transfer      export from one AWX, import into another
Phase [1-8 or name, Enter = install]:
```

| Phase | Étapes |
|---|---|
| `install` | `promote` (si `AWX_PROMOTE`), `cell-workflow`, `templates`, `survey`, `cacerts`, `fixpack`, `application-workflows`, `certificates` |
| `cell` | `cell-workflow`, `templates`, `survey` |
| `cacerts` | `cacerts` |
| `fixpack` | `cacerts`, `fixpack` |
| `applications` | `application-workflows`, `certificates` |
| `export` | `awx-transfer.py export` de l'AWX choisi vers un fichier JSON |
| `import` | `awx-transfer.py import` d'un fichier dans l'AWX choisi : **à blanc d'abord**, appliqué après confirmation |
| `transfer` | export depuis un AWX, puis import dans un autre : la source et la cible sont demandées chacune (instance, mot de passe) |

La phase **`install`** installe tout, cacerts compris, et contrôle d'abord les
prérequis : `bash`, `curl`, `python3`, PyYAML (sinon le formulaire cacerts reste
en texte libre), la validité de tous les `surveys/*.json`, et indique si le
workflow fix pack enchaînera cacerts (`AWX_FIXPACK_CACERTS_GROUP`).

### 5.2 Options

```sh
bash ci/awx/apply-all.sh install                 # phase nommée (ou AWX_PHASE=install)
bash ci/awx/apply-all.sh install --from fixpack  # reprendre dans la phase
bash ci/awx/apply-all.sh --only survey,cacerts   # certaines étapes, dans l'ordre
bash ci/awx/apply-all.sh --list                  # phases et étapes, rien lancé
AWX_INSTANCE=fab AWX_USER=<compte> AWX_PHASE=install bash ci/awx/apply-all.sh   # sans question (sauf mot de passe)
```

Sans terminal et sans phase, c'est `install`. Le premier échec arrête tout,
liste les étapes faites et affiche la commande qui reprend
(`apply-all.sh <phase> --from <étape>`). Chaque script étant rejouable, tout
relancer ne casse rien.

### 5.3 Export, import, transfert (`awx-transfer.py`)

```sh
bash ci/awx/apply-all.sh export      # instance ? -> awx-export-<instance>-<date>.json
bash ci/awx/apply-all.sh import      # instance ? fichier ? -> à blanc, puis "Apply this import on fab? [y/N]"
bash ci/awx/apply-all.sh transfer    # instance source ? -> export ; instance cible ? -> à blanc, confirmation, import

# sans question (sauf mots de passe) : de tst vers fab, la branche du projet changée à l'arrivée
AWX_INSTANCE=tst AWX_TARGET_INSTANCE=fab AWX_USER=<compte> \
AWX_IMPORT_ARGS='--project-branch "WAS Evolution=fab"' \
    bash ci/awx/apply-all.sh transfer
```

- **Export** : par défaut `--project "WAS Evolution" --all-workflows` ;
  `AWX_EXPORT_ARGS` le remplace (même syntaxe que la ligne de commande de
  `awx-transfer.py`, guillemets compris). Le fichier est `AWX_TRANSFER_FILE`,
  sinon `awx-export-<instance>-<date>.json` dans le répertoire courant.
- **Import** : le fichier est `AWX_TRANSFER_FILE`, sinon demandé. Le script
  lance **toujours** `--dry-run` d'abord (ce qui serait créé, modifié,
  supprimé), puis demande confirmation. `AWX_IMPORT_YES=1` applique sans
  demander ; sans terminal et sans elle, il s'arrête après l'essai à blanc.
  Les options d'import passent par `AWX_IMPORT_ARGS` (`--project-branch`,
  `--project-url`, `--map`, `--schedules`, `--no-survey`, … : § 6).
- **Transfert** : la cible est demandée après l'export (`AWX_TARGET_INSTANCE`
  pour répondre d'avance) avec son propre mot de passe ; une cible égale à la
  source est refusée. Avec des jetons, `AWX_TARGET_TOKEN_FILE` est celui de la
  cible.

Le mot de passe saisi par `apply-all.sh` est transmis à `awx-transfer.py` par
le même netrc privé (`AWX_NETRC_FILE`) : rien n'est redemandé.

Les variables propres à chaque script (`AWX_ORGANIZATION`, `AWX_FIXPACK_CACERTS_GROUP`,
`AWX_CACERTS_SCHEDULE_GROUP`, …) sont transmises telles quelles. L'étape
`certificates` prend l'inventaire `WAS AIX` sauf `AWX_CERT_INVENTORY` ou
`AWX_PORTAL_INVENTORY`.

---

## 6. `awx-transfer.py` : copier un AWX vers un autre

Python 3.6+, bibliothèque standard seulement (`urllib`, `json`, `ssl`).

```sh
python3 ci/awx/awx-transfer.py export -o awx.json --project "WAS Evolution" --all-workflows
python3 ci/awx/awx-transfer.py import awx.json --dry-run
python3 ci/awx/awx-transfer.py import awx.json --project-branch "WAS Evolution=fab"
```

**Export** : lit AWX et écrit un JSON (`format: was-evolution-awx-export/1`) avec
ce qui est demandé et tout ce dont il dépend — templates et workflows lancés
par un workflow (imbriqués compris), projets, inventaires et leurs sources,
environnements d'exécution, types de credential personnalisés, labels,
**surveys**, graphe des workflows (nœuds, liens, approbations), planifications.
Toutes les références sont écrites **par nom** (`ref_of`), les champs propres à
un AWX (id, dates, liens) sont retirés (`strip`).

**Import** : rejoue le fichier sur l'AWX cible, objet par objet, par nom
(création ou mise à jour). Le graphe d'un workflow est reconstruit nœud par
nœud ; les nœuds absents du fichier sont **supprimés**. Rien hors du fichier
n'est touché. `--dry-run` ne fait que lire et dit ce qui changerait.

**Les surveys dans le transfert** :

- à l'export (`clean_survey`), un formulaire vide est omis ; le défaut d'une
  question `password` revient d'AWX sous la forme `$encrypted$` — il est vidé,
  avec un avertissement ;
- à l'import (`survey`), le formulaire actuel de la cible est lu ; si une
  question `password` y a un défaut secret et que le fichier l'a vide, la valeur
  `$encrypted$` est renvoyée telle quelle pour qu'AWX **garde** le secret au lieu
  de l'effacer ; un formulaire identique n'est pas renvoyé ; `--no-survey` retire
  les formulaires et désactive `survey_enabled`.

Les credentials ne sont jamais exportées (AWX ne rend pas leurs secrets) : le
fichier les nomme, l'import dit lesquelles manquent sur la cible. Autres options
d'import : `--map TYPE:ANCIEN=NOUVEAU`, `--project-url`, `--skip-project-update`,
`--schedules`, `--disable-schedules`.

Connexion : `AWX_API` (obligatoire lancé seul), `AWX_TOKEN_FILE`, ou
`AWX_NETRC_FILE` (le netrc d'`apply-all.sh`), ou `AWX_USER` + mot de passe
demandé ; `AWX_CA_FILE`. Le plus simple est de passer par `apply-all.sh` (§ 5.3) :
instance choisie dans `awx-instances.properties`, mot de passe saisi une fois,
essai à blanc avant tout import.

---

## 7. Variables

| Variable | Rôle |
|---|---|
| `AWX_INSTANCE` | instance de `awx-instances.properties` (sinon menu) |
| `AWX_INSTANCES_FILE` | autre fichier d'instances |
| `AWX_API` | URL d'API prise telle quelle, sans menu |
| `AWX_USER` | compte AD (sinon demandé) |
| `AWX_TOKEN_FILE` | jeton personnel à la place du mot de passe |
| `AWX_NETRC_FILE` | netrc transmis par un script appelant |
| `AWX_CA_FILE` | autorité pour vérifier le certificat d'AWX |
| `AWX_PHASE` | phase d'`apply-all.sh` |
| `AWX_TRANSFER_FILE` | fichier d'export / d'import |
| `AWX_EXPORT_ARGS`, `AWX_IMPORT_ARGS` | options d'`awx-transfer.py` |
| `AWX_IMPORT_YES` | `1` : import appliqué sans confirmation |
| `AWX_TARGET_INSTANCE`, `AWX_TARGET_TOKEN_FILE` | cible d'un transfert |
| `AWX_PROMOTE` | tag `vX.Y.Z` appliqué au projet par `apply-all.sh` avant le reste |
| `AWX_PROJECT` | nom du projet (`WAS Evolution`) |
| `AWX_CELL_INVENTORY` / `AWX_INVENTORY` | inventaire de la cellule (`WAS AIX`) |
| `AWX_FIXPACK_CACERTS_GROUP` | groupe cacerts enchaîné après le fix pack WAS |
| `AWX_CACERTS_SCHEDULE_GROUP`, `AWX_CACERTS_RRULE` | exécution hebdomadaire de cacerts |
| `AWX_ORGANIZATION`, `AWX_CERT_INVENTORY`, `AWX_PORTAL_INVENTORY` | certificats |
| `AWX_APP_INVENTORY_ENVIRONMENTS`, `AWX_WEB_MACHINE_CRED` | portail applicatif |
| `SURVEY_SPEC` | autre formulaire pour `apply-survey.sh` |

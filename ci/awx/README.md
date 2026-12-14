# AWX — what it holds, declared through its API

**EN** — AWX is hosted elsewhere: this repository no longer installs it and needs no Kubernetes. These scripts declare, through AWX's API, what it must hold to build and configure the WAS cell on the AIX server (`inventories/aix`, ServeurAIX). They run from any host that reaches AWX, need `bash`, `curl` and `python3`, and are re-runnable: every object is found by name and patched.

**FR** — AWX est hébergé ailleurs : ce dépôt ne l'installe plus et n'a besoin d'aucun Kubernetes. Ces scripts déclarent, par l'API d'AWX, ce qu'il doit contenir pour construire et configurer la cellule WAS sur le serveur AIX (`inventories/aix`, ServeurAIX). Ils tournent depuis n'importe quel hôte qui joint AWX, demandent `bash`, `curl` et `python3`, et sont rejouables : chaque objet est retrouvé par son nom et mis à jour.

**Which AWX / Quel AWX** — every script starts by asking the AWX instance, from a menu built from [`awx-instances.properties`](awx-instances.properties) (one `<name>.url` and `<name>.serves` per instance: `exp` preprod and prod, `fab` dev and val, `tst` test), then your AD account, then its password. A script run by another (`apply-cell-workflow.sh` runs `apply-survey.sh`) asks nothing again. / Chaque script commence par demander l'instance AWX, dans un menu construit depuis [`awx-instances.properties`](awx-instances.properties) (un `<nom>.url` et un `<nom>.serves` par instance : `exp` preprod et prod, `fab` dev et val, `tst` test), puis ton compte AD, puis son mot de passe. Un script lancé par un autre (`apply-cell-workflow.sh` lance `apply-survey.sh`) ne redemande rien.

```
$ bash ci/awx/apply-templates.sh
AWX instances (ci/awx/awx-instances.properties):
   exp    preprod, prod
   fab    dev, val
   tst    test
AWX instance [exp/fab/tst]: fab
AD account: <account>
   AWX   fab - https://<awx fab>/api/v2/, as <account>
AWX password for <account>:
```

Without a terminal (or to skip the questions) / Sans terminal (ou pour sauter les questions) : `AWX_INSTANCE=fab AWX_USER=<account> bash ci/awx/…`.

```sh
export AWX_TOKEN_FILE=~/.awx-token          # optional: replaces the password / optionnel : remplace le mot de passe

bash ci/awx/apply-all.sh                    # phase menu: install (all, cacerts included), cell, cacerts, fixpack, applications, export, import, transfer
bash ci/awx/apply-all.sh install            # ALL of the below, in order, asked once / TOUT ce qui suit, dans l'ordre, une seule saisie
bash ci/awx/apply-all.sh transfer           # awx-transfer.py: export from one AWX, dry run then import into another
bash ci/awx/apply-all.sh --from fixpack     # resume after a failure / reprendre après un échec
bash ci/awx/apply-all.sh --only cacerts     # some steps only / certaines étapes seulement (--list)

bash ci/awx/apply-cell-workflow.sh          # 1. inventory, templates 0-8, workflow, survey
bash ci/awx/apply-templates.sh              # 2. configuration templates 9-23
bash ci/awx/apply-survey.sh                 #    (run by 1) the survey and the Job type prompt
AWX_ORGANIZATION="Client A" AWX_INVENTORY="Client A - WAS" \
    bash ci/awx/apply-certificates.sh       # certificate templates, per organisation

python3 ci/awx/awx-transfer.py export -o awx.json --project "WAS Evolution" --all-workflows
python3 ci/awx/awx-transfer.py import awx.json --dry-run   # on another AWX / sur un autre AWX (install.md §6)

bash ci/release.sh 0.2.0                    # galaxy.yml -> 0.2.0, tag v0.2.0, pushed
bash ci/awx/promote.sh v0.2.0               # the project runs v0.2.0 / le projet exécute v0.2.0
bash ci/awx/promote.sh                      # which version it runs / quelle version il exécute
```

**Versions** — AWX runs a tag, never `main`: `promote.sh` sets the project's SCM branch/tag, updates it, and puts the previous value back if the tag cannot be checked out. A rollback is `promote.sh` with the previous tag. `main` only with `--branch`, on purpose. / AWX exécute un tag, jamais `main` : `promote.sh` règle la branche/tag SCM du projet, le met à jour, et remet la valeur précédente si le tag ne peut être récupéré. Un retour arrière, c'est `promote.sh` avec le tag précédent. `main` seulement avec `--branch`, volontairement.

| Variable | Default | |
|---|---|---|
| `AWX_INSTANCE` | asked / demandée | an instance of `awx-instances.properties` (menu) / une instance de `awx-instances.properties` (menu) |
| `AWX_INSTANCES_FILE` | `ci/awx/awx-instances.properties` | the list of AWX instances / la liste des instances AWX |
| `AWX_API` | — | an API URL used as is, no menu (an AWX not listed) / une URL d'API prise telle quelle, sans menu (un AWX non listé) |
| `AWX_TOKEN_FILE` | — | file holding a personal access token; sent as `Authorization: Bearer` / fichier contenant un jeton d'accès personnel |
| `AWX_USER` | asked / demandé | the AD account; without a token, its password is typed at the prompt / le compte AD ; sans jeton, son mot de passe est saisi à l'invite |
| `AWX_CA_FILE` | — | CA certificate to verify AWX; without it `curl -k` / certificat d'autorité pour vérifier AWX ; sans lui `curl -k` |

**Network / Réseau** — every call is `curl -sS -k --noproxy '*'`. AWX is reached directly: through the site's HTTP proxy its API answers **504 Gateway Timeout**. / Chaque appel est `curl -sS -k --noproxy '*'`. AWX est joint en direct : à travers le proxy HTTP du site, son API répond **504 Gateway Timeout**.

**Secrets** — the token or password never reaches a command line: it is written to a `0600` file (header or netrc) in a temporary directory made by Python's `tempfile.mkdtemp`, removed on exit. No script creates or attaches a credential: they are chosen at launch. / Le jeton ou le mot de passe n'atteint jamais une ligne de commande : il est écrit dans un fichier `0600` (en-tête ou netrc) d'un répertoire temporaire créé par `tempfile.mkdtemp` de Python, supprimé à la sortie. Aucun script ne crée ni ne rattache de credential : elles sont choisies au lancement.

How the scripts, the JSON forms and awx-transfer.py work: [`docs/awx-scripts.md`](../../docs/awx-scripts.md). / Fonctionnement des scripts, des formulaires JSON et d'awx-transfer.py : [`docs/awx-scripts.md`](../../docs/awx-scripts.md).

See README section 20. / Voir la section 20 du README.

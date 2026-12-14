# ci/offline — the CI toolchain, in the repository

**EN** — Everything the pipeline installs, committed here so that a pipeline never reaches the internet. Each job checks this directory against `SHA256SUMS`, then installs from it with no network ([`install.sh`](install.sh)). Built for the jobs' base image, `CI_BASE_IMAGE` = `python:3.11-slim`, Docker, linux/amd64 — the targets of the playbooks are AIX servers, the jobs only run the checks. Ansible is **ansible-core 2.15**, the version AWX runs (a 2.15 controller needs Python 3.9 to 3.11, hence 3.11); ansible-lint 24.12.2 is the last release that accepts it, and each collection is the newest whose `requires_ansible` accepts 2.15.

**FR** — Tout ce que le pipeline installe, versionné ici pour qu'un pipeline n'aille jamais sur internet. Chaque job contrôle ce répertoire contre `SHA256SUMS`, puis installe depuis lui sans réseau ([`install.sh`](install.sh)). Construit pour l'image de base des jobs, `CI_BASE_IMAGE` = `python:3.11-slim`, Docker, linux/amd64 — les cibles des playbooks sont des serveurs AIX, les jobs ne font qu'exécuter les contrôles. Ansible est **ansible-core 2.15**, la version qu'exécute AWX (un contrôleur 2.15 exige Python 3.9 à 3.11, d'où 3.11) ; ansible-lint 24.12.2 est la dernière version qui l'accepte, et chaque collection est la plus récente dont le `requires_ansible` accepte 2.15.

```
requirements.txt      ansible-core, ansible-lint, yamllint, PyYAML, dulwich, merge3 - pinned
requirements-git.txt  dulwich, merge3 - the git checks only
wheels/               those packages and their dependencies, CPython 3.11, Linux x86_64
collections.txt       the collections and their versions
collections/          their Galaxy tarballs (community.general's dependency included)
node.txt              the Node version
node/                 node-<version>-linux-x64.tar.xz, checked against nodejs.org
SHA256SUMS            every file above
install.sh            in the job: full (the checks) or git (the git checks)
refresh.sh            on a workstation WITH internet: download again, rewrite SHA256SUMS
```

## Change a version / Changer une version

1. Edit `requirements.txt`, `collections.txt` or `node.txt` (and `requirements-git.txt` for dulwich or merge3).
2. On a workstation that has internet access: `bash ci/offline/refresh.sh`.
3. `git status ci/offline`, then commit `wheels/`, `collections/`, `node/`, `SHA256SUMS` and the lists together. A job whose files do not match `SHA256SUMS` stops before installing anything.

1. Modifier `requirements.txt`, `collections.txt` ou `node.txt` (et `requirements-git.txt` pour dulwich ou merge3).
2. Sur un poste qui a accès à internet : `bash ci/offline/refresh.sh`.
3. `git status ci/offline`, puis commiter ensemble `wheels/`, `collections/`, `node/`, `SHA256SUMS` et les listes. Un job dont les fichiers ne correspondent pas à `SHA256SUMS` s'arrête avant d'installer quoi que ce soit.

Changing `CI_BASE_IMAGE` to another Python than 3.11 means new wheels: set `--python-version` and `--abi` in `refresh.sh` to match. / Changer `CI_BASE_IMAGE` pour un autre Python que 3.11 impose de nouvelles wheels : aligner `--python-version` et `--abi` dans `refresh.sh`.

## The base image on the runner / L'image de base sur le runner

The jobs ask `pull_policy: if-not-present`: Docker uses the image the runner already has and pulls nothing. The runner must allow that policy — in its `config.toml`, `[runners.docker]` `pull_policy = ["if-not-present"]` (or `allowed_pull_policies` including it). A runner that has never had `python:3.11-slim` needs it once, from a local registry (set `CI_BASE_IMAGE` to it) or loaded from an archive (`docker load -i python-3.11-slim.tar`, the archive made with `docker save` where the image exists).

Les jobs demandent `pull_policy: if-not-present` : Docker utilise l'image que le runner a déjà et ne tire rien. Le runner doit autoriser cette politique — dans son `config.toml`, `[runners.docker]` `pull_policy = ["if-not-present"]` (ou `allowed_pull_policies` qui l'inclut). Un runner qui n'a jamais eu `python:3.11-slim` en a besoin une fois, depuis un registre local (y faire pointer `CI_BASE_IMAGE`) ou chargée depuis une archive (`docker load -i python-3.11-slim.tar`, archive faite par `docker save` là où l'image existe).

### Docker Swarm

The runner runs as a Swarm service; its `docker` executor starts the job containers on the daemon of the node the runner's container is on, and Swarm may move that container to another node. So the base image must be on **every node that can host the runner** — or in a registry inside the swarm, which every node reaches without internet:

```
# once, on a node that has the image (or that had internet once)
docker save python:3.11-slim -o python-3.11-slim.tar
# on each node of the swarm
docker load -i python-3.11-slim.tar

# or: a registry service in the swarm, the image pushed into it once
docker service create --name registry --publish 5000:5000 registry:2
docker tag python:3.11-slim 127.0.0.1:5000/python:3.11-slim && docker push 127.0.0.1:5000/python:3.11-slim
# then CI_BASE_IMAGE = <registry address>:5000/python:3.11-slim (CI/CD variable)
```

Pinning the runner service to one node (`docker service update --constraint-add node.hostname==<node> <runner service>`) is the other way: then that node alone needs the image.

Le runner tourne comme service Swarm ; son exécuteur `docker` lance les conteneurs des jobs sur le démon du nœud où se trouve le conteneur du runner, et Swarm peut déplacer ce conteneur. L'image de base doit donc être sur **chaque nœud qui peut héberger le runner** — ou dans un registre interne au swarm, joignable par tous les nœuds sans internet (commandes ci-dessus). Contraindre le service du runner à un seul nœud est l'autre solution : seul ce nœud a alors besoin de l'image.

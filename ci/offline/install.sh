#!/bin/sh
# The CI toolchain, installed in the job's container from this directory only.
# No network: pip reads wheels/ (--no-index), ansible-galaxy reads the
# tarballs of collections/ (--offline), Node is unpacked from node/.
#
#   sh ci/offline/install.sh full   ansible-core, ansible-lint, yamllint,
#                                   the collections, Node - the checks job
#   sh ci/offline/install.sh git    dulwich and merge3 only - the git checks
#
# Every file is checked against SHA256SUMS first: what runs is what was
# committed. Runs in python:3.12-slim (Linux x86_64); it installs as root,
# which is what the job's container is.

set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
what="${1:-full}"

echo "== offline toolchain ($what), from $HERE"

# --- integrity -----------------------------------------------------------
(cd "$HERE" && sha256sum --quiet -c SHA256SUMS) \
    || { echo "FAIL: ci/offline does not match SHA256SUMS - run ci/offline/refresh.sh, commit both"; exit 1; }
echo "   ok    $(wc -l < "$HERE/SHA256SUMS") files match SHA256SUMS"

export PIP_NO_INDEX=1 PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_ROOT_USER_ACTION=ignore

case "$what" in
    git)
        python3 -m pip install --quiet --no-index --find-links "$HERE/wheels" -r "$HERE/requirements-git.txt"
        echo "   ok    dulwich and merge3"
        ;;
    full)
        python3 -m pip install --quiet --no-index --find-links "$HERE/wheels" -r "$HERE/requirements.txt"
        echo "   ok    $(ansible --version | head -1), $(ansible-lint --version 2>/dev/null | head -1), $(yamllint --version)"

        # Outside the checkout: ANSIBLE_COLLECTIONS_PATH names
        # /usr/share/ansible/collections after $CI_PROJECT_DIR, so the
        # collection of this repository comes first.
        ansible-galaxy collection install --offline --no-deps --force \
            -p /usr/share/ansible/collections "$HERE"/collections/*.tar.gz > /dev/null
        echo "   ok    collections: $(ansible-galaxy collection list -p /usr/share/ansible/collections 2>/dev/null \
            | awk '/^[a-z_]+\.[a-z_0-9]+ /{printf "%s %s  ", $1, $2}')"

        # Node, for the portal tests. python3 unpacks it: tar -J needs
        # xz-utils, which the slim image may not carry.
        python3 - "$HERE"/node/node-*-linux-x64.tar.xz <<'PY'
import os, sys, tarfile
dest = "/opt/node"
with tarfile.open(sys.argv[1], "r:xz") as t:
    top = t.getmembers()[0].name.split("/")[0]
    t.extractall("/opt", filter="tar")
if os.path.lexists(dest):
    os.remove(dest)
os.symlink("/opt/" + top, dest)
PY
        echo "   ok    node $(/opt/node/bin/node --version) in /opt/node/bin"
        ;;
    *)
        echo "usage: sh ci/offline/install.sh full|git"; exit 2 ;;
esac

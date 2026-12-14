#!/usr/bin/env bash
# Refresh ci/offline - the ONLY step that needs internet access, and it is
# not a CI job: run it on a workstation that has access, check the diff,
# commit. The pipeline never downloads anything.
#
#   bash ci/offline/refresh.sh
#
# Reads the versions from requirements.txt, collections.txt and node.txt,
# resolves the wheels for CPython 3.11 on Linux x86_64 (the python:3.11-slim
# the jobs run in, whatever the workstation is), replaces wheels/,
# collections/ and node/, verifies Node against nodejs.org's SHASUMS256.txt
# and writes SHA256SUMS. Needs python3 (with pip), curl, and uv (installed
# with pip if absent): pip evaluates markers such as platform_system for the
# workstation - on Windows, ansible-lint then resolves to an old release - uv
# resolves for the target platform.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$HERE"
GALAXY="https://galaxy.ansible.com/api/v3/plugin/ansible/content/published/collections/index"

say() { printf '\n== %s\n' "$*"; }

say "wheels (requirements.txt)"
rm -rf wheels.new && mkdir wheels.new
python3 -m uv --version > /dev/null 2>&1 || python3 -m pip install --quiet --user uv
python3 -m uv pip compile --quiet --python-platform x86_64-manylinux_2_28 \
    --python-version 3.11 --only-binary :all: --no-header requirements.txt -o wheels.new/lock.txt
python3 -m pip download --quiet --dest wheels.new --only-binary=:all: --no-deps \
    --platform manylinux_2_17_x86_64 --platform manylinux2014_x86_64 \
    --platform manylinux_2_28_x86_64 --platform linux_x86_64 \
    --python-version 3.11 --implementation cp --abi cp311 --abi abi3 --abi none \
    -r wheels.new/lock.txt
rm wheels.new/lock.txt
rm -rf wheels && mv wheels.new wheels
ls wheels | wc -l

say "collections (collections.txt)"
rm -rf collections.new && mkdir collections.new
grep -v '^\s*#' collections.txt | while read -r fqcn version; do
    [ -n "$fqcn" ] || continue
    ns="${fqcn%%.*}"; name="${fqcn#*.}"
    url="$(curl -fsS "$GALAXY/$ns/$name/versions/$version/" \
           | python3 -c 'import sys,json;print(json.load(sys.stdin)["download_url"])')"
    curl -fsSL -o "collections.new/$ns-$name-$version.tar.gz" "$url"
    echo "   $fqcn $version"
done
rm -rf collections && mv collections.new collections

say "node (node.txt)"
nv="$(awk '/^node /{print $2}' node.txt)"
rm -rf node.new && mkdir node.new
curl -fsSL -o "node.new/node-$nv-linux-x64.tar.xz" "https://nodejs.org/dist/$nv/node-$nv-linux-x64.tar.xz"
curl -fsSL -o node.new/SHASUMS256.txt "https://nodejs.org/dist/$nv/SHASUMS256.txt"
(cd node.new && grep " node-$nv-linux-x64.tar.xz\$" SHASUMS256.txt | sha256sum -c -) \
    || { echo "FAIL: node-$nv does not match nodejs.org's checksum"; exit 1; }
rm node.new/SHASUMS256.txt
rm -rf node && mv node.new node

say "SHA256SUMS"
find wheels collections node -type f | LC_ALL=C sort | xargs sha256sum > SHA256SUMS
wc -l < SHA256SUMS
echo
echo "Done. Check 'git status ci/offline', then commit wheels/, collections/, node/ and SHA256SUMS together."

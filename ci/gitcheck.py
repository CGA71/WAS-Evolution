#!/usr/bin/env python3
"""The git checks of the pipeline, with no git binary: dulwich and merge3,
pure Python, installed from ci/offline (sh ci/offline/install.sh git).

    python3 ci/gitcheck.py tag        a version tag
    python3 ci/gitcheck.py merge      a branch merging into its target
    python3 ci/gitcheck.py retrofit   the default branch into every other one

tag       CI_COMMIT_TAG is vX.Y.Z; galaxy.yml says X.Y.Z (ci/release.sh writes
          both); the tagged commit is on the default branch - a tag on an
          unmerged branch is code nobody reviewed; and it is above every
          other vX.Y.Z tag of the repository.

merge     In a merge request pipeline: the source branch merged into the
          target, computed here, in memory. In a branch pipeline: the branch
          into the default branch. Fails on a conflict (the files named) and
          on two histories with no common commit, which no merge request can
          merge.

retrofit  On the default branch: the default branch merged into every other
          branch of the repository, each one computed in memory. A branch is
          up to date, can fast-forward, merges cleanly - or the job fails
          naming the branch and its conflicting files. RETROFIT_SKIP, a
          regular expression, leaves branches out (e.g. ^archive/).

Nothing is pushed and the checkout is not changed: the merges are computed on
the objects, the result is a report. The only network access is the GitLab
server the job's checkout came from (CI_REPOSITORY_URL, with the job token),
to read the branches and tags. Exit code: 0 valid, 1 not valid, 2 misuse.
"""

import os
import re
import sys

from dulwich.client import get_transport_and_path
from dulwich.graph import can_fast_forward, find_merge_base
from dulwich.merge import three_way_merge
from dulwich.repo import Repo

GALAXY = "ansible_collections/wasevo/websphere/galaxy.yml"
VERSION_TAG = re.compile(r"^v(\d+)\.(\d+)\.(\d+)$")


def env(name, default=None):
    value = os.environ.get(name, default)
    if value is None:
        sys.exit("%s is not set - this runs in a GitLab pipeline" % name)
    return value


def say(status, text):
    print("   %-6s %s" % (status, text), flush=True)


class Remote:
    """The project's repository on GitLab, read with the job's credentials,
    fetched into the job's checkout - objects only, no ref is written."""

    def __init__(self, repo, url):
        self.repo = repo
        self.client, self.path = get_transport_and_path(url)
        result = self.client.get_refs(self.path)
        refs = getattr(result, "refs", result)
        self.refs = {k.decode(): v for k, v in refs.items() if not k.endswith(b"^{}")}
        self._fetched = set()

    def branches(self):
        return {k[len("refs/heads/"):]: v for k, v in self.refs.items() if k.startswith("refs/heads/")}

    def tags(self):
        return {k[len("refs/tags/"):]: v for k, v in self.refs.items() if k.startswith("refs/tags/")}

    def fetch(self, *shas):
        wanted = [s for s in shas if s not in self._fetched and s not in self.repo.object_store]
        if wanted:
            def determine_wants(refs, depth=None):
                return wanted
            self.client.fetch(self.path, self.repo, determine_wants=determine_wants)
        self._fetched.update(shas)


def commit_of(repo, sha):
    """A tag object or a commit: the commit."""
    obj = repo[sha]
    while obj.type_name == b"tag":
        obj = repo[obj.object[1]]
    return obj


def merge_report(repo, ours, theirs):
    """theirs merged into ours: (status, detail). status is one of
    up-to-date, fast-forward, clean, conflict, unrelated."""
    o, t = commit_of(repo, ours), commit_of(repo, theirs)
    if o.id == t.id or can_fast_forward(repo, t.id, o.id):
        return "up-to-date", "already contains it"
    if can_fast_forward(repo, o.id, t.id):
        return "fast-forward", "behind it only - a fast-forward"
    bases = find_merge_base(repo, [o.id, t.id])
    if not bases:
        return "unrelated", "no common commit - the two histories cannot be merged"
    _, conflicts = three_way_merge(repo.object_store, repo[bases[0]], o, t)
    if conflicts:
        names = sorted(c.decode("utf-8", "replace") for c in conflicts)
        return "conflict", "%d conflicting file(s): %s" % (len(names), ", ".join(names))
    return "clean", "merges with no conflict (base %s)" % bases[0].decode()[:8]


def check_tag(repo, remote):
    tag = env("CI_COMMIT_TAG")
    default = env("CI_DEFAULT_BRANCH")
    ok = True
    m = VERSION_TAG.match(tag)
    if not m:
        say("FAIL", "the tag %s is not vX.Y.Z" % tag)
        return False
    say("ok", "%s is vX.Y.Z" % tag)

    declared = ""
    with open(os.path.join(repo.path, GALAXY), encoding="utf-8") as f:
        for line in f:
            if line.startswith("version:"):
                declared = line.split(":", 1)[1].strip().strip("\"'")
    if "v" + declared == tag:
        say("ok", "galaxy.yml says %s" % declared)
    else:
        say("FAIL", "galaxy.yml says %s, the tag says %s - use ci/release.sh" % (declared, tag))
        ok = False

    branches = remote.branches()
    if default not in branches:
        say("FAIL", "no branch %s on the server" % default)
        return False
    tagged = env("CI_COMMIT_SHA").encode()
    remote.fetch(branches[default], tagged)
    if can_fast_forward(repo, tagged, branches[default]):
        say("ok", "%s is a commit of %s" % (tag, default))
    else:
        say("FAIL", "%s is not on %s - tag a merged commit" % (tag, default))
        ok = False

    mine = tuple(int(x) for x in m.groups())
    higher = [t for t in remote.tags() if t != tag and VERSION_TAG.match(t)
              and tuple(int(x) for x in VERSION_TAG.match(t).groups()) >= mine]
    if higher:
        say("FAIL", "%s is not above every version: %s" % (tag, ", ".join(sorted(higher))))
        ok = False
    else:
        say("ok", "%s is the highest version" % tag)
    return ok


def check_merge(repo, remote):
    target = os.environ.get("CI_MERGE_REQUEST_TARGET_BRANCH_NAME") or env("CI_DEFAULT_BRANCH")
    source = os.environ.get("CI_MERGE_REQUEST_SOURCE_BRANCH_NAME") or env("CI_COMMIT_BRANCH")
    source_sha = env("CI_COMMIT_SHA").encode()
    branches = remote.branches()
    if target not in branches:
        say("FAIL", "no target branch %s on the server" % target)
        return False
    if source == target:
        say("ok", "%s is the target itself - nothing to merge" % source)
        return True
    remote.fetch(branches[target], source_sha)
    status, detail = merge_report(repo, branches[target], source_sha)
    good = status in ("up-to-date", "fast-forward", "clean")
    if status == "up-to-date":
        detail = "already merged"
    elif status == "fast-forward":
        detail = "the target fast-forwards to it"
    say("ok" if good else "FAIL", "%s into %s: %s" % (source, target, detail))
    return good


def check_retrofit(repo, remote):
    default = env("CI_DEFAULT_BRANCH")
    skip = os.environ.get("RETROFIT_SKIP", "")
    branches = remote.branches()
    if default not in branches:
        say("FAIL", "no branch %s on the server" % default)
        return False
    head = branches[default]
    others = sorted(b for b in branches if b != default and not (skip and re.search(skip, b)))
    if not others:
        say("ok", "no other branch")
        return True
    remote.fetch(head, *[branches[b] for b in others])
    bad = []
    for b in others:
        status, detail = merge_report(repo, branches[b], head)
        good = status in ("up-to-date", "fast-forward", "clean")
        say("ok" if good else "FAIL", "%s -> %s: %s" % (default, b, detail))
        if not good:
            bad.append(b)
    if skip:
        say("--", "left out by RETROFIT_SKIP (%s): %s" % (
            skip, ", ".join(sorted(b for b in branches if b != default and re.search(skip, b))) or "none"))
    if bad:
        print("\n%s cannot be retrofitted into: %s" % (default, ", ".join(bad)))
    return not bad


def main(argv):
    if len(argv) != 2 or argv[1] not in ("tag", "merge", "retrofit"):
        print(__doc__)
        return 2
    repo = Repo(env("CI_PROJECT_DIR", os.getcwd()))
    try:
        remote = Remote(repo, env("CI_REPOSITORY_URL"))
    except Exception as e:  # the transport's own errors, whatever their class
        say("FAIL", "cannot read the branches and tags from GitLab: %s" % e)
        return 1
    print("== git check: %s" % argv[1])
    ok = {"tag": check_tag, "merge": check_merge, "retrofit": check_retrofit}[argv[1]](repo, remote)
    print("\nvalid" if ok else "\nNOT VALID")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))

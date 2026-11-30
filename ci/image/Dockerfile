# The CI image: everything the pipeline used to download at the start of
# every job, downloaded once, here.
#
#   pip        ansible-core, ansible-lint, yamllint, PyYAML
#   apt        git (release-version), openssh-client (the ServeurAIX jobs)
#   galaxy     collections/requirements.yml, outside the checkout:
#              /usr/share/ansible/collections, which ANSIBLE_COLLECTIONS_PATH
#              in .gitlab-ci.yml names after $CI_PROJECT_DIR
#
# Built by the ci-image job (kaniko) and pushed to the project's registry as
# $CI_IMAGE. The only job that reaches the internet; the others start from
# this image and fetch nothing. Change this file or requirements.yml: bump
# CI_IMAGE_TAG in .gitlab-ci.yml in the same commit.
FROM python:3.12-slim

# Extra ansible-galaxy options, e.g. --ignore-certs behind a TLS-intercepting
# proxy (the ci-image job passes CI_IMAGE_GALAXY_OPTS).
ARG GALAXY_OPTS=""

RUN apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends git openssh-client \
 && rm -rf /var/lib/apt/lists/*

RUN pip install --quiet --no-cache-dir ansible-core ansible-lint yamllint pyyaml

COPY collections/requirements.yml /tmp/requirements.yml
RUN ansible-galaxy collection install $GALAXY_OPTS -r /tmp/requirements.yml \
      -p /usr/share/ansible/collections \
 && rm /tmp/requirements.yml \
 && ansible-galaxy collection list -p /usr/share/ansible/collections

# The CI toolchain as a local image: the same Ubuntu the GitHub runner uses
# (ubuntu:latest tracks it; no pinning) and the same packages
# (packages.txt, which .github/workflows/ci.yml installs too).
#
# Build (needs the network; refresh it to pick up a newer Ubuntu):
#   docker build -t ccfe-ci docker/ci
# Run the gate in it, offline:
#   ./scripts/ci-local
# BASE can name another Ubuntu to compare toolchains:
#   docker build --build-arg BASE=ubuntu:24.04 -t ccfe-ci:24.04 docker/ci
ARG BASE=ubuntu:latest
FROM ${BASE}

COPY packages.txt /tmp/packages.txt
RUN apt-get update \
 && xargs -a /tmp/packages.txt apt-get install -y --no-install-recommends \
 && rm -rf /var/lib/apt/lists/* /tmp/packages.txt

# Run as an unprivileged user with the caller's uid (created at start-up by
# ci-run), so the restricted-mode and root-refusal tests behave as on CI and
# files written into the work tree belong to the caller.
COPY ci-run /usr/local/bin/ci-run
ENTRYPOINT ["/usr/local/bin/ci-run"]

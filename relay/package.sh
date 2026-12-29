#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p dist
# Build from an allowlist so local overrides, .env and credentials stay local.
COPYFILE_DISABLE=1 tar -czf dist/bridgey-relay.tar.gz -C .. \
    relay/README.md relay/.dockerignore relay/Dockerfile relay/compose.yaml \
    relay/setup.sh relay/go.mod relay/go.sum relay/main.go relay/server.go \
    relay/server_test.go LICENSE
printf '%s\n' "relay/dist/bridgey-relay.tar.gz"

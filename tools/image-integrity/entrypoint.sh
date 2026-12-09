#!/bin/sh
# Image entrypoint: verify the container's files, then run the command. Compose files that replace the
# entrypoint must run `/opt/tmtools-integrity/integrity.sh verify` themselves.
set -eu
/opt/tmtools-integrity/integrity.sh verify
exec "$@"

#!/bin/sh
# Runs from /docker-entrypoint.d/ before nginx starts (the nginx image entrypoint aborts if a hook fails).
exec /opt/tmtools-integrity/integrity.sh verify

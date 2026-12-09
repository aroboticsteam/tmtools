# TMTools backend image.
#
# Base image note: the plan's §15 example pins `python:3.12-slim`. Verified
# against `backend/requirements.txt`'s actual pins (fastapi==0.115.6,
# sqlalchemy[asyncio]==2.0.36, pydantic==2.10.4, numpy>=1.26,<2.3, etc.) —
# all ship manylinux wheels for 3.12, so the plan's pin is used as-is (no
# newer interpreter is required, and 3.12 has broader wheel availability
# than 3.13 for some transitive deps at time of writing).
#
# Wave 4a's `frontend/` has since landed (React/Vite SPA), so this is now a
# multi-stage build: an earlier `node:20-slim` stage runs
# `npm ci && npm run build` in `frontend/`, and its build output (a static
# `dist/`) is copied into the backend stage at `backend/static/frontend/`,
# which `backend/main.py` mounts and serves — same origin as the API, per
# a reverse proxy fronting a single service/port for both.
FROM node:20-slim AS frontend-builder

WORKDIR /app/frontend

COPY frontend/package.json frontend/package-lock.json ./
RUN npm ci

COPY frontend/ ./
RUN npm run build

# `frontend` image target: just the built SPA behind nginx (non-root, port
# 8080), for deployments that serve the frontend separately from the API.
# Build with `docker build --target frontend .`
FROM nginxinc/nginx-unprivileged:1.27-alpine AS frontend
COPY frontend/nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=frontend-builder /app/frontend/dist /usr/share/nginx/html

# Integrity check (tools/image-integrity/): record a SHA-256 of everything nginx serves or runs, and verify it
# from a /docker-entrypoint.d/ hook, which the nginx entrypoint aborts on if it fails, so a container whose files
# were changed after the build does not start.
USER root
COPY tools/image-integrity/integrity.sh /opt/tmtools-integrity/integrity.sh
COPY tools/image-integrity/nginx-hook.sh /docker-entrypoint.d/05-tmtools-integrity.sh
RUN chmod 0755 /opt/tmtools-integrity/integrity.sh /docker-entrypoint.d/05-tmtools-integrity.sh \
    && /opt/tmtools-integrity/integrity.sh generate /opt/tmtools-integrity \
        /usr/share/nginx/html /etc/nginx /docker-entrypoint.sh /docker-entrypoint.d /usr/sbin/nginx /opt/tmtools-integrity/integrity.sh \
    && chmod -R a-w /opt/tmtools-integrity
USER 101
EXPOSE 8080

# `backend` image target (also the default — it is the last stage): the API
# with the built SPA bundled in and served from the same origin.
FROM python:3.12-slim AS backend

# ffmpeg: required by backend/modules/media/processor.py's green-screen
# keying pipeline. libvpx-dev: WebM/VP9 encoding support for the same
# pipeline.
RUN apt-get update \
    && apt-get install -y --no-install-recommends ffmpeg libvpx-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY backend/requirements.txt backend/requirements.txt
RUN pip install --no-cache-dir -r backend/requirements.txt

COPY backend/ backend/
COPY alembic/ alembic/
COPY alembic.ini ./

# Built SPA static assets, served by backend/main.py at the same origin
# (see `_FRONTEND_DIST` there). Absent entirely in a backend-only dev
# checkout — main.py no-ops the mount/fallback route when this directory
# doesn't exist, so this COPY is the only place the two are wired together.
COPY --from=frontend-builder /app/frontend/dist backend/static/frontend/

# Integrity check (tools/image-integrity/): precompile so no bytecode is written at run time, record a SHA-256 of
# every file the container runs (the app, the Python install and its packages) and run the check before the
# process starts. `ENTRYPOINT` does it for plain `docker run`; a Compose file that replaces the entrypoint must
# run `/opt/tmtools-integrity/integrity.sh verify` itself. See source-of-truth.md.
ENV PYTHONDONTWRITEBYTECODE=1
COPY tools/image-integrity/integrity.sh tools/image-integrity/entrypoint.sh /opt/tmtools-integrity/
RUN chmod 0755 /opt/tmtools-integrity/*.sh \
    && python -m compileall -q /app/backend /app/alembic \
    && /opt/tmtools-integrity/integrity.sh generate /opt/tmtools-integrity \
        /app /usr/local /opt/tmtools-integrity/integrity.sh /opt/tmtools-integrity/entrypoint.sh \
    && chmod -R a-w /opt/tmtools-integrity

# Drop root after all install/copy steps are done. The app only talks to
# Postgres/Redis/S3 over the network and writes media temp files via
# Python's tempfile module (defaults to world-writable /tmp), so no extra
# writable dirs are needed. UID/GID 1000 is the conventional non-root id.
# /app stays owned by root and read-only to this user: a compromised process cannot rewrite the code.
RUN groupadd --system --gid 1000 tmtools && useradd --system --uid 1000 --gid tmtools --no-create-home tmtools
USER tmtools

# Exactly 1 worker per pod — multiple workers
# would each independently run their own LeaderElection/TimerManager/
# AutomationEngine/Loader instance inside the SAME container, causing duplicate
# `tmtools:events` publishers and dual-command integration conflicts. HA is
# achieved via multiple replicas, each with
# its own single-worker process contending for the one Redis leader lock.
EXPOSE 8000
ENTRYPOINT ["/opt/tmtools-integrity/entrypoint.sh"]
CMD ["uvicorn", "backend.main:app", "--host", "0.0.0.0", "--port", "8000", "--workers", "1"]

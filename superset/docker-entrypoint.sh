#!/bin/bash
set -euo pipefail

superset db upgrade

superset fab create-admin \
    --username "${SUPERSET_ADMIN_USERNAME:-admin}" \
    --firstname "${SUPERSET_ADMIN_FIRSTNAME:-Admin}" \
    --lastname "${SUPERSET_ADMIN_LASTNAME:-User}" \
    --email "${SUPERSET_ADMIN_EMAIL:-admin@local}" \
    --password "${SUPERSET_ADMIN_PASSWORD:-admin}" || true

superset init

exec gunicorn \
    --bind 0.0.0.0:8088 \
    "superset.app:create_app()"

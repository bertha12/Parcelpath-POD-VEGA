#!/usr/bin/env bash

# ==========================================================
# PARCELPATH MINI CAPSTONE
# AUTOMATED APPLICATION DEPLOYMENT SCRIPT
#
# Purpose:
# Deploy ParcelPath application releases to AWS EC2.
#
# Usage:
# sudo /usr/local/sbin/deploy-parcelpath
#
# Expected archive:
# /home/ubuntu/parcelpath.tar.gz
# ==========================================================

set -Eeuo pipefail

# ----------------------------------------------------------
# 1. GLOBAL CONFIGURATION
# ----------------------------------------------------------

APP_NAME="parcelpath"
APP_USER="parcelpath"
APP_GROUP="parcelpath"

APP_HOME="/opt/parcelpath"

RELEASES_DIR="${APP_HOME}/releases"
CURRENT_LINK="${APP_HOME}/current"

ENV_FILE="/etc/parcelpath/parcelpath.env"

DEPLOY_USER="${DEPLOY_USER:-ubuntu}"

ARCHIVE="/home/${DEPLOY_USER}/parcelpath.tar.gz"

SERVICE_NAME="parcelpath"

HEALTH_URL="http://127.0.0.1/api/health"

RELEASE_ID="$(date -u +%Y%m%d%H%M%S)-$$"

NEW_RELEASE="${RELEASES_DIR}/${RELEASE_ID}"

PREVIOUS_RELEASE=""

SWITCHED=0

# ----------------------------------------------------------
# 2. LOGGING FUNCTIONS
# ----------------------------------------------------------

log() {
    echo
    echo "=================================================="
    echo "[DEPLOY] $1"
    echo "=================================================="
}

success() {
    echo "[SUCCESS] $1"
}

error() {
    echo "[ERROR] $1" >&2
    exit 1
}

# ----------------------------------------------------------
# 3. VERIFY ROOT PRIVILEGES
# ----------------------------------------------------------

if [[ "$EUID" -ne 0 ]]; then
    error "Run deployment using sudo."
fi

# ----------------------------------------------------------
# 4. PREVENT CONCURRENT DEPLOYMENTS
# ----------------------------------------------------------

exec 9>/run/lock/parcelpath-deploy.lock

if ! flock -n 9; then
    error "Another ParcelPath deployment is running."
fi

# ----------------------------------------------------------
# 5. VERIFY PREREQUISITES
# ----------------------------------------------------------

log "Checking deployment prerequisites"

if [[ ! -f "$ARCHIVE" || -L "$ARCHIVE" ]]; then
    error "Application archive missing or invalid: $ARCHIVE"
fi

if [[ ! -f "$ENV_FILE" ]]; then
    error "Application environment file not found."
fi

if ! id "$APP_USER" >/dev/null 2>&1; then
    error "ParcelPath application user does not exist."
fi

command -v node >/dev/null 2>&1 ||
    error "Node.js is not installed."

command -v npm >/dev/null 2>&1 ||
    error "npm is not installed."

command -v tar >/dev/null 2>&1 ||
    error "tar is not installed."

command -v curl >/dev/null 2>&1 ||
    error "curl is not installed."

command -v flock >/dev/null 2>&1 ||
    error "flock is not installed."

NODE_MAJOR="$(node -p 'process.versions.node.split(".")[0]')"

if [[ "$NODE_MAJOR" != "26" ]]; then
    error "Node.js 26 is required."
fi

success "Deployment prerequisites verified"

# ----------------------------------------------------------
# 6. IDENTIFY PREVIOUS RELEASE
# ----------------------------------------------------------

log "Identifying previous application release"

if [[ -L "$CURRENT_LINK" ]]; then

    PREVIOUS_RELEASE="$(readlink -f "$CURRENT_LINK")"

    echo "Previous release: $PREVIOUS_RELEASE"

else

    echo "This is the first application deployment."

fi

# ----------------------------------------------------------
# 7. CREATE NEW RELEASE DIRECTORY
# ----------------------------------------------------------

log "Creating new release directory"

mkdir -p "$RELEASES_DIR"

mkdir "$NEW_RELEASE"

# ----------------------------------------------------------
# 8. EXTRACT APPLICATION ARCHIVE
# ----------------------------------------------------------

log "Extracting ParcelPath application"

tar -xzf "$ARCHIVE" \
    -C "$NEW_RELEASE" \
    --no-same-owner \
    --no-same-permissions

# ----------------------------------------------------------
# 9. VERIFY APPLICATION STRUCTURE
# ----------------------------------------------------------

log "Verifying application files"

REQUIRED_FILES=(
    "backend/package.json"
    "backend/package-lock.json"
    "backend/src/server.js"
    "backend/scripts/migrate.js"
    "backend/scripts/seed.js"
    "frontend/package.json"
    "frontend/package-lock.json"
)

for file in "${REQUIRED_FILES[@]}"; do

    if [[ ! -f "${NEW_RELEASE}/${file}" ]]; then
        error "Required file missing: $file"
    fi

done

success "Application structure verified"

# ----------------------------------------------------------
# 10. CONFIGURE RELEASE OWNERSHIP
# ----------------------------------------------------------

log "Configuring release ownership"

chown -R \
    "$APP_USER:$APP_GROUP" \
    "$NEW_RELEASE"

# ----------------------------------------------------------
# 11. INSTALL BACKEND DEPENDENCIES
# ----------------------------------------------------------

log "Installing backend production dependencies"

cd "${NEW_RELEASE}/backend"

runuser -u "$APP_USER" -- \
    npm ci --omit=dev

success "Backend dependencies installed"

# ----------------------------------------------------------
# 12. INSTALL FRONTEND DEPENDENCIES
# ----------------------------------------------------------

log "Installing frontend dependencies"

cd "${NEW_RELEASE}/frontend"

runuser -u "$APP_USER" -- \
    npm ci

success "Frontend dependencies installed"

# ----------------------------------------------------------
# 13. BUILD REACT FRONTEND
# ----------------------------------------------------------

log "Building React frontend"

runuser -u "$APP_USER" -- \
    npm run build

# ----------------------------------------------------------
# 14. VERIFY FRONTEND BUILD
# ----------------------------------------------------------

log "Verifying frontend build"

if [[ ! -f "${NEW_RELEASE}/frontend/dist/index.html" ]]; then
    error "Frontend build failed: index.html not found."
fi

success "Frontend build verified"

# ----------------------------------------------------------
# 15. RUN DATABASE MIGRATIONS
# ----------------------------------------------------------

log "Running database migrations"

cd "$NEW_RELEASE"

runuser -u "$APP_USER" -- \
    node \
    --env-file="$ENV_FILE" \
    backend/scripts/migrate.js

success "Database migrations completed"

# ----------------------------------------------------------
# 16. SEED DATABASE
# ----------------------------------------------------------

log "Seeding ParcelPath database"

runuser -u "$APP_USER" -- \
    node \
    --env-file="$ENV_FILE" \
    backend/scripts/seed.js

success "Database seeding completed"

# ----------------------------------------------------------
# 17. CONFIGURE ROLLBACK HANDLER
# ----------------------------------------------------------

rollback() {

    echo
    echo "[WARNING] Deployment verification failed."

    if [[ "$SWITCHED" -eq 1 ]]; then

        if [[ -n "$PREVIOUS_RELEASE" &&
              -d "$PREVIOUS_RELEASE" ]]; then

            echo "Restoring previous application release."

            ln -sfn \
                "$PREVIOUS_RELEASE" \
                "${CURRENT_LINK}.rollback"

            mv -Tf \
                "${CURRENT_LINK}.rollback" \
                "$CURRENT_LINK"

            systemctl restart "$SERVICE_NAME" || true

            echo "Previous application release restored."

        else

            echo "No previous release available."

            systemctl stop "$SERVICE_NAME" || true

        fi

    fi

}

trap rollback ERR

# ----------------------------------------------------------
# 18. SWITCH TO NEW RELEASE
# ----------------------------------------------------------

log "Activating new application release"

ln -sfn \
    "$NEW_RELEASE" \
    "${CURRENT_LINK}.new"

mv -Tf \
    "${CURRENT_LINK}.new" \
    "$CURRENT_LINK"

SWITCHED=1

success "New release activated"

# ----------------------------------------------------------
# 19. RESTART APPLICATION
# ----------------------------------------------------------

log "Restarting ParcelPath backend"

systemctl restart "$SERVICE_NAME"

systemctl is-active --quiet "$SERVICE_NAME"

success "Backend service restarted"

# ----------------------------------------------------------
# 20. VERIFY NGINX
# ----------------------------------------------------------

log "Checking nginx configuration"

nginx -t

systemctl is-active --quiet nginx

success "nginx is running"

# ----------------------------------------------------------
# 21. VERIFY APPLICATION HEALTH
# ----------------------------------------------------------

log "Checking application health endpoint"

HEALTH_OK=0

for attempt in {1..10}; do

    echo "Health check attempt $attempt of 10"

    if RESPONSE="$(curl -fsS --max-time 10 "$HEALTH_URL")"; then

        if printf '%s' "$RESPONSE" |
            python3 -c '
import json
import sys

try:
    data = json.load(sys.stdin)
    valid = (
        data.get("status") == "ok"
        and data.get("database") == "ok"
    )
except (ValueError, AttributeError):
    valid = False

sys.exit(0 if valid else 1)
'; then

            HEALTH_OK=1
            break

        fi

    fi

    sleep 3

done

if [[ "$HEALTH_OK" -ne 1 ]]; then

    echo "[ERROR] Application health verification failed." >&2

    false

fi

success "Application health verification passed"

# ----------------------------------------------------------
# 22. DISABLE ROLLBACK HANDLER
# ----------------------------------------------------------

trap - ERR

# ----------------------------------------------------------
# 23. REMOVE UPLOADED ARCHIVE
# ----------------------------------------------------------

log "Removing deployment archive"

rm -f "$ARCHIVE"

# ----------------------------------------------------------
# 24. DISPLAY DEPLOYMENT SUMMARY
# ----------------------------------------------------------

echo
echo "=================================================="
echo " PARCELPATH DEPLOYMENT SUCCESSFUL"
echo "=================================================="

echo "Application       : ParcelPath"
echo "Release ID        : $RELEASE_ID"
echo "Release directory : $NEW_RELEASE"
echo "Active application: $CURRENT_LINK"
echo "Backend service   : $SERVICE_NAME"
echo "Health status     : OK"

echo
echo "Deployment completed successfully."
echo "=================================================="

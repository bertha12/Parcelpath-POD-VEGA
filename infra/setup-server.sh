#!/usr/bin/env bash

# ==========================================================
# PARCELPATH MINI CAPSTONE
# AUTOMATED SERVER SETUP SCRIPT
#
# Operating System : Ubuntu 24.04 LTS
# Node.js          : Version 26
# PostgreSQL       : Version 16
# Redis            : Version 7
# Web Server       : nginx
#
# Purpose:
# Automate installation and configuration of the
# infrastructure required to run ParcelPath.
#
# Usage:
# sudo bash infra/setup-server.sh
# ==========================================================

set -Eeuo pipefail

# ----------------------------------------------------------
# 1. GLOBAL CONFIGURATION
# ----------------------------------------------------------

APP_NAME="parcelpath"
APP_USER="parcelpath"
APP_GROUP="parcelpath"

APP_HOME="/opt/parcelpath"
APP_DIR="/opt/parcelpath/current"
RELEASES_DIR="/opt/parcelpath/releases"

CONFIG_DIR="/etc/parcelpath"
ENV_FILE="${CONFIG_DIR}/parcelpath.env"

DB_NAME="parcelpath"
DB_USER="parcelpath"

SERVICE_FILE="/etc/systemd/system/parcelpath.service"

NGINX_AVAILABLE="/etc/nginx/sites-available/parcelpath"
NGINX_ENABLED="/etc/nginx/sites-enabled/parcelpath"

DEPLOY_SCRIPT="/usr/local/sbin/deploy-parcelpath"

DEPLOY_USER="${DEPLOY_USER:-ubuntu}"

SCRIPT_DIR="$(
    cd "$(dirname "${BASH_SOURCE[0]}")" &&
    pwd
)"

# ----------------------------------------------------------
# 2. LOGGING FUNCTIONS
# ----------------------------------------------------------

log() {
    echo
    echo "=================================================="
    echo "[INFO] $1"
    echo "=================================================="
}

success() {
    echo "[SUCCESS] $1"
}

error() {
    echo "[ERROR] $1" >&2
    exit 1
}

trap 'echo "[ERROR] Setup failed at line $LINENO" >&2' ERR

# ----------------------------------------------------------
# 3. VERIFY ROOT PRIVILEGES
# ----------------------------------------------------------

if [[ "$EUID" -ne 0 ]]; then
    error "Run this script using sudo."
fi

log "Starting ParcelPath automated server setup"

# ----------------------------------------------------------
# 4. VERIFY OPERATING SYSTEM
# ----------------------------------------------------------

if [[ ! -f /etc/os-release ]]; then
    error "Cannot identify operating system."
fi

source /etc/os-release

if [[ "$ID" != "ubuntu" || "$VERSION_ID" != "24.04" ]]; then
    error "This script requires Ubuntu 24.04 LTS."
fi

success "Ubuntu 24.04 verified"

# ----------------------------------------------------------
# 5. UPDATE PACKAGE INDEX
# ----------------------------------------------------------

log "Updating Ubuntu package index"

export DEBIAN_FRONTEND=noninteractive

apt-get update

# ----------------------------------------------------------
# 6. INSTALL SYSTEM DEPENDENCIES
# ----------------------------------------------------------

log "Installing system dependencies"

apt-get install -y \
    curl \
    git \
    unzip \
    tar \
    openssl \
    ca-certificates \
    gnupg \
    python3 \
    jq \
    build-essential \
    postgresql-16 \
    postgresql-client-16 \
    redis-server \
    nginx

success "System dependencies installed"

# ----------------------------------------------------------
# 7. INSTALL NODE.JS 26
# ----------------------------------------------------------

log "Checking Node.js version"

NODE_MAJOR=""

if command -v node >/dev/null 2>&1; then
    NODE_MAJOR="$(node -p 'process.versions.node.split(".")[0]')"
fi

if [[ "$NODE_MAJOR" != "26" ]]; then

    log "Installing Node.js 26"

    curl -fsSL \
        https://deb.nodesource.com/setup_26.x \
        -o /tmp/nodesource_setup.sh

    # Review this third-party installer before first use.
    bash /tmp/nodesource_setup.sh

    apt-get install -y nodejs
fi

NODE_MAJOR="$(node -p 'process.versions.node.split(".")[0]')"

if [[ "$NODE_MAJOR" != "26" ]]; then
    error "Node.js 26 installation failed."
fi

command -v npm >/dev/null 2>&1 ||
    error "npm is not installed."

success "Node.js $(node --version) installed"

# ----------------------------------------------------------
# 8. VERIFY POSTGRESQL AND REDIS VERSIONS
# ----------------------------------------------------------

log "Verifying PostgreSQL and Redis"

PG_MAJOR="$(psql --version | awk '{print $3}' | cut -d. -f1)"

if [[ "$PG_MAJOR" != "16" ]]; then
    error "PostgreSQL 16 is required."
fi

REDIS_MAJOR="$(
    redis-server --version |
    sed -n 's/.*v=\([0-9]*\).*/\1/p'
)"

if [[ "$REDIS_MAJOR" != "7" ]]; then
    error "Redis 7 is required."
fi

success "PostgreSQL 16 and Redis 7 verified"

# ----------------------------------------------------------
# 9. CREATE APPLICATION USER
# ----------------------------------------------------------

log "Configuring application user"

if ! id "$APP_USER" >/dev/null 2>&1; then

    useradd \
        --system \
        --create-home \
        --home-dir "$APP_HOME" \
        --shell /usr/sbin/nologin \
        "$APP_USER"

    success "Application user created"

else
    success "Application user already exists"
fi

# ----------------------------------------------------------
# 10. CREATE APPLICATION DIRECTORIES
# ----------------------------------------------------------

log "Creating application directories"

mkdir -p "$RELEASES_DIR"
mkdir -p "$CONFIG_DIR"

chown root:root "$APP_HOME"
chmod 755 "$APP_HOME"

chown root:root "$RELEASES_DIR"
chmod 755 "$RELEASES_DIR"

chown root:"$APP_GROUP" "$CONFIG_DIR"
chmod 750 "$CONFIG_DIR"

success "Application directories configured"

# ----------------------------------------------------------
# 11. START DATABASE AND CACHE SERVICES
# ----------------------------------------------------------

log "Starting PostgreSQL, Redis and nginx"

systemctl enable --now postgresql
systemctl enable --now redis-server
systemctl enable --now nginx

# ----------------------------------------------------------
# 12. CONFIGURE POSTGRESQL LOCAL ACCESS
# ----------------------------------------------------------

log "Restricting PostgreSQL to localhost"

PG_CONFIG="/etc/postgresql/16/main/postgresql.conf"

if [[ ! -f "$PG_CONFIG" ]]; then
    error "PostgreSQL configuration file not found."
fi

sed -i \
    -E "s/^[#[:space:]]*listen_addresses[[:space:]]*=.*/listen_addresses = 'localhost'/" \
    "$PG_CONFIG"

systemctl restart postgresql

# ----------------------------------------------------------
# 13. GENERATE OR PRESERVE APPLICATION CREDENTIALS
# ----------------------------------------------------------

log "Configuring application credentials"

if [[ ! -f "$ENV_FILE" ]]; then

    DB_PASSWORD="$(openssl rand -hex 24)"
    STAFF_API_KEY="$(openssl rand -hex 24)"

    umask 077

    cat > "$ENV_FILE" <<EOF
NODE_ENV=production
HOST=127.0.0.1
PORT=3000

DATABASE_URL=postgres://parcelpath:${DB_PASSWORD}@127.0.0.1:5432/parcelpath

REDIS_URL=redis://127.0.0.1:6379/0

CACHE_TTL_SECONDS=300
CORS_ORIGIN=
RATE_LIMIT_MAX=10
TRUST_PROXY=1

STAFF_API_KEY=${STAFF_API_KEY}
EOF

    success "New application credentials generated"

else

    success "Existing environment file preserved"

fi

chown root:"$APP_GROUP" "$ENV_FILE"
chmod 640 "$ENV_FILE"

# ----------------------------------------------------------
# 14. READ EXISTING DATABASE PASSWORD
# ----------------------------------------------------------

DATABASE_URL_LINE="$(
    grep '^DATABASE_URL=' "$ENV_FILE" || true
)"

if [[ "$DATABASE_URL_LINE" =~ ^DATABASE_URL=postgres://parcelpath:([0-9a-f]+)@127\.0\.0\.1:5432/parcelpath$ ]]; then

    DB_PASSWORD="${BASH_REMATCH[1]}"

else

    error "DATABASE_URL is missing or uses an unexpected format."

fi

# ----------------------------------------------------------
# 15. CREATE POSTGRESQL USER
# ----------------------------------------------------------

log "Configuring PostgreSQL application role"

ROLE_EXISTS="$(
    runuser -u postgres -- \
        psql -tAc \
        "SELECT 1 FROM pg_roles WHERE rolname = '${DB_USER}';"
)"

if [[ "$ROLE_EXISTS" != "1" ]]; then

    runuser -u postgres -- \
        psql -v ON_ERROR_STOP=1 \
        -c "CREATE ROLE ${DB_USER} LOGIN;"

fi

# Password is provided through a protected SQL input stream.
# The password is generated as hexadecimal characters.

printf "ALTER ROLE %s PASSWORD '%s';\n" \
    "$DB_USER" "$DB_PASSWORD" |
    runuser -u postgres -- \
        psql -v ON_ERROR_STOP=1 >/dev/null

success "PostgreSQL role configured"

# ----------------------------------------------------------
# 16. CREATE APPLICATION DATABASE
# ----------------------------------------------------------

log "Configuring application database"

DATABASE_EXISTS="$(
    runuser -u postgres -- \
        psql -tAc \
        "SELECT 1 FROM pg_database WHERE datname = '${DB_NAME}';"
)"

if [[ "$DATABASE_EXISTS" != "1" ]]; then

    runuser -u postgres -- \
        createdb \
        -O "$DB_USER" \
        "$DB_NAME"

    success "Application database created"

else

    success "Application database already exists"

fi

# ----------------------------------------------------------
# 17. VERIFY DATABASE AUTHENTICATION
# ----------------------------------------------------------

log "Testing database connection"

PGPASSWORD="$DB_PASSWORD" \
    psql \
    -h 127.0.0.1 \
    -U "$DB_USER" \
    -d "$DB_NAME" \
    -tAc "SELECT 1;" |
    grep -qx "1"

unset DB_PASSWORD

success "Database connection verified"

# ----------------------------------------------------------
# 18. CONFIGURE REDIS
# ----------------------------------------------------------

log "Restricting Redis to localhost"

REDIS_CONFIG="/etc/redis/redis.conf"

sed -i \
    -E 's/^[#[:space:]]*bind[[:space:]].*/bind 127.0.0.1 -::1/' \
    "$REDIS_CONFIG"

sed -i \
    -E 's/^[#[:space:]]*protected-mode[[:space:]].*/protected-mode yes/' \
    "$REDIS_CONFIG"

systemctl restart redis-server

REDIS_RESPONSE="$(redis-cli ping)"

if [[ "$REDIS_RESPONSE" != "PONG" ]]; then
    error "Redis health verification failed."
fi

success "Redis configured successfully"

# ----------------------------------------------------------
# 19. CREATE SYSTEMD SERVICE
# ----------------------------------------------------------

log "Creating ParcelPath systemd service"

cat > "$SERVICE_FILE" <<'EOF'
[Unit]
Description=ParcelPath Node.js API
After=network.target postgresql.service redis-server.service
Wants=postgresql.service redis-server.service

[Service]
Type=simple

User=parcelpath
Group=parcelpath

WorkingDirectory=/opt/parcelpath/current/backend

EnvironmentFile=/etc/parcelpath/parcelpath.env

ExecStart=/usr/bin/node src/server.js

Restart=always
RestartSec=5

NoNewPrivileges=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload

systemctl enable parcelpath

success "ParcelPath systemd service configured"

# The application service is not started here.
# It will be started by the deployment script.

# ----------------------------------------------------------
# 20. CONFIGURE NGINX
# ----------------------------------------------------------

log "Configuring nginx"

cat > "$NGINX_AVAILABLE" <<'EOF'
server {
    listen 80;

    server_name _;

    root /opt/parcelpath/current/frontend/dist;

    index index.html;

    location /api/ {

        proxy_pass http://127.0.0.1:3000;

        proxy_http_version 1.1;

        proxy_set_header Host $host;

        proxy_set_header X-Real-IP $remote_addr;

        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;

        proxy_set_header X-Forwarded-Proto $scheme;
    }

    location / {

        try_files $uri $uri/ /index.html;

    }
}
EOF

ln -sfn \
    "$NGINX_AVAILABLE" \
    "$NGINX_ENABLED"

rm -f /etc/nginx/sites-enabled/default

nginx -t

systemctl reload nginx

success "nginx configured successfully"

# ----------------------------------------------------------
# 21. INSTALL DEPLOYMENT SCRIPT
# ----------------------------------------------------------

log "Installing deployment script"

SOURCE_DEPLOY_SCRIPT="${SCRIPT_DIR}/deploy.sh"

if [[ ! -f "$SOURCE_DEPLOY_SCRIPT" ]]; then
    error "deploy.sh must exist beside setup-server.sh."
fi

install \
    -o root \
    -g root \
    -m 750 \
    "$SOURCE_DEPLOY_SCRIPT" \
    "$DEPLOY_SCRIPT"

success "Deployment script installed"

# ----------------------------------------------------------
# 22. CONFIGURE RESTRICTED DEPLOYMENT PERMISSION
# ----------------------------------------------------------

log "Configuring deployment permissions"

if ! id "$DEPLOY_USER" >/dev/null 2>&1; then
    error "Deployment user does not exist: $DEPLOY_USER"
fi

SUDOERS_FILE="/etc/sudoers.d/parcelpath-deploy"

printf '%s ALL=(root) NOPASSWD: %s\n' \
    "$DEPLOY_USER" \
    "$DEPLOY_SCRIPT" > "$SUDOERS_FILE"

chown root:root "$SUDOERS_FILE"
chmod 440 "$SUDOERS_FILE"

visudo -cf "$SUDOERS_FILE"

success "Restricted deployment permission configured"

# ----------------------------------------------------------
# 23. VERIFY REQUIRED SERVICES
# ----------------------------------------------------------

log "Verifying infrastructure services"

systemctl is-active --quiet postgresql ||
    error "PostgreSQL is not running."

systemctl is-active --quiet redis-server ||
    error "Redis is not running."

systemctl is-active --quiet nginx ||
    error "nginx is not running."

# ----------------------------------------------------------
# 24. VERIFY LOCAL LISTENING PORTS
# ----------------------------------------------------------

log "Checking listening ports"

ss -tlnp | grep -E ':80|:5432|:6379' || true

# ----------------------------------------------------------
# 25. DISPLAY SUMMARY
# ----------------------------------------------------------

echo
echo "=================================================="
echo " PARCELPATH SERVER SETUP COMPLETED"
echo "=================================================="

echo "Operating System : Ubuntu 24.04"
echo "Node.js          : $(node --version)"
echo "PostgreSQL       : $(psql --version)"
echo "Redis            : $(redis-server --version)"
echo "nginx            : Installed"
echo
echo "Application user : $APP_USER"
echo "Database         : $DB_NAME"
echo "Environment file : $ENV_FILE"
echo "Deployment script: $DEPLOY_SCRIPT"
echo
echo "Next step:"
echo "Deploy the ParcelPath application using deploy.sh"
echo
echo "=================================================="

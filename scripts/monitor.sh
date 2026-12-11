#!/usr/bin/env bash

# ==========================================================
# PARCELPATH-POD-VEGA
# SERVER MONITORING SCRIPT
#
# Contributor: Kingsley Irechukwu
# Role: Monitoring and Automation Engineer
# Initial script provided by Bertha (Team Lead).
# Adapted and tested by Kingsley Irechukwu.
#
# Checks:
# 1. Disk usage
# 2. Memory usage
# 3. nginx
# 4. PostgreSQL
# 5. Redis
# 6. ParcelPath backend
# 7. API health
#
# Exit codes:
# 0 = Healthy
# 1 = One or more problems detected
# ==========================================================

set -uo pipefail

# ----------------------------------------------------------
# CONFIGURATION
# ----------------------------------------------------------

LOG_FILE="${LOG_FILE:-/var/log/parcelpath-monitor.log}"
DISK_THRESHOLD=85
MEMORY_THRESHOLD=85
HEALTH_URL="http://127.0.0.1/api/health"
FAILED=0

# ----------------------------------------------------------
# LOGGING
# ----------------------------------------------------------

log_result() {
    local check_name="$1"
    local status="$2"
    local message="$3"
    local timestamp

    timestamp="$(date '+%Y-%m-%d %H:%M:%S')"

    local output
    output="$timestamp | $check_name | $status | $message"

    echo "$output"

    if ! printf '%s\n' "$output" >> "$LOG_FILE"; then
        echo "ERROR: Cannot write monitoring log" >&2
        FAILED=1
    fi
}

# ----------------------------------------------------------
# CHECK DISK USAGE
# ----------------------------------------------------------

check_disk() {
    local usage

    usage="$(
        df -P / |
        awk 'NR==2 {
            gsub("%", "", $5)
            print $5
        }'
    )"

    if [[ ! "$usage" =~ ^[0-9]+$ ]]; then
        log_result \
            "DISK" \
            "PROBLEM" \
            "Unable to determine disk usage"
        FAILED=1
        return
    fi

    if (( usage >= DISK_THRESHOLD )); then
        log_result \
            "DISK" \
            "PROBLEM" \
            "${usage}% used"
        FAILED=1
    else
        log_result \
            "DISK" \
            "OK" \
            "${usage}% used"
    fi
}

# ----------------------------------------------------------
# CHECK MEMORY USAGE
# ----------------------------------------------------------

check_memory() {
    local usage

    usage="$(
        free |
        awk '/^Mem:/ {
            if ($2 > 0) {
                printf "%.0f", ($2-$7)/$2*100
            }
        }'
    )"

    if [[ ! "$usage" =~ ^[0-9]+$ ]]; then
        log_result \
            "MEMORY" \
            "PROBLEM" \
            "Unable to determine memory usage"
        FAILED=1
        return
    fi

    if (( usage >= MEMORY_THRESHOLD )); then
        log_result \
            "MEMORY" \
            "PROBLEM" \
            "${usage}% used"
        FAILED=1
    else
        log_result \
            "MEMORY" \
            "OK" \
            "${usage}% used"
    fi
}

# ----------------------------------------------------------
# CHECK SYSTEMD SERVICES
# ----------------------------------------------------------

check_service() {
    local service_name="$1"

    if systemctl is-active --quiet "$service_name"; then
        log_result \
            "$service_name" \
            "OK" \
            "Service running"
    else
        log_result \
            "$service_name" \
            "PROBLEM" \
            "Service not running"
        FAILED=1
    fi
}

# ----------------------------------------------------------
# CHECK APPLICATION HEALTH
# ----------------------------------------------------------

check_health() {
    local response

    if ! response="$(
        curl \
            --fail \
            --silent \
            --show-error \
            --max-time 10 \
            "$HEALTH_URL"
    )"; then
        log_result \
            "API_HEALTH" \
            "PROBLEM" \
            "Health endpoint unreachable"
        FAILED=1
        return
    fi

    if printf '%s' "$response" |
        python3 -c '
import json
import sys

try:
    data = json.load(sys.stdin)
    healthy = (
        data.get("status") == "ok"
        and data.get("database") == "ok"
    )
except (ValueError, AttributeError):
    healthy = False

sys.exit(0 if healthy else 1)
'; then
        log_result \
            "API_HEALTH" \
            "OK" \
            "Application and database healthy"
    else
        log_result \
            "API_HEALTH" \
            "PROBLEM" \
            "Application returned unhealthy response"
        FAILED=1
    fi
}

# ----------------------------------------------------------
# MAIN FUNCTION
# ----------------------------------------------------------

main() {
    echo
    echo "=============================================="
    echo " PARCELPATH SERVER MONITORING"
    echo "=============================================="
    echo "Server: $(hostname)"
    echo "Date: $(date '+%Y-%m-%d %H:%M:%S')"
    echo

    check_disk
    check_memory
    check_service nginx
    check_service postgresql
    check_service redis-server
    check_service parcelpath
    check_health

    echo
    echo "=============================================="

    if (( FAILED == 0 )); then
        echo "OVERALL STATUS: HEALTHY"
        echo "=============================================="
        exit 0
    else
        echo "OVERALL STATUS: PROBLEM"
        echo "=============================================="
        exit 1
    fi
}

main

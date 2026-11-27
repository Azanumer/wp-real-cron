#!/usr/bin/env bash
# setup-real-cron.sh — replace WordPress's visitor-triggered pseudo-cron with a real system cron.
#
# Why: WP-Cron only fires when somebody visits the site, so scheduled posts, backups and
# plugin jobs run late (or never) on low-traffic sites — and every page load pays for a
# wp-cron.php spawn check. A system cron hitting wp-cron.php on a fixed schedule fixes both.
#
# Usage:
#   sudo ./setup-real-cron.sh --path /var/www/example.com --url https://example.com [--interval 5] [--user www-data]
#   sudo ./setup-real-cron.sh --path /var/www/example.com --remove
#   ./setup-real-cron.sh --path /var/www/example.com --url https://example.com --dry-run
#
# What it does:
#   1. Adds define( 'DISABLE_WP_CRON', true ); to wp-config.php (timestamped backup first).
#   2. Installs a cron job for the web user: every N minutes, a flock-guarded curl to wp-cron.php.
#   3. Fires wp-cron.php once immediately and reports the HTTP status.
#   --remove reverses both steps. --dry-run prints every change without touching anything.
set -euo pipefail

PATH_ARG=""
URL_ARG=""
INTERVAL="5"
CRON_USER="www-data"
DRY_RUN=0
REMOVE=0

usage() {
    sed -n '2,20p' "$0" | sed 's/^# //; s/^#//'
    exit "${1:-0}"
}

log()  { printf '[wp-real-cron] %s\n' "$*"; }
warn() { printf '[wp-real-cron] WARNING: %s\n' "$*" >&2; }

# --- Parse arguments ---------------------------------------------------------
while [ $# -gt 0 ]; do
    case "$1" in
        --path)     PATH_ARG="${2:-}"; shift 2 ;;
        --url)      URL_ARG="${2:-}"; shift 2 ;;
        --interval) INTERVAL="${2:-}"; shift 2 ;;
        --user)     CRON_USER="${2:-}"; shift 2 ;;
        --dry-run)  DRY_RUN=1; shift ;;
        --remove)   REMOVE=1; shift ;;
        -h|--help)  usage 0 ;;
        *)          warn "unknown argument: $1"; usage 1 ;;
    esac
done

[ -n "$PATH_ARG" ] || { warn "--path is required (WordPress root, e.g. /var/www/example.com)"; usage 1; }
[ -d "$PATH_ARG" ] || { warn "path does not exist: $PATH_ARG"; exit 1; }
[ -f "$PATH_ARG/wp-cron.php" ] || { warn "not a WordPress root (no wp-cron.php): $PATH_ARG"; exit 1; }
[ -f "$PATH_ARG/wp-config.php" ] || { warn "wp-config.php not found in: $PATH_ARG"; exit 1; }

case "$INTERVAL" in
    ''|*[!0-9]*) warn "--interval must be a whole number of minutes (1-60)"; exit 1 ;;
esac
if [ "$INTERVAL" -lt 1 ] || [ "$INTERVAL" -gt 60 ]; then
    warn "--interval must be between 1 and 60 minutes"; exit 1
fi

# Lock file name is derived from the site path so several sites never collide.
# (basename via command substitution already strips the trailing newline, so tr
# cannot turn it into a stray trailing underscore.)
SITE_SLUG="$(basename "$PATH_ARG")"
SITE_SLUG="${SITE_SLUG//[^A-Za-z0-9_-]/_}"
LOCK_FILE="/tmp/wp-cron-${SITE_SLUG}.lock"
MARKER="# wp-real-cron: ${SITE_SLUG}"

# --- Resolve the site URL ----------------------------------------------------
if [ -z "$URL_ARG" ] && [ "$REMOVE" -eq 0 ]; then
    if command -v wp >/dev/null 2>&1; then
        URL_ARG="$(wp option get siteurl --path="$PATH_ARG" --skip-plugins --skip-themes 2>/dev/null || true)"
        [ -n "$URL_ARG" ] && log "site URL detected via wp-cli: $URL_ARG"
    fi
    [ -n "$URL_ARG" ] || { warn "--url is required (or install wp-cli so it can be detected)"; exit 1; }
fi
URL_ARG="${URL_ARG%/}"  # Strip a trailing slash.

CRON_LINE="*/${INTERVAL} * * * * flock -n ${LOCK_FILE} curl -fsS -o /dev/null \"${URL_ARG}/wp-cron.php?doing_wp_cron\" >/dev/null 2>&1"

run() {  # run CMD... — prints instead of executing in dry-run mode.
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '[dry-run] %s\n' "$*"
    else
        "$@"
    fi
}

# --- Remove mode -------------------------------------------------------------
if [ "$REMOVE" -eq 1 ]; then
    if grep -q "DISABLE_WP_CRON" "$PATH_ARG/wp-config.php"; then
        log "removing DISABLE_WP_CRON from wp-config.php"
        run sed -i "/DISABLE_WP_CRON/d" "$PATH_ARG/wp-config.php"
    else
        log "DISABLE_WP_CRON not present in wp-config.php — nothing to remove"
    fi
    if [ "$DRY_RUN" -eq 0 ] && id "$CRON_USER" >/dev/null 2>&1; then
        if crontab -u "$CRON_USER" -l 2>/dev/null | grep -q "wp-cron.php?doing_wp_cron"; then
            log "removing wp-cron.php job from $CRON_USER crontab"
            ( crontab -u "$CRON_USER" -l 2>/dev/null | grep -v "wp-cron.php?doing_wp_cron" | grep -v "^${MARKER}$" ) | crontab -u "$CRON_USER" -
        else
            log "no wp-cron.php job in $CRON_USER crontab — nothing to remove"
        fi
    elif [ "$DRY_RUN" -eq 1 ]; then
        printf '[dry-run] remove cron lines matching wp-cron.php?doing_wp_cron from %s crontab\n' "$CRON_USER"
    else
        warn "user does not exist: $CRON_USER — cron job left in place"
    fi
    log "done — WP-Cron is back to visitor-triggered mode"
    exit 0
fi

# --- Step 1: disable WP-Cron in wp-config.php --------------------------------
if grep -q "DISABLE_WP_CRON" "$PATH_ARG/wp-config.php"; then
    log "DISABLE_WP_CRON already set in wp-config.php — skipping"
else
    BACKUP="$PATH_ARG/wp-config.php.bak.$(date +%Y%m%d%H%M%S)"
    log "backing up wp-config.php to $BACKUP"
    run cp "$PATH_ARG/wp-config.php" "$BACKUP"
    log "adding define( 'DISABLE_WP_CRON', true ); before \"That's all, stop editing!\""
    run sed -i "/That's all, stop editing!/i define( 'DISABLE_WP_CRON', true );" "$PATH_ARG/wp-config.php"
    if [ "$DRY_RUN" -eq 0 ]; then
        grep -q "DISABLE_WP_CRON" "$PATH_ARG/wp-config.php" || { warn "failed to write DISABLE_WP_CRON — restore from $BACKUP"; exit 1; }
    fi
fi

# --- Step 2: install the cron job --------------------------------------------
id "$CRON_USER" >/dev/null 2>&1 || { warn "user does not exist: $CRON_USER (use --user to pick the web user)"; exit 1; }
if [ "$DRY_RUN" -eq 1 ]; then
    printf '[dry-run] install into %s crontab:\n  %s\n  %s\n' "$CRON_USER" "$MARKER" "$CRON_LINE"
else
    if crontab -u "$CRON_USER" -l 2>/dev/null | grep -q "wp-cron.php?doing_wp_cron"; then
        log "a wp-cron.php job already exists for $CRON_USER — replacing it"
        ( crontab -u "$CRON_USER" -l 2>/dev/null | grep -v "wp-cron.php?doing_wp_cron" | grep -v "^${MARKER}$"; printf '%s\n%s\n' "$MARKER" "$CRON_LINE" ) | crontab -u "$CRON_USER" -
    else
        ( crontab -u "$CRON_USER" -l 2>/dev/null || true; printf '%s\n%s\n' "$MARKER" "$CRON_LINE" ) | crontab -u "$CRON_USER" -
    fi
    log "cron job installed for $CRON_USER (every ${INTERVAL} min, flock-guarded)"
fi

# --- Step 3: verify wp-cron.php answers ---------------------------------------
log "firing wp-cron.php once to verify it answers..."
if [ "$DRY_RUN" -eq 1 ]; then
    printf '[dry-run] curl -fsS -o /dev/null -w "%%{http_code}" "%s/wp-cron.php?doing_wp_cron"\n' "$URL_ARG"
else
    HTTP_CODE="$(curl -s -o /dev/null -w '%{http_code}' "${URL_ARG}/wp-cron.php?doing_wp_cron" || echo "000")"
    if [ "$HTTP_CODE" = "200" ]; then
        log "verified: wp-cron.php returned HTTP 200"
    else
        warn "wp-cron.php returned HTTP ${HTTP_CODE} — check the site URL and that the site is reachable from this server"
    fi
fi

log "done. Scheduled jobs now run every ${INTERVAL} minute(s) via system cron, not on visitor page loads."

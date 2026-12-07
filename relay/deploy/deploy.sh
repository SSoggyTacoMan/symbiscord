#!/bin/bash
# Deploys one commit of main to the relay. Installed once on the server as
# ~/symbiscord/deploy.sh and run ONLY through the deploy key's forced command
# (see relay/deploy/README.md): GitHub Actions can ask for "deploy <sha>", nothing else.
#
# What it does: fetch the public repo, check the commit is on main, copy relay/ over the
# running copy (keeping .env, the database, the token, the venv and the media cache),
# reinstall dependencies if pyproject.toml changed, restart `symbiscord`, and check
# /health. If the relay doesn't come back, the previous code is put back and restarted.
set -euo pipefail

BASE="$HOME/symbiscord"
LIVE="$BASE/relay"
SRC="$BASE/src"                      # a plain clone of the public repo, used only here
PREV="$BASE/relay-prev"              # the code before this deploy, for the rollback
REPO="https://github.com/SSoggyTacoMan/symbiscord.git"
UNIT="symbiscord"
# Runtime files that live next to the code and must survive a deploy.
KEEP=(--exclude .venv --exclude .env --exclude 'relay.db*' --exclude '*.token'
      --exclude media-cache --exclude .pytest_cache --exclude symrelay.egg-info)

log() { echo "$(date -u +%FT%TZ) $*" | tee -a "$BASE/deploy.log" >&2; }

# The forced command passes what the client asked for in SSH_ORIGINAL_COMMAND.
# Accept exactly "deploy <40-hex sha>"; anything else is refused.
req="${SSH_ORIGINAL_COMMAND:-${1:-} ${2:-}}"
if [[ ! "$req" =~ ^deploy\ ([0-9a-f]{40})$ ]]; then
    log "refused: not 'deploy <sha>'"
    exit 2
fi
SHA="${BASH_REMATCH[1]}"

exec 9>"$BASE/deploy.lock"
flock -w 600 9 || { log "another deploy is still running"; exit 3; }

if [ ! -d "$SRC/.git" ]; then
    git clone -q --no-checkout "$REPO" "$SRC"
fi
git -C "$SRC" fetch -q origin main
if ! git -C "$SRC" merge-base --is-ancestor "$SHA" origin/main; then
    log "refused: $SHA is not on main"
    exit 4
fi

NEW="$(mktemp -d)"
trap 'rm -rf "$NEW"' EXIT
git -C "$SRC" archive "$SHA" relay | tar -x -C "$NEW"

health() {
    local port
    port="$(grep -E '^RELAY_PORT=' "$LIVE/.env" | tail -1 | cut -d= -f2 | tr -dc 0-9)"
    for _ in $(seq 1 20); do
        if curl -fsS -m 3 "http://127.0.0.1:${port:-8787}/health" >/dev/null 2>&1; then return 0; fi
        sleep 2
    done
    return 1
}

deps_changed=0
cmp -s "$NEW/relay/pyproject.toml" "$LIVE/pyproject.toml" || deps_changed=1

log "deploying $SHA (dependencies changed: $deps_changed)"
rsync -a --delete "${KEEP[@]}" "$LIVE/" "$PREV/"
rsync -a --delete "${KEEP[@]}" "$NEW/relay/" "$LIVE/"
if [ "$deps_changed" = 1 ]; then
    (cd "$LIVE" && .venv/bin/pip install -q -e .)
fi

sudo -n systemctl restart "$UNIT"
if health; then
    log "deployed $SHA"
    exit 0
fi

log "relay didn't come back after $SHA: rolling back"
rsync -a --delete "${KEEP[@]}" "$PREV/" "$LIVE/"
if [ "$deps_changed" = 1 ]; then
    (cd "$LIVE" && .venv/bin/pip install -q -e .)
fi
sudo -n systemctl restart "$UNIT"
if health; then
    log "rolled back"
else
    log "rollback didn't come back either: check 'journalctl -u $UNIT'"
fi
exit 5

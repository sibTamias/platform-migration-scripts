#!/usr/bin/env bash
set -euo pipefail

# state_backup_full.sh
# Export/import dashmate docker volumes for a Dash node:
#   core        - Dash Core L1 data volume (*_core_data) -- LARGE (tens of GB)
#   abci        - Drive ABCI state volume (*_drive_abci_data)
#   tenderdash  - Tenderdash consensus DBs (blockstore/state/evidence/tx_index)
#   full        - all of the above (core + abci + tenderdash)
#
# Builds on state_backup.sh, adding the Core (L1) component and a `full` mode.

DASHMATE_BIN=${DASHMATE_BIN:-dashmate}
BUSYBOX_IMG=${BUSYBOX_IMG:-busybox:1.36}

CORE_VOLUME_SUFFIX=${CORE_VOLUME_SUFFIX:-core_data}
ABCI_VOLUME_SUFFIX=${ABCI_VOLUME_SUFFIX:-drive_abci_data}
TENDERDASH_VOLUME_SUFFIX=${TENDERDASH_VOLUME_SUFFIX:-drive_tenderdash}

usage() {
  cat >&2 <<'EOF'
usage: state_backup_full.sh export|import --component core|abci|tenderdash|full [archive|prefix] [config]

  Components:
    core        Dash Core L1 data volume (*_core_data) -- LARGE, tens of GB
    abci        Drive ABCI state volume (*_drive_abci_data)
    tenderdash  Tenderdash consensus DBs (blockstore/state/evidence/tx_index)
    full        all of the above (core + abci + tenderdash)

  export [archive] [config]   # for `full`, [archive] is treated as a PREFIX
  import <archive> [config]   # for `full`, <archive> is the PREFIX used at export

  Examples:
    state_backup_full.sh export --component core
    state_backup_full.sh export --component full ~/backup/node1
    state_backup_full.sh import ~/backup/node1 --component full

  IMPORTANT: stop the node first (`dashmate stop`) for a consistent snapshot,
  especially for `core` / `full`. A core archive may contain wallet.dat — do
  NOT import core onto a different node whose wallet/keys must be preserved.
EOF
  exit 1
}

timestamp() { date +%Y%m%dT%H%M%S; }
log() { echo "[state_backup_full] $*" >&2; }
die() { echo "[state_backup_full] ERROR: $*" >&2; exit 1; }

resolve_config() {
  local cfg=${1:-}
  if [ -n "$cfg" ]; then echo "$cfg"; return; fi
  # `dashmate config default` (no args) cannot print the default on dashmate 3.x
  # (it only SETS it), so read it straight from config.json.
  local cfgfile="${HOME}/.dashmate/config.json"
  if [ -f "$cfgfile" ]; then
    local def
    def=$(grep -o '"defaultConfigName"[[:space:]]*:[[:space:]]*"[^"]*"' "$cfgfile" | head -1 | sed 's/.*"\([^"]*\)"[[:space:]]*$/\1/')
    if [ -n "$def" ] && [ "$def" != "null" ]; then echo "$def"; return; fi
  fi
  echo "mainnet"
}

resolve_project() {
  local cfg=$1 project
  project=$(${DASHMATE_BIN} config envs --config "$cfg" | awk -F= '$1=="COMPOSE_PROJECT_NAME"{print $2}')
  [ -n "$project" ] || {
    echo "Could not resolve COMPOSE_PROJECT_NAME for config '$cfg'" >&2
    exit 1
  }
  echo "$project"
}

# Abort if the volume is missing or empty, to never produce a bogus empty archive.
require_nonempty_volume() {
  local volume=$1
  docker volume inspect "$volume" >/dev/null 2>&1 || {
    echo "Docker volume '$volume' not found - config likely resolved wrong; aborting" >&2
    exit 1
  }
  local entry
  entry=$(docker run --rm -v "${volume}:/data:ro" "$BUSYBOX_IMG" sh -c 'ls -A /data 2>/dev/null | head -1')
  [ -n "$entry" ] || {
    echo "Docker volume '$volume' is empty - aborting to avoid an empty archive" >&2
    exit 1
  }
}

warn_if_running() {
  local project=$1
  if docker ps --format '{{.Names}}' 2>/dev/null | grep -Eq "^${project}.*(core|drive_abci|drive_tenderdash)"; then
    echo "WARNING: node containers are running. For a consistent snapshot run 'dashmate stop' first." >&2
  fi
}

# Run a tar-producing docker command, tolerating tar's non-fatal warning (rc=1,
# e.g. "file changed as we read it"); only rc>=2 is a real failure. Without this,
# `set -e` aborts a `full` export after the first component (e.g. core).
run_tar_tolerant() {
  local what=$1; shift
  local rc=0
  "$@" || rc=$?
  if [ "$rc" -ge 2 ]; then
    die "tar failed for $what (rc=$rc)"
  elif [ "$rc" -eq 1 ]; then
    log "tar warning (rc=1) for $what — files may have changed during read; archive kept"
  fi
}

# --- whole-volume export/import (core, abci) ---
export_volume_full() {
  local volume=$1 archive=$2
  require_nonempty_volume "$volume"
  local dir file
  dir=$(dirname "$archive"); file=$(basename "$archive")
  mkdir -p "$dir"
  run_tar_tolerant "volume '$volume'" \
    docker run --rm -v "${volume}:/data:ro" -v "$dir:/out" "$BUSYBOX_IMG" \
    sh -c "cd /data && tar cz --numeric-owner -f /out/$file ."
}

import_volume_full() {
  local volume=$1 archive=$2
  [ -f "$archive" ] || { echo "archive not found: $archive" >&2; exit 1; }
  local dir file
  dir=$(dirname "$archive"); file=$(basename "$archive")
  docker volume inspect "$volume" >/dev/null 2>&1 || docker volume create "$volume" >/dev/null
  # wipe everything including dotfiles (core volume holds .dashcore etc.)
  docker run --rm -v "${volume}:/data" "$BUSYBOX_IMG" \
    sh -c 'cd /data && for e in * .[!.]* ..?*; do [ -e "$e" ] && rm -rf "$e"; done; true'
  docker run --rm -v "${volume}:/data" -v "$dir:/in:ro" "$BUSYBOX_IMG" \
    sh -c "cd /data && tar xzp -f /in/$file"
}

# --- tenderdash: selective DBs only (keeps node-local cs.wal / priv_validator_state) ---
tenderdash_export() {
  local volume=$1 archive=$2
  require_nonempty_volume "$volume"
  local dir file
  dir=$(dirname "$archive"); file=$(basename "$archive")
  mkdir -p "$dir"
  run_tar_tolerant "tenderdash volume '$volume'" \
    docker run --rm -v "${volume}:/tenderdash:ro" -v "$dir:/out" "$BUSYBOX_IMG" sh -c \
    "cd /tenderdash; for f in data/blockstore.db data/evidence.db data/state.db data/tx_index.db; do [ -e \"\$f\" ] || { echo \"missing \$f\" >&2; exit 2; }; done; tar cz --numeric-owner -f /out/$file data/blockstore.db data/evidence.db data/state.db data/tx_index.db"
}

tenderdash_import() {
  local volume=$1 archive=$2
  [ -f "$archive" ] || { echo "archive not found: $archive" >&2; exit 1; }
  local dir file
  dir=$(dirname "$archive"); file=$(basename "$archive")
  docker volume inspect "$volume" >/dev/null 2>&1 || docker volume create "$volume" >/dev/null
  docker run --rm -v "${volume}:/tenderdash" "$BUSYBOX_IMG" \
    sh -c 'set -e; mkdir -p /tenderdash/data; rm -rf /tenderdash/data/blockstore.db /tenderdash/data/evidence.db /tenderdash/data/state.db /tenderdash/data/tx_index.db'
  docker run --rm -v "${volume}:/tenderdash" -v "$dir:/in:ro" "$BUSYBOX_IMG" \
    sh -c "cd /tenderdash && tar xzp -f /in/$file"
}

# --- per-component dispatch ---
do_core() {
  local op=$1 archive=${2:-} cfg
  cfg=$(resolve_config "${3:-}")
  local project volume
  project=$(resolve_project "$cfg")
  volume="${project}_${CORE_VOLUME_SUFFIX}"
  case $op in
  export)
    warn_if_running "$project"
    archive=${archive:-core_state_$(timestamp).tar.gz}
    echo "core: exporting volume '$volume' (this can take a while for tens of GB)..." >&2
    export_volume_full "$volume" "$archive"
    echo "$archive"
    ;;
  import)
    [ -n "$archive" ] || { echo "core import requires an archive" >&2; exit 1; }
    echo "core: importing into volume '$volume' (wipes existing core data)..." >&2
    import_volume_full "$volume" "$archive"
    ;;
  esac
}

do_abci() {
  local op=$1 archive=${2:-} cfg
  cfg=$(resolve_config "${3:-}")
  local project volume
  project=$(resolve_project "$cfg")
  volume="${project}_${ABCI_VOLUME_SUFFIX}"
  case $op in
  export)
    warn_if_running "$project"
    archive=${archive:-drive_abci_state_$(timestamp).tar.gz}
    export_volume_full "$volume" "$archive"
    echo "$archive"
    ;;
  import)
    [ -n "$archive" ] || { echo "abci import requires an archive" >&2; exit 1; }
    import_volume_full "$volume" "$archive"
    ;;
  esac
}

do_tenderdash() {
  local op=$1 archive=${2:-} cfg
  cfg=$(resolve_config "${3:-}")
  local project volume
  project=$(resolve_project "$cfg")
  volume="${project}_${TENDERDASH_VOLUME_SUFFIX}"
  case $op in
  export)
    warn_if_running "$project"
    archive=${archive:-tenderdash_state_$(timestamp).tar.gz}
    tenderdash_export "$volume" "$archive"
    echo "$archive"
    ;;
  import)
    [ -n "$archive" ] || { echo "tenderdash import requires an archive" >&2; exit 1; }
    tenderdash_import "$volume" "$archive"
    ;;
  esac
}

do_full() {
  local op=$1 prefix=${2:-} cfg=${3:-}
  local base
  base=${prefix:-dashmate_state_full_$(timestamp)}
  local core_a="${base}_core.tar.gz"
  local abci_a="${base}_drive_abci.tar.gz"
  local tdash_a="${base}_tenderdash.tar.gz"
  case $op in
  export)
    echo "== full export (core + abci + tenderdash), prefix: $base ==" >&2
    do_core export "$core_a" "$cfg"
    do_abci export "$abci_a" "$cfg"
    do_tenderdash export "$tdash_a" "$cfg"
    echo "$core_a"; echo "$abci_a"; echo "$tdash_a"
    ;;
  import)
    [ -n "$prefix" ] || { echo "full import requires a prefix (path used at export)" >&2; exit 1; }
    echo "== full import, prefix: $base ==" >&2
    do_core import "$core_a" "$cfg"
    do_abci import "$abci_a" "$cfg"
    do_tenderdash import "$tdash_a" "$cfg"
    ;;
  esac
}

# --- argument parsing ---
cmd=${1:-}
[ -n "$cmd" ] || usage
case $cmd in export | import) ;; *) usage ;; esac
shift

component=""
rest=()
while [ $# -gt 0 ]; do
  case $1 in
  --component)
    [ $# -ge 2 ] || { echo "Missing value for --component" >&2; exit 1; }
    component=$2; shift 2 ;;
  --component=*)
    component=${1#*=}; shift ;;
  *)
    rest+=("$1"); shift ;;
  esac
done
set -- "${rest[@]:-}"

[ -n "$component" ] || usage

case $component in
core)       do_core       "$cmd" "${1:-}" "${2:-}" ;;
abci)       do_abci       "$cmd" "${1:-}" "${2:-}" ;;
tenderdash) do_tenderdash "$cmd" "${1:-}" "${2:-}" ;;
full)       do_full       "$cmd" "${1:-}" "${2:-}" ;;
*)
  echo "Unsupported component: $component" >&2
  usage
  ;;
esac

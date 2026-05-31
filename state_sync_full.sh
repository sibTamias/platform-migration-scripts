#!/usr/bin/env bash
set -euo pipefail

# state_sync_full.sh
# Sync dashmate node state between servers via rsync (host-path, sudo) instead of
# tar archives. Incremental, resumable, no extra disk for an archive.
#
#   core        Dash Core L1 data volume (*_core_data) -- LARGE, tens of GB
#   abci        Drive ABCI state volume (*_drive_abci_data)
#   tenderdash  Tenderdash consensus DBs (blockstore/state/evidence/tx_index)
#   full        all of the above
#
# Model: run on the SOURCE server, PUSH to the target. Reads volume data with
# local sudo and writes on the target with sudo via an SUDO_ASKPASS wrapper that
# pulls the password from ~/.zevo.env (PKI_SUDO_PASS) -- no NOPASSWD sudoers
# needed. This mirrors rsyncDownloadL1() from the evo-node-deploy zevo.sh stack.
#
# usage:
#   state_sync_full.sh --component core|abci|tenderdash|full --to mno@TARGET \
#       [--config NAME] [--live] [--no-start-source]
#
#   --live             do NOT stop nodes (pre-stage pass; copy is NOT consistent)
#   --no-start-source  leave the source node stopped after sync
#
# Prerequisites:
#   - SSH key from this (source) host to the target (mno@TARGET) works.
#   - ~/.zevo.env with PKI_SUDO_PASS exists on BOTH hosts (for non-interactive sudo).

DASHMATE_BIN=${DASHMATE_BIN:-dashmate}
# SSH multiplexing (ControlMaster) so the many short ssh calls + rsync's own ssh
# reuse ONE connection, avoiding sshd throttling (MaxStartups/fail2ban "Connection
# refused"). ControlPath is keyed by remote user/host/port so the root-run rsync
# ssh and the mno-run helper ssh share the same master socket.
SSH_OPTS=${SSH_OPTS:-"-o StrictHostKeyChecking=accept-new -o ConnectTimeout=15 -o ControlMaster=auto -o ControlPath=/tmp/ssf-cm-%r-%h-%p -o ControlPersist=120s"}
RSYNC_OPTS_BASE=${RSYNC_OPTS_BASE:-"-aH --numeric-ids --info=progress2 --partial"}

# Local rsync runs under sudo (to read root-owned volume data), so its child ssh
# runs as root and must be pointed at the invoking user's private key explicitly
# (root's ~/.ssh has no key to the target). Detect it before any sudo call.
SSH_IDENTITY=${SSH_IDENTITY:-}
if [ -z "$SSH_IDENTITY" ]; then
  for _k in "$HOME/.ssh/id_ed25519_mesh" "$HOME/.ssh/id_ed25519" "$HOME/.ssh/id_rsa"; do
    [ -f "$_k" ] && { SSH_IDENTITY=$_k; break; }
  done
fi
[ -n "$SSH_IDENTITY" ] && SSH_OPTS="$SSH_OPTS -o IdentitiesOnly=yes -i $SSH_IDENTITY"

CORE_VOLUME_SUFFIX=${CORE_VOLUME_SUFFIX:-core_data}
ABCI_VOLUME_SUFFIX=${ABCI_VOLUME_SUFFIX:-drive_abci_data}
TENDERDASH_VOLUME_SUFFIX=${TENDERDASH_VOLUME_SUFFIX:-drive_tenderdash}
# space-separated rsync --exclude patterns for core (e.g. "wallet.dat wallets")
CORE_RSYNC_EXCLUDES=${CORE_RSYNC_EXCLUDES:-}

# load PKI_SUDO_PASS (sudo password) like zevo.sh does
for _envf in "$HOME/.zevo.env" /root/.zevo.env "$(dirname "$0")/.zevo.env"; do
  [ -f "$_envf" ] && . "$_envf" 2>/dev/null && break
done

usage() {
  cat >&2 <<'EOF'
usage: state_sync_full.sh --component core|abci|tenderdash|full --to mno@TARGET
                          [--config NAME] [--live] [--no-start-source]

  Sync dashmate node state to another server via rsync (host-path + sudo),
  PUSH model: run on the SOURCE server, push to the target.

  Components:
    core        Dash Core L1 volume (*_core_data) -- LARGE, tens of GB
    abci        Drive ABCI state volume (*_drive_abci_data)
    tenderdash  Tenderdash chain DBs (blockstore/state/evidence/tx_index)
    full        core + abci + tenderdash

  Options:
    --to mno@TARGET    target server (required)
    --config NAME      dashmate config (default: from ~/.dashmate/config.json or mainnet)
    --live             do NOT stop nodes (pre-stage pass; copy is NOT consistent)
    --no-start-source  leave the source node stopped after sync

  Remote sudo uses PKI_SUDO_PASS from ~/.zevo.env via an SUDO_ASKPASS wrapper
  (no NOPASSWD sudoers needed). Requires SSH key source->target and ~/.zevo.env
  with PKI_SUDO_PASS on BOTH hosts.

  Env overrides: CORE_RSYNC_EXCLUDES (e.g. "wallet.dat wallets"), SSH_OPTS,
  RSYNC_OPTS_BASE, *_VOLUME_SUFFIX, DASHMATE_BIN.
EOF
  exit 1
}

log() { echo "[state_sync_full] $*" >&2; }
die() { echo "[state_sync_full] ERROR: $*" >&2; exit 1; }

# --- local sudo helpers ---
# Use an SUDO_ASKPASS helper so EVERY local sudo call authenticates
# non-interactively from PKI_SUDO_PASS. A plain cached-timestamp approach breaks
# in `full` mode: the core rsync (tens of minutes) is a single long sudo call, so
# by the time the next component (abci/tenderdash) runs the sudo timestamp has
# expired and sudo would prompt for a password with no tty -> abort.
LOCAL_ASKPASS=/tmp/zevo_local_askpass.sh
setup_local_sudo() {
  [ "$(id -u)" -eq 0 ] && return 0
  if [ -n "${PKI_SUDO_PASS:-}" ]; then
    cat > "$LOCAL_ASKPASS" <<'EOF'
#!/bin/sh
. ~/.zevo.env 2>/dev/null || true
echo "$PKI_SUDO_PASS"
EOF
    chmod 700 "$LOCAL_ASKPASS"
    export SUDO_ASKPASS="$LOCAL_ASKPASS"
    echo "$PKI_SUDO_PASS" | sudo -S -v 2>/dev/null || die "local sudo prime failed (check PKI_SUDO_PASS)"
  else
    sudo -v || die "local sudo authentication failed"
  fi
}
cleanup_local_sudo() { rm -f "$LOCAL_ASKPASS" 2>/dev/null || true; }
SUDO() {
  if [ "$(id -u)" -eq 0 ]; then "$@";
  elif [ -n "${SUDO_ASKPASS:-}" ]; then sudo -A "$@";
  else sudo "$@"; fi
}

# --- config / volume resolution (same logic as state_backup.sh) ---
resolve_config() {
  local cfg=${1:-}
  if [ -n "$cfg" ]; then echo "$cfg"; return; fi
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
  [ -n "$project" ] || die "could not resolve COMPOSE_PROJECT_NAME for config '$cfg'"
  echo "$project"
}
local_mountpoint() {
  local vol=$1 mp
  mp=$(docker volume inspect "$vol" --format '{{.Mountpoint}}' 2>/dev/null) || die "local volume '$vol' not found"
  [ -n "$mp" ] || die "empty mountpoint for local volume '$vol'"
  echo "$mp"
}
remote_mountpoint() {
  local remote=$1 vol=$2 mp i
  for i in 1 2 3; do
    mp=$(ssh $SSH_OPTS "$remote" "docker volume inspect '$vol' --format '{{.Mountpoint}}'" 2>/dev/null) && [ -n "$mp" ] && { echo "$mp"; return; }
    sleep 2
  done
  die "could not resolve remote volume '$vol' on $remote (ssh/throttle or volume missing)"
}

# --- remote SUDO_ASKPASS rsync wrapper (no NOPASSWD; password from remote ~/.zevo.env) ---
REMOTE_WRAP=/tmp/zevo_rsync_wrap.sh
REMOTE_ASKPASS=/tmp/zevo_askpass.sh
setup_remote_wrapper() {
  local remote=$1
  local askpass='#!/bin/sh
. ~/.zevo.env 2>/dev/null || true
echo "$PKI_SUDO_PASS"
'
  local b64_ask
  b64_ask=$(printf '%s' "$askpass" | base64 | tr -d '\n')
  ssh $SSH_OPTS "$remote" "echo '$b64_ask' | base64 -d > $REMOTE_ASKPASS && chmod 700 $REMOTE_ASKPASS" \
    || die "failed to create askpass helper on $remote"
  local wrap='#!/bin/sh
. ~/.zevo.env 2>/dev/null || true
export SUDO_ASKPASS=/tmp/zevo_askpass.sh
exec sudo -A rsync "$@"
'
  local b64
  b64=$(printf '%s' "$wrap" | base64 | tr -d '\n')
  ssh $SSH_OPTS "$remote" "echo '$b64' | base64 -d > $REMOTE_WRAP && chmod 700 $REMOTE_WRAP" \
    || die "failed to create rsync wrapper on $remote"
}
cleanup_remote_wrapper() {
  ssh $SSH_OPTS "$1" "rm -f $REMOTE_WRAP $REMOTE_ASKPASS" 2>/dev/null || true
}

# --- rsync primitives (push: local src -> remote dst, remote runs sudo via wrapper) ---
rsync_push() {
  local src=$1 remote=$2 dst=$3
  shift 3
  SUDO rsync $RSYNC_OPTS_BASE "$@" -e "ssh $SSH_OPTS" --rsync-path="$REMOTE_WRAP" "$src" "$remote:$dst"
}

sync_whole_volume() {  # core / abci: mirror the whole _data dir
  local remote=$1 vol=$2; shift 2
  local src dst
  src=$(local_mountpoint "$vol")
  dst=$(remote_mountpoint "$remote" "$vol")
  log "sync volume '$vol': $src/ -> $remote:$dst/"
  rsync_push "$src/" "$remote" "$dst/" --delete "$@"
}

remote_sudo() {
  local remote=$1; shift
  ssh $SSH_OPTS "$remote" "export SUDO_ASKPASS=$REMOTE_ASKPASS; sudo -A $(printf '%q ' "$@")"
}

sync_tenderdash() {  # only the 4 chain DBs; keep node-local cs.wal/priv_validator_state/peerstore
  local remote=$1 vol=$2
  local src dst
  src=$(local_mountpoint "$vol")
  dst=$(remote_mountpoint "$remote" "$vol")
  remote_sudo "$remote" mkdir -p "$dst/data"
  local db
  for db in blockstore.db state.db evidence.db tx_index.db; do
    # volume dir is root-owned (0700); stat under sudo, not as the calling user
    SUDO test -e "$src/data/$db" || die "missing $src/data/$db on source"
    log "sync tenderdash db '$db'"
    rsync_push "$src/data/$db/" "$remote" "$dst/data/$db/" --delete
  done
  # mkdir/rsync via sudo leaves data/ root-owned; tenderdash (uid 100) must create peerstore.db
  remote_sudo "$remote" chown 100:1000 "$dst/data"
}

# --- node stop/start (dashmate; no sudo needed) ---
node_stop_local()  { log "dashmate stop (local source)";  ${DASHMATE_BIN} stop  || log "warn: local stop returned non-zero"; }
node_start_local() { log "dashmate start (local source)"; ${DASHMATE_BIN} start || log "warn: local start returned non-zero"; }
node_stop_remote()  { log "dashmate stop (remote $1)";  ssh $SSH_OPTS "$1" "${DASHMATE_BIN} stop"  || log "warn: remote stop returned non-zero"; }
node_start_remote() { log "dashmate start (remote $1)"; ssh $SSH_OPTS "$1" "${DASHMATE_BIN} start" || log "warn: remote start returned non-zero"; }

# --- argument parsing ---
component=""
target=""
config=""
live=0
no_start_source=0
while [ $# -gt 0 ]; do
  case $1 in
  --component) component=${2:?}; shift 2 ;;
  --component=*) component=${1#*=}; shift ;;
  --to) target=${2:?}; shift 2 ;;
  --to=*) target=${1#*=}; shift ;;
  --config) config=${2:?}; shift 2 ;;
  --config=*) config=${1#*=}; shift ;;
  --live) live=1; shift ;;
  --no-start-source) no_start_source=1; shift ;;
  -h | --help) usage ;;
  *) echo "Unknown argument: $1" >&2; usage ;;
  esac
done

[ -n "$component" ] || { echo "--component is required" >&2; usage; }
[ -n "$target" ] || { echo "--to mno@TARGET is required" >&2; usage; }
case $component in core | abci | tenderdash | full) ;; *) die "unsupported component: $component" ;; esac

cfg=$(resolve_config "$config")
project=$(resolve_project "$cfg")
core_vol="${project}_${CORE_VOLUME_SUFFIX}"
abci_vol="${project}_${ABCI_VOLUME_SUFFIX}"
tdash_vol="${project}_${TENDERDASH_VOLUME_SUFFIX}"

if [ "$component" = "core" ] || [ "$component" = "full" ]; then
  log "NOTE: core volume may contain wallet.dat; do not overwrite a node whose keys/wallet must be preserved."
  log "      Use CORE_RSYNC_EXCLUDES='wallet.dat wallets' to skip it if needed."
fi

setup_local_sudo

# build core excludes
core_excludes=()
if [ -n "$CORE_RSYNC_EXCLUDES" ]; then
  for p in $CORE_RSYNC_EXCLUDES; do core_excludes+=(--exclude "$p"); done
fi

trap 'cleanup_remote_wrapper "$target"; cleanup_local_sudo' EXIT
setup_remote_wrapper "$target"

if [ "$live" -eq 0 ]; then
  node_stop_remote "$target"
  node_stop_local
else
  log "--live: nodes are NOT stopped (pre-stage; resulting copy is not guaranteed consistent)"
fi

case $component in
core)       sync_whole_volume "$target" "$core_vol" "${core_excludes[@]+"${core_excludes[@]}"}" ;;
abci)       sync_whole_volume "$target" "$abci_vol" ;;
tenderdash) sync_tenderdash   "$target" "$tdash_vol" ;;
full)
  sync_whole_volume "$target" "$core_vol" "${core_excludes[@]+"${core_excludes[@]}"}"
  sync_whole_volume "$target" "$abci_vol"
  sync_tenderdash   "$target" "$tdash_vol"
  ;;
esac

if [ "$live" -eq 0 ]; then
  node_start_remote "$target"
  if [ "$no_start_source" -eq 0 ]; then
    node_start_local
  else
    log "--no-start-source: leaving source node stopped"
  fi
fi

log "done."

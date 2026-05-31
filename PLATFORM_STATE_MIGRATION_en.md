# Dash Platform State Migration (server1 → server2)

> Russian: [PLATFORM_STATE_MIGRATION_ru.md](./PLATFORM_STATE_MIGRATION_ru.md)

## Installing scripts

Public repository: [`sibTamias/platform-migration-scripts`](https://github.com/sibTamias/platform-migration-scripts)

On **any server** (source or target):

```bash
BASE=https://raw.githubusercontent.com/sibTamias/platform-migration-scripts/master
mkdir -p ~/bin
curl -fsSL -o ~/bin/<script>.sh "$BASE/<script>.sh"
chmod +x ~/bin/<script>.sh
```

Per-script commands are at the start of each block below.

> Development happens in private [`local-scripts`](https://github.com/sibTamias/local-scripts);
> verified releases are published here for third-party users.

---
```
┌────────────────────────────────────────────────┐
│ BLOCK 1 — Platform state (L2) migration          │
│ script: state_backup.sh                          │
└────────────────────────────────────────────────┘
```

**Script:** [`state_backup.sh`](https://github.com/sibTamias/platform-migration-scripts/blob/master/state_backup.sh)

```bash
BASE=https://raw.githubusercontent.com/sibTamias/platform-migration-scripts/master
mkdir -p ~/bin
curl -fsSL -o ~/bin/state_backup.sh "$BASE/state_backup.sh"
chmod +x ~/bin/state_backup.sh
```

**Option 1.** Transfers: `abci` + `tenderdash` (Platform L2). Method: **tar archives**.

```bash
server1="ip"   # source (fully synced)
server2="ip"   # target

ssh mno@$server1 'cd ~ && dashmate stop && \
  ~/bin/state_backup.sh export --component abci && \
  ~/bin/state_backup.sh export --component tenderdash && \
  dashmate start'

abci=$(ssh mno@$server1 'ls -t ~/drive_abci_state_*.tar.gz | head -1')
tend=$(ssh mno@$server1 'ls -t ~/tenderdash_state_*.tar.gz | head -1')
ssh mno@$server1 "cat $abci" | ssh mno@$server2 "cat > ~/$(basename $abci)"
ssh mno@$server1 "cat $tend" | ssh mno@$server2 "cat > ~/$(basename $tend)"

ssh mno@$server2 "cd ~ && dashmate stop && \
  ~/bin/state_backup.sh import ~/$(basename $abci) --component abci && \
  ~/bin/state_backup.sh import ~/$(basename $tend) --component tenderdash && \
  dashmate start"
```

**Option 2.** Transfers: `abci` only (Drive state). Method: **tar archive**.

```bash
# server1/server2 — as in Option 1
ssh mno@$server1 'dashmate stop && ~/bin/state_backup.sh export --component abci && dashmate start'
f=$(ssh mno@$server1 'ls -t ~/drive_abci_state_*.tar.gz | head -1')
ssh mno@$server1 "cat $f" | ssh mno@$server2 "cat > ~/$(basename $f)"
ssh mno@$server2 "dashmate stop && ~/bin/state_backup.sh import ~/$(basename $f) --component abci && dashmate start"
```

**Option 3.** Transfers: `tenderdash` only (consensus DBs). Method: **tar archive**.

```bash
# server1/server2 — as in Option 1
ssh mno@$server1 'dashmate stop && ~/bin/state_backup.sh export --component tenderdash && dashmate start'
f=$(ssh mno@$server1 'ls -t ~/tenderdash_state_*.tar.gz | head -1')
ssh mno@$server1 "cat $f" | ssh mno@$server2 "cat > ~/$(basename $f)"
ssh mno@$server2 "dashmate stop && ~/bin/state_backup.sh import ~/$(basename $f) --component tenderdash && dashmate start"
```

---

Guide for quickly migrating **platform blockchain state (L2)** from an already
synced node to a new one, so you **do not wait for a long sync from scratch**.

Uses [`state_backup.sh`](./state_backup.sh) (export/import of dashmate Docker volumes
via a temporary `busybox` container).

---

## When to use this

- **server1** — Dash Platform node (dashmate) is fully synced.
- **server2** — node is up (Evolution fullnode): **Core (L1) synced**,
  **Platform (L2) at 0%** and syncing very slowly.
- You want to give server2 ready platform state from server1.

---

## What is transferred and what is not

The script copies **blockchain data (chain state) only** — identical for all
network nodes and **not tied to keys**:

| Volume / data | Transferred |
|---------------|-------------|
| `*_drive_abci_data` (Drive state) | yes (`--component abci`) |
| `*_drive_tenderdash` → `data/blockstore.db`, `state.db`, `evidence.db`, `tx_index.db` | yes (`--component tenderdash`) |

**NOT touched** (stays native on server2):

- `priv_validator_key.json`, `node_key.json` — node/validator keys
- `data/priv_validator_state.json`, `cs.wal`, `peerstore.db` — node-local state
- `~/.dashmate/config.json` — config
- Core (L1) data

> Migrating state between two nodes **with their own keys** is safe: keys and
> config stay separate per host. Both nodes can run at the same time.

---

## Compatibility requirements

Before migration, ensure both servers match:

1. **dashmate version** (`dashmate --version`) — e.g. `3.0.1`.
2. **Network** — both mainnet (or both testnet).
3. Same `COMPOSE_PROJECT_NAME` is desirable but not required — the script resolves
   volume names from each host's local config.

Check:

```bash
ssh mno@<server> 'dashmate --version; \
  grep -o "\"defaultConfigName\"[^,]*" ~/.dashmate/config.json; \
  dashmate config envs --config mainnet | grep COMPOSE_PROJECT_NAME'
```

---

## Preparation (once per server)

Separate config prep is **not required**: the fixed `state_backup.sh` resolves
config name by reading `defaultConfigName` from `~/.dashmate/config.json`, or
falls back to `mainnet`. After normal `dashmate setup` the field is set; verify:

```bash
grep -o '"defaultConfigName"[[:space:]]*:[[:space:]]*"[^"]*"' ~/.dashmate/config.json \
  | head -1 | sed 's/.*"\([^"]*\)"[[:space:]]*$/\1/'
# → mainnet
```

> **Optional (fix only).** If `defaultConfigName` is missing or `undefined`/`null`:
>
> ```bash
> dashmate config default mainnet
> ```
>
> This only sets the default config pointer (`defaultConfigName`); it does **not**
> touch keys/ports/certificates and does **not** restart the node — safe on a
> production host. Idempotent if `mainnet` is already default. In dashmate 3.x,
> `dashmate config default` **without an argument** fails with
> `ConfigIsNotPresentError: Config with name 'undefined'` — pass the name explicitly.

Ensure the script is on the server and executable:

```bash
scp state_backup.sh mno@<server>:~/bin/state_backup.sh
ssh mno@<server> 'chmod +x ~/bin/state_backup.sh'
```

> **Important:** in non-interactive SSH, `~/bin` may **not be in `PATH`**. Use the
> full path: `~/bin/state_backup.sh ...`

---

## Step 1 — export state on server1

Stop the node for a consistent snapshot:

```bash
ssh mno@<server1>
cd ~
dashmate stop                                  # consistent snapshot
~/bin/state_backup.sh export --component abci
~/bin/state_backup.sh export --component tenderdash
dashmate start                                 # bring node back up
```

You get two archives in `~`:

```
drive_abci_state_<timestamp>.tar.gz
tenderdash_state_<timestamp>.tar.gz
```

> The fixed script **fails** if the volume is missing or empty — protection against
> silently creating empty archives (old version could create a useless archive due
> to a config bug).

### Verify archives are not empty

```bash
ls -la ~/drive_abci_state_*.tar.gz ~/tenderdash_state_*.tar.gz   # hundreds of MB
tar tzf ~/drive_abci_state_<ts>.tar.gz | head      # MANIFEST, LOG, checkpoints/...
tar tzf ~/tenderdash_state_<ts>.tar.gz | head      # data/blockstore.db/... etc.
```

---

## Step 2 — transfer archives to server2

Option A — stream server1 → server2 via a jump host with SSH to both (no archive on disk):

```bash
SRC=mno@<server1>; DST=mno@<server2>
for F in drive_abci_state_<ts>.tar.gz tenderdash_state_<ts>.tar.gz; do
  ssh "$SRC" "cat ~/$F" | ssh "$DST" "cat > ~/$F"
done
ssh "$DST" 'ls -la ~/*_state_*.tar.gz'        # compare sizes with source
```

Option B — regular `scp` (via local machine or direct):

```bash
scp mno@<server1>:~/drive_abci_state_<ts>.tar.gz   mno@<server2>:~/
scp mno@<server1>:~/tenderdash_state_<ts>.tar.gz   mno@<server2>:~/
```

---

## Step 3 — import on server2

> ⚠️ Import **overwrites** server2 platform volumes. That is the goal (empty 0% state
> there). Keys/config/Core are not touched.

```bash
ssh mno@<server2>
cd ~
dashmate stop

~/bin/state_backup.sh import ~/drive_abci_state_<ts>.tar.gz   --component abci
~/bin/state_backup.sh import ~/tenderdash_state_<ts>.tar.gz   --component tenderdash

dashmate start
```

---

## Step 4 — verification

Allow ~1–3 minutes for startup (Core RPC → Drive → Tenderdash):

```bash
ssh mno@<server2> 'dashmate status platform | \
  grep -Ei "Service Status|Block height|Peer count|Platform Activation"'
```

Success indicators:

- `Tenderdash Service Status: up`, `Drive Service Status: up`
- `Block height` matches archive level and increases
- `Peer count` > 0

Final check that catch-up is complete:

```bash
ssh mno@<server2> 'docker exec $(docker ps --format "{{.Names}}" | grep drive_tenderdash) \
  wget -qO- http://127.0.0.1:26657/status | grep -o "\"catching_up\":[^,]*"'
# expected: "catching_up":false
```

---

## Step 5 — cleanup (optional)

After confirming sync, remove archives (~668 MB per copy):

```bash
ssh mno@<server1> 'rm -f ~/drive_abci_state_<ts>.tar.gz ~/tenderdash_state_<ts>.tar.gz'
ssh mno@<server2> 'rm -f ~/drive_abci_state_<ts>.tar.gz ~/tenderdash_state_<ts>.tar.gz'
```

---

## Common issues

| Symptom | Cause | Fix |
|---------|-------|-----|
| `ConfigIsNotPresentError: Config with name 'undefined'` | `dashmate config default` without arg in dashmate 3.x | script reads `config.json` directly; if default is empty/`undefined` — run `dashmate config default mainnet` once (safe on production) |
| Archive tiny (KB) | old script failed to resolve `COMPOSE_PROJECT_NAME`, empty volume | update `state_backup.sh` (`require_nonempty_volume`) |
| `state_backup.sh: command not found` over SSH | `~/bin` not in non-interactive `PATH` | use full path `~/bin/state_backup.sh` |
| Status stays `n/a` after `dashmate start` | normal startup order: Drive waits for Core RPC, Tenderdash waits for Drive | wait 1–3 minutes, recheck |
| `busybox:1.36` pulled on first run | image not cached | normal, downloads automatically |

---

## Reference: real migration example

- **server1 (source):** `mno@77.237.245.19` (testvps20), dashmate 3.0.1, mainnet
- **server2 (target):** `mno@37.60.251.14`, dashmate 3.0.1, mainnet, Core synced, Platform 0%
- Archives: `drive_abci_state_*.tar.gz` (~137 MB), `tenderdash_state_*.tar.gz` (~531 MB)
- Result: after import node at height **375453**, `catching_up: false`,
  Platform Activation — Activated. Migration successful.

---

# Full backup including Core (`state_backup_full.sh`)

```
┌────────────────────────────────────────────────┐
│ BLOCK 2 — Full backup including Core (L1)        │
│ script: state_backup_full.sh                     │
└────────────────────────────────────────────────┘
```

**Script:** [`state_backup_full.sh`](https://github.com/sibTamias/platform-migration-scripts/blob/master/state_backup_full.sh)

```bash
BASE=https://raw.githubusercontent.com/sibTamias/platform-migration-scripts/master
curl -fsSL -o ~/bin/state_backup_full.sh "$BASE/state_backup_full.sh"
chmod +x ~/bin/state_backup_full.sh
```

**Option 1.** Transfers: `core` (L1) + `abci` + `tenderdash` (L2) — full node. Method: **tar archives** (shared prefix).

```bash
server1="ip"
server2="ip"

ssh mno@$server1 'mkdir -p ~/backup && dashmate stop && \
  ~/bin/state_backup_full.sh export --component full ~/backup/node1 && \
  dashmate start'

ssh mno@$server2 'mkdir -p ~/backup'
ssh mno@$server1 "rsync -a --info=progress2 \
  ~/backup/node1_core.tar.gz ~/backup/node1_drive_abci.tar.gz ~/backup/node1_tenderdash.tar.gz \
  mno@$server2:~/backup/"

ssh mno@$server2 'cd ~ && dashmate stop && \
  ~/bin/state_backup_full.sh import ~/backup/node1 --component full && \
  dashmate start'
```

**Option 2.** Transfers: `core` (L1) only. Method: **tar archive** (tens of GB).

```bash
# server1/server2 — as in Option 1
ssh mno@$server1 'dashmate stop && \
  ~/bin/state_backup_full.sh export --component core ~/core.tar.gz && dashmate start'
ssh mno@$server1 "rsync -a --info=progress2 ~/core.tar.gz mno@$server2:~/"
ssh mno@$server2 'dashmate stop && \
  ~/bin/state_backup_full.sh import ~/core.tar.gz --component core && dashmate start'
```

**Option 3.** Transfers: `abci` only. Method: **tar archive**.

```bash
# server1/server2 — as in Option 1
ssh mno@$server1 'dashmate stop && \
  ~/bin/state_backup_full.sh export --component abci ~/abci.tar.gz && dashmate start'
ssh mno@$server1 "rsync -a ~/abci.tar.gz mno@$server2:~/"
ssh mno@$server2 'dashmate stop && \
  ~/bin/state_backup_full.sh import ~/abci.tar.gz --component abci && dashmate start'
```

**Option 4.** Transfers: `tenderdash` only. Method: **tar archive**.

```bash
# server1/server2 — as in Option 1
ssh mno@$server1 'dashmate stop && \
  ~/bin/state_backup_full.sh export --component tenderdash ~/tenderdash.tar.gz && dashmate start'
ssh mno@$server1 "rsync -a ~/tenderdash.tar.gz mno@$server2:~/"
ssh mno@$server2 'dashmate stop && \
  ~/bin/state_backup_full.sh import ~/tenderdash.tar.gz --component tenderdash && dashmate start'
```

---

Base `state_backup.sh` transfers only `abci` and `tenderdash`. For a **full node
snapshot including Core (L1)** use [`state_backup_full.sh`](./state_backup_full.sh):
same tar volume archiving, plus `core` component and `full` mode (core + abci + tenderdash).

## CLI
```
state_backup_full.sh export|import --component core|abci|tenderdash|full [archive|prefix] [config]
```

| Component | What is archived |
|-----------|------------------|
| `core` | entire `*_core_data` volume (L1 blockchain, **tens of GB**) |
| `abci` | `*_drive_abci_data` volume |
| `tenderdash` | `blockstore/state/evidence/tx_index` only (local `cs.wal`/`priv_validator_state` preserved) |
| `full` | core + abci + tenderdash with shared name prefix |

## Example: full backup and restore
```bash
# Stop node first (especially for core — hot copy of 50+ GB is risky)
dashmate stop

# export full -> three archives by prefix
~/bin/state_backup_full.sh export --component full ~/backup/node1
#  → ~/backup/node1_core.tar.gz, node1_drive_abci.tar.gz, node1_tenderdash.tar.gz

dashmate start

# on target host: import by same prefix
~/bin/state_backup_full.sh import ~/backup/node1 --component full
```

Core only:
```bash
dashmate stop
~/bin/state_backup_full.sh export --component core
dashmate start
```

## Safeguards and notes
- Export checks volume exists and is **non-empty** (`require_nonempty_volume`).
- Prints `WARNING` if containers are running — use `dashmate stop` for consistency.
- Size: `core` ~50+ GB, archive tens of GB — export/transfer is slow (rsync often
  better for core, see below).
- `core` may contain `wallet.dat` — **do not import core onto a node with different
  keys** (`CORE_RSYNC_EXCLUDES` does not apply to tar; do not transfer core manually).
- Env overrides: `CORE_VOLUME_SUFFIX`, `ABCI_VOLUME_SUFFIX`,
  `TENDERDASH_VOLUME_SUFFIX`, `BUSYBOX_IMG`, `DASHMATE_BIN`.

---

# Alternative: rsync migration (`state_sync_full.sh`)

```
┌────────────────────────────────────────────────┐
│ BLOCK 3 — Alternative: rsync migration           │
│ script: state_sync_full.sh                       │
└────────────────────────────────────────────────┘
```

**Script:** [`state_sync_full.sh`](https://github.com/sibTamias/platform-migration-scripts/blob/master/state_sync_full.sh)

```bash
BASE=https://raw.githubusercontent.com/sibTamias/platform-migration-scripts/master
curl -fsSL -o ~/bin/state_sync_full.sh "$BASE/state_sync_full.sh"
chmod +x ~/bin/state_sync_full.sh
```

**Option 1.** Transfers: `core` (L1) + `abci` + `tenderdash` (L2) — full node. Method: **direct rsync** of volumes (no archives). Run **on server1**.

```bash
# run on server1 (source):
server2="ip"   # target

~/bin/state_sync_full.sh --component full --to mno@$server2 --live
~/bin/state_sync_full.sh --component full --to mno@$server2
```

**Option 2.** Transfers: `core` (L1) only. Method: **direct rsync**.

```bash
# on server1; server2 — as in Option 1
~/bin/state_sync_full.sh --component core --to mno@$server2 --live
~/bin/state_sync_full.sh --component core --to mno@$server2
```

**Option 3.** Transfers: `abci` or `tenderdash` only. Method: **direct rsync**.

```bash
# on server1; server2 — as in Option 1
~/bin/state_sync_full.sh --component abci       --to mno@$server2
~/bin/state_sync_full.sh --component tenderdash --to mno@$server2
```

---

Instead of tar archives, sync volumes **directly via rsync** with
[`state_sync_full.sh`](./state_sync_full.sh). Incremental, resumable, no archive
disk space — especially useful for `core` (~54 GB) and supports `full`
(core + abci + tenderdash).

## Model
- Run **on source**, push → target.
- Volume data access (`/var/lib/docker/volumes/<vol>/_data`) via `sudo`.
- Remote `sudo` **without NOPASSWD**: `PKI_SUDO_PASS` from `~/.zevo.env` via
  temporary `SUDO_ASKPASS` wrapper and `--rsync-path` (same pattern as
  `rsyncDownloadL1` in evo-node-deploy/zevo.sh).
- SSH calls multiplexed (`ControlMaster`) to avoid sshd throttling.

## Prerequisites
- SSH key **source → target** works (`ssh mno@TARGET "echo OK"`).
  - Local rsync runs under `sudo` (root), so child ssh uses key via `-i` (script
    picks `~/.ssh/id_ed25519[_mesh]` of invoking user).
- **Both** hosts have `~/.zevo.env` with `PKI_SUDO_PASS`.

## CLI
```
state_sync_full.sh --component core|abci|tenderdash|full --to mno@TARGET \
    [--config NAME] [--live] [--no-start-source]
```
- `--live` — nodes keep running (pre-stage for large core; copy is **not consistent**).
- default — consistent mode: `dashmate stop` on both → rsync → `dashmate start`.

## Recommended order for large `core`
```bash
# 1) Live pre-sync (repeatable, speeds final pass) — on source:
~/bin/state_sync_full.sh --component full --to mno@TARGET --live

# 2) Final consistent pass (short delta, nodes stopped):
~/bin/state_sync_full.sh --component full --to mno@TARGET
```

## Safe dry-run
```bash
RSYNC_OPTS_BASE="-aH --numeric-ids --partial --dry-run --stats" \
  ~/bin/state_sync_full.sh --component full --to mno@TARGET --live
```
Shows transfer plan (files/bytes) for all components without writing.

## Notes
- `core` may contain `wallet.dat` — usually do not overwrite L1 on a node with
  different keys; exclude: `CORE_RSYNC_EXCLUDES="wallet.dat wallets"`.
- `tenderdash` synced **selectively** (`blockstore.db`, `state.db`, `evidence.db`,
  `tx_index.db` only); local `cs.wal`, `priv_validator_state.json`, `peerstore.db`
  are not touched by rsync (but see wipe section — volume wipe removes everything
  in the volume; dashmate config and keys in `~/.dashmate` are safe).
- Volume names must match on both hosts (same `COMPOSE_PROJECT_NAME`).

## Common issues (rsync)

| Symptom | Cause | Fix |
|---------|-------|-----|
| `Permission denied (publickey)` inside rsync | rsync under `sudo` → ssh as root without key | script adds `-i <mno key>`; check `SSH_IDENTITY` |
| `Connection refused` / volume not found on some calls | sshd throttling (MaxStartups/fail2ban) | `ControlMaster` multiplexing + retry enabled |
| remote sudo password prompt | no `PKI_SUDO_PASS` in `~/.zevo.env` on target | add `PKI_SUDO_PASS` on both hosts |
| `Platform Status: error`, `peerstore.db: permission denied` | after rsync `data/` on tenderdash volume is root-owned | current script: `chown 100:1000` after tenderdash sync |

## Manual server2 cleanup (on target, `mno@server2`)

Before a clean from-scratch transfer (as in tests) or to guarantee wiping old data
on target:

```bash
# 1) stop node
dashmate stop --force

# 2) wipe 3 volumes (including dotfiles in core)
for v in core_data drive_abci_data drive_tenderdash; do
  vn="dashmate_7f6222c5_mainnet_$v"   # adjust project name if different
  docker run --rm -v "$vn:/data" busybox:1.36 sh -c \
    'cd /data && for e in * .[!.]* ..?*; do [ -e "$e" ] && rm -rf "$e"; done; true'
  docker run --rm -v "$vn:/d:ro" busybox:1.36 du -sh /d
done
```

**Verify:** each volume ~**4.0K**. dashmate containers must not be running.

If project name is not `dashmate_7f6222c5_mainnet`:

```bash
docker volume ls | grep -E 'core_data|drive_abci|drive_tenderdash'
```

> **Config and keys are not touched:** wipe only clears the three Docker volumes
> (blockchain data). `~/.dashmate/config.json`, keys, certificates, `~/.zevo.env`,
> SSH, and `~/bin/` remain unchanged.

> The rsync script always uses **`--delete`** on target (extra files in volumes are
> removed). Do not pass `--delete` on CLI — it is built into `state_sync_full.sh`.

## Who stops / starts dashmate

| Pass | Stop | Start after sync |
|------|------|------------------|
| **`--live`** | **No** — both nodes keep running | **No** — script does not touch start/stop |
| **without `--live`** | **Yes** — stop on source and target | **Yes** — start on both (unless `--no-start-source`) |

**First pass (`--live`):** dashmate is **not** stopped. Nodes on server1 and server2
keep running; copy is **inconsistent** — normal for pre-warming.

**Second pass (without `--live`):** script runs `dashmate stop` → rsync →
`dashmate start` on both hosts. Manual stop/start **not needed** unless you want
`--no-start-source` (leave source stopped).

## How to run (on server1, source)

```bash
server2="37.60.235.215"   # target IP

# pre-warm, ~40 min, no downtime
~/bin/state_sync_full.sh --component full --to mno@$server2 --live

# final: stop → delta → start on both
~/bin/state_sync_full.sh --component full --to mno@$server2
```

**Timing (optional):**

```bash
time ~/bin/state_sync_full.sh --component full --to mno@$server2 --live 2>&1 | tee ~/rsync_live.log
time ~/bin/state_sync_full.sh --component full --to mno@$server2       2>&1 | tee ~/rsync_final.log
```

## Before first run

- On **server1**, `~/bin/state_sync_full.sh` must be current (including `chown 100:1000` after tenderdash rsync).
- SSH key **server1 → server2**, `PKI_SUDO_PASS` in `~/.zevo.env` on **both** hosts.
- Cold full transfer from scratch (no prior `--live`) causes **~40–45 min** downtime on source; with `--live` + final pass downtime is usually **shorter** (delta only).

## Test results (reference)

- Cold full sync (empty target, no `--live`): **~38–40 min** (`real`), ~54 GB core + abci + tenderdash.
- Two-pass production pattern (`--live` then final): pre-warm with no downtime; final pass typically much faster than cold full sync.


# Dash Platform state migration scripts

Public distribution of scripts and docs for migrating **Dash Platform (dashmate)**
node state between servers (archive or rsync).

| Script | Purpose |
|--------|---------|
| [`state_backup.sh`](./state_backup.sh) | Export/import L2 state (abci + tenderdash) via tar archives |
| [`state_backup_full.sh`](./state_backup_full.sh) | Same + Core (L1) volume; `full` mode |
| [`state_sync_full.sh`](./state_sync_full.sh) | Rsync core/abci/tenderdash between servers (push from source) |

## Documentation

- **Russian:** [PLATFORM_STATE_MIGRATION_ru.md](./PLATFORM_STATE_MIGRATION_ru.md)
- **English:** [PLATFORM_STATE_MIGRATION_en.md](./PLATFORM_STATE_MIGRATION_en.md)

## Quick install (on server)

```bash
BASE=https://raw.githubusercontent.com/sibTamias/platform-migration-scripts/master
mkdir -p ~/bin
for s in state_backup.sh state_backup_full.sh state_sync_full.sh; do
  curl -fsSL -o ~/bin/$s "$BASE/$s"
  chmod +x ~/bin/$s
done
```

Install only what you need (most migrations use `state_backup.sh` or `state_sync_full.sh`).

## Contributing

Edit scripts and docs in this repository. Test on your servers, then commit and push to `master`.
Raw install URLs update immediately for all users.

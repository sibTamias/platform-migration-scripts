# Evonode state migration (dashmate)

Public scripts and docs for migrating **Evonode** node state between servers.
**Core (L1)** and **Platform (L2)** are separate layers — transfer components as needed
(archive tar or rsync).

| Script | Purpose |
|--------|---------|
| [`state_backup.sh`](./state_backup.sh) | Export/import L2 state (abci + tenderdash) via tar archives |
| [`state_backup_full.sh`](./state_backup_full.sh) | Same + Core (L1) volume; `full` mode |
| [`state_sync_full.sh`](./state_sync_full.sh) | Rsync core/abci/tenderdash between servers (push from source) |

## Documentation

- **Russian:** [EVONODE_STATE_MIGRATION_ru.md](./EVONODE_STATE_MIGRATION_ru.md)
- **English:** [EVONODE_STATE_MIGRATION_en.md](./EVONODE_STATE_MIGRATION_en.md)

## Quick install (on server)

```bash
BASE=https://raw.githubusercontent.com/sibTamias/evonode-state-migration/master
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

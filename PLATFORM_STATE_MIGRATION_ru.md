# Перенос состояния Dash Platform с сервера на сервер (server1 → server2)

> English: [PLATFORM_STATE_MIGRATION_en.md](./PLATFORM_STATE_MIGRATION_en.md)

## Установка скриптов

Публичный репозиторий: [`sibTamias/platform-migration-scripts`](https://github.com/sibTamias/platform-migration-scripts)

На **любом сервере** (источник или цель):

```bash
BASE=https://raw.githubusercontent.com/sibTamias/platform-migration-scripts/master
mkdir -p ~/bin
curl -fsSL -o ~/bin/<script>.sh "$BASE/<script>.sh"
chmod +x ~/bin/<script>.sh
```

Конкретные команды для каждого скрипта — в начале соответствующего блока ниже.

> Разработка ведётся в private [`local-scripts`](https://github.com/sibTamias/local-scripts);
> сюда попадают проверенные версии для сторонних пользователей.

---
```
┌────────────────────────────────────────────────┐
│ БЛОК 1 — Перенос Platform-state (L2)             │
│ скрипт: state_backup.sh                          │
└────────────────────────────────────────────────┘
```

**Скрипт:** [`state_backup.sh`](https://github.com/sibTamias/platform-migration-scripts/blob/master/state_backup.sh)

```bash
BASE=https://raw.githubusercontent.com/sibTamias/platform-migration-scripts/master
mkdir -p ~/bin
curl -fsSL -o ~/bin/state_backup.sh "$BASE/state_backup.sh"
chmod +x ~/bin/state_backup.sh
```

**Вариант 1.** Переносит: `abci` + `tenderdash` (Platform L2). Метод: **tar-архивы**.

```bash
server1="ip"   # источник (синхронизирован)
server2="ip"   # цель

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

**Вариант 2.** Переносит: только `abci` (Drive state). Метод: **tar-архив**.

```bash
# server1/server2 — как в Варианте 1
ssh mno@$server1 'dashmate stop && ~/bin/state_backup.sh export --component abci && dashmate start'
f=$(ssh mno@$server1 'ls -t ~/drive_abci_state_*.tar.gz | head -1')
ssh mno@$server1 "cat $f" | ssh mno@$server2 "cat > ~/$(basename $f)"
ssh mno@$server2 "dashmate stop && ~/bin/state_backup.sh import ~/$(basename $f) --component abci && dashmate start"
```

**Вариант 3.** Переносит: только `tenderdash` (consensus DBs). Метод: **tar-архив**.

```bash
# server1/server2 — как в Варианте 1
ssh mno@$server1 'dashmate stop && ~/bin/state_backup.sh export --component tenderdash && dashmate start'
f=$(ssh mno@$server1 'ls -t ~/tenderdash_state_*.tar.gz | head -1')
ssh mno@$server1 "cat $f" | ssh mno@$server2 "cat > ~/$(basename $f)"
ssh mno@$server2 "dashmate stop && ~/bin/state_backup.sh import ~/$(basename $f) --component tenderdash && dashmate start"
```

---

Инструкция по быстрому переносу **состояния platform-блокчейна (L2)** с уже
синхронизированной ноды на новую, чтобы **не ждать долгую синхронизацию с нуля**.

Используется скрипт [`state_backup.sh`](./state_backup.sh) (экспорт/импорт docker-томов
dashmate через временный контейнер `busybox`).

---

## Когда это нужно

- На **server1** нода Dash Platform (dashmate) уже полностью синхронизирована.
- На **server2** поднята нода (Evolution fullnode): **Core (L1) синхронизирован**,
  а **Platform (L2) на 0%** и синкается крайне медленно.
- Нужно «подложить» server2 готовый platform-state с server1.

---

## Что переносится, а что нет

Скрипт копирует **только данные блокчейна (chain state)** — они одинаковы для всех
нод сети и **не привязаны к ключам**:

| Том / данные | Переносится |
|--------------|-------------|
| `*_drive_abci_data` (state Drive) | да (`--component abci`) |
| `*_drive_tenderdash` → `data/blockstore.db`, `state.db`, `evidence.db`, `tx_index.db` | да (`--component tenderdash`) |

**НЕ трогается** (остаётся родным у server2):

- `priv_validator_key.json`, `node_key.json` — ключи ноды/валидатора
- `data/priv_validator_state.json`, `cs.wal`, `peerstore.db` — локальное состояние ноды
- `~/.dashmate/config.json` — конфиг
- Core (L1) данные

> Поэтому переносить state между двумя нодами **со своими ключами** безопасно:
> ключи и конфиг у каждого свои и не пересекаются. Обе ноды могут работать одновременно.

---

## Требования совместимости

Перед переносом убедитесь, что на обоих серверах совпадают:

1. **Версия dashmate** (`dashmate --version`) — например `3.0.1`.
2. **Сеть** — обе mainnet (или обе testnet).
3. Желательно одинаковый `COMPOSE_PROJECT_NAME` не обязателен — скрипт сам
   вычисляет имя тома из локального конфига каждого сервера.

Проверка:

```bash
ssh mno@<server> 'dashmate --version; \
  grep -o "\"defaultConfigName\"[^,]*" ~/.dashmate/config.json; \
  dashmate config envs --config mainnet | grep COMPOSE_PROJECT_NAME'
```

---

## Подготовка (один раз на каждом сервере)

Отдельная подготовка конфига **не требуется**: исправленный `state_backup.sh`
сам определяет имя конфига — читает `defaultConfigName` напрямую из
`~/.dashmate/config.json`, а если не найдёт, использует `mainnet`. После обычного
`dashmate setup` поле уже проставлено, проверить можно так:

```bash
grep -o '"defaultConfigName"[[:space:]]*:[[:space:]]*"[^"]*"' ~/.dashmate/config.json \
  | head -1 | sed 's/.*"\([^"]*\)"[[:space:]]*$/\1/'
# → mainnet
```

> **Необязательно (только как фикс).** Если поле `defaultConfigName` отсутствует
> или равно `undefined`/`null`, можно явно задать дефолт:
>
> ```bash
> dashmate config default mainnet
> ```
>
> Эта команда меняет только указатель дефолтного конфига (поле `defaultConfigName`),
> **не трогает** ключи/порты/сертификаты и **не перезапускает** ноду — безопасна на
> рабочем узле. Если `mainnet` уже дефолт, она идемпотентна. В dashmate 3.x
> `dashmate config default` **без аргумента** не печатает дефолт, а падает с
> `ConfigIsNotPresentError: Config with name 'undefined'` — поэтому имя указываем явно.

Убедитесь, что скрипт лежит на сервере и исполняемый:

```bash
scp state_backup.sh mno@<server>:~/bin/state_backup.sh
ssh mno@<server> 'chmod +x ~/bin/state_backup.sh'
```

> **Важно:** при запуске через неинтерактивный SSH каталог `~/bin` может быть **не
> в `PATH`**. Запускайте по полному пути: `~/bin/state_backup.sh ...`

---

## Шаг 1 — экспорт state на server1

Рекомендуется остановить ноду, чтобы данные были консистентны:

```bash
ssh mno@<server1>
cd ~
dashmate stop                                  # консистентный снимок
~/bin/state_backup.sh export --component abci
~/bin/state_backup.sh export --component tenderdash
dashmate start                                 # можно поднять обратно
```

Получите два архива в `~`:

```
drive_abci_state_<timestamp>.tar.gz
tenderdash_state_<timestamp>.tar.gz
```

> Исправленный скрипт **упадёт с ошибкой**, если том не найден или пуст, — это
> защита от молчаливого создания пустого архива (старая версия из-за бага с
> конфигом могла создать «пустышку»).

### Проверка, что архивы не пустые

```bash
ls -la ~/drive_abci_state_*.tar.gz ~/tenderdash_state_*.tar.gz   # размеры в сотни МБ
tar tzf ~/drive_abci_state_<ts>.tar.gz | head      # должны быть MANIFEST, LOG, checkpoints/...
tar tzf ~/tenderdash_state_<ts>.tar.gz | head      # должны быть data/blockstore.db/... и т.д.
```

---

## Шаг 2 — перенос архивов на server2

Вариант А — потоком server1 → server2 через промежуточную машину с SSH к обоим
(без записи архива на диск посредника):

```bash
SRC=mno@<server1>; DST=mno@<server2>
for F in drive_abci_state_<ts>.tar.gz tenderdash_state_<ts>.tar.gz; do
  ssh "$SRC" "cat ~/$F" | ssh "$DST" "cat > ~/$F"
done
ssh "$DST" 'ls -la ~/*_state_*.tar.gz'        # сверить размеры с источником
```

Вариант Б — обычный `scp` (через локальную машину или напрямую):

```bash
scp mno@<server1>:~/drive_abci_state_<ts>.tar.gz   mno@<server2>:~/
scp mno@<server1>:~/tenderdash_state_<ts>.tar.gz   mno@<server2>:~/
```

---

## Шаг 3 — импорт на server2

> ⚠️ Импорт **затирает** platform-тома server2. Это и есть цель (там был пустой
> state 0%). Ключи/конфиг/Core не трогаются.

```bash
ssh mno@<server2>
cd ~
dashmate stop

~/bin/state_backup.sh import ~/drive_abci_state_<ts>.tar.gz   --component abci
~/bin/state_backup.sh import ~/tenderdash_state_<ts>.tar.gz   --component tenderdash

dashmate start
```

---

## Шаг 4 — проверка

Дайте ноде ~1–3 минуты подняться (Core RPC → Drive → Tenderdash) и проверьте:

```bash
ssh mno@<server2> 'dashmate status platform | \
  grep -Ei "Service Status|Block height|Peer count|Platform Activation"'
```

Признаки успеха:

- `Tenderdash Service Status: up`, `Drive Service Status: up`
- `Block height` совпадает с уровнем архива и растёт
- `Peer count` > 0

Финальная проверка, что досинхронизация завершена:

```bash
ssh mno@<server2> 'docker exec $(docker ps --format "{{.Names}}" | grep drive_tenderdash) \
  wget -qO- http://127.0.0.1:26657/status | grep -o "\"catching_up\":[^,]*"'
# должно быть: "catching_up":false
```

---

## Шаг 5 — уборка (опционально)

Когда убедились, что нода синкается, можно удалить архивы (~668 МБ каждая копия):

```bash
ssh mno@<server1> 'rm -f ~/drive_abci_state_<ts>.tar.gz ~/tenderdash_state_<ts>.tar.gz'
ssh mno@<server2> 'rm -f ~/drive_abci_state_<ts>.tar.gz ~/tenderdash_state_<ts>.tar.gz'
```

---

## Типичные проблемы

| Симптом | Причина | Решение |
|---------|---------|---------|
| `ConfigIsNotPresentError: Config with name 'undefined'` | `dashmate config default` без аргумента в dashmate 3.x не печатает дефолт | скрипт сам читает конфиг из `config.json` и не вызывает эту команду; при пустом/`undefined` дефолте — один раз `dashmate config default mainnet` (безопасно для рабочей ноды) |
| Архив создался, но он крошечный (КБ) | старый скрипт не вычислил `COMPOSE_PROJECT_NAME`, взял пустой том | обновить `state_backup.sh` (есть проверка `require_nonempty_volume`) |
| `state_backup.sh: command not found` по SSH | `~/bin` не в `PATH` в неинтерактивном SSH | запускать по полному пути `~/bin/state_backup.sh` |
| Статус долго `n/a` после `dashmate start` | штатный порядок старта: Drive ждёт Core RPC, Tenderdash ждёт Drive | подождать 1–3 минуты, перепроверить |
| `busybox:1.36` тянется при первом запуске | образ не закэширован | нормально, скачается автоматически |

---

## Справка: пример реального переноса

- **server1 (источник):** `mno@77.237.245.19` (testvps20), dashmate 3.0.1, mainnet
- **server2 (цель):** `mno@37.60.251.14`, dashmate 3.0.1, mainnet, Core синхронизирован, Platform 0%
- Архивы: `drive_abci_state_*.tar.gz` (~137 МБ), `tenderdash_state_*.tar.gz` (~531 МБ)
- Результат: после импорта нода стартовала на высоте **375453**, `catching_up: false`,
  Platform Activation — Activated. Миграция успешна.

---

# Полный бэкап, включая Core (`state_backup_full.sh`)

```
┌────────────────────────────────────────────────┐
│ БЛОК 2 — Полный бэкап, включая Core (L1)         │
│ скрипт: state_backup_full.sh                     │
└────────────────────────────────────────────────┘
```

**Скрипт:** [`state_backup_full.sh`](https://github.com/sibTamias/platform-migration-scripts/blob/master/state_backup_full.sh)

```bash
BASE=https://raw.githubusercontent.com/sibTamias/platform-migration-scripts/master
curl -fsSL -o ~/bin/state_backup_full.sh "$BASE/state_backup_full.sh"
chmod +x ~/bin/state_backup_full.sh
```

**Вариант 1.** Переносит: `core` (L1) + `abci` + `tenderdash` (L2) — весь узел. Метод: **tar-архивы** (общий префикс).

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

**Вариант 2.** Переносит: только `core` (L1). Метод: **tar-архив** (десятки ГБ).

```bash
# server1/server2 — как в Варианте 1
ssh mno@$server1 'dashmate stop && \
  ~/bin/state_backup_full.sh export --component core ~/core.tar.gz && dashmate start'
ssh mno@$server1 "rsync -a --info=progress2 ~/core.tar.gz mno@$server2:~/"
ssh mno@$server2 'dashmate stop && \
  ~/bin/state_backup_full.sh import ~/core.tar.gz --component core && dashmate start'
```

**Вариант 3.** Переносит: только `abci`. Метод: **tar-архив**.

```bash
# server1/server2 — как в Варианте 1
ssh mno@$server1 'dashmate stop && \
  ~/bin/state_backup_full.sh export --component abci ~/abci.tar.gz && dashmate start'
ssh mno@$server1 "rsync -a ~/abci.tar.gz mno@$server2:~/"
ssh mno@$server2 'dashmate stop && \
  ~/bin/state_backup_full.sh import ~/abci.tar.gz --component abci && dashmate start'
```

**Вариант 4.** Переносит: только `tenderdash`. Метод: **tar-архив**.

```bash
# server1/server2 — как в Варианте 1
ssh mno@$server1 'dashmate stop && \
  ~/bin/state_backup_full.sh export --component tenderdash ~/tenderdash.tar.gz && dashmate start'
ssh mno@$server1 "rsync -a ~/tenderdash.tar.gz mno@$server2:~/"
ssh mno@$server2 'dashmate stop && \
  ~/bin/state_backup_full.sh import ~/tenderdash.tar.gz --component tenderdash && dashmate start'
```

---

Базовый `state_backup.sh` переносит только `abci` и `tenderdash`. Если нужен
**полный снимок ноды вместе с Core (L1)** — используйте
[`state_backup_full.sh`](./state_backup_full.sh): то же tar-архивирование томов,
плюс компонент `core` и режим `full` (core + abci + tenderdash).

## CLI
```
state_backup_full.sh export|import --component core|abci|tenderdash|full [archive|prefix] [config]
```

| Компонент | Что архивирует |
|-----------|----------------|
| `core` | весь том `*_core_data` (L1-блокчейн, **десятки ГБ**) |
| `abci` | том `*_drive_abci_data` |
| `tenderdash` | только `blockstore/state/evidence/tx_index` (локальные `cs.wal`/`priv_validator_state` сохраняются) |
| `full` | core + abci + tenderdash с общим префиксом имён |

## Пример: полный бэкап и восстановление
```bash
# СНАЧАЛА остановить ноду (особенно для core — горячая копия 50+ ГБ рискованна)
dashmate stop

# export full -> три архива по префиксу
~/bin/state_backup_full.sh export --component full ~/backup/node1
#  → ~/backup/node1_core.tar.gz, node1_drive_abci.tar.gz, node1_tenderdash.tar.gz

dashmate start

# на целевом хосте: импорт по тому же префиксу
~/bin/state_backup_full.sh import ~/backup/node1 --component full
```

Только Core:
```bash
dashmate stop
~/bin/state_backup_full.sh export --component core
dashmate start
```

## Защиты и нюансы
- Перед export проверяется, что том существует и **не пуст** (`require_nonempty_volume`).
- При запущенных контейнерах печатает `WARNING` — для консистентного снимка нужен `dashmate stop`.
- Размер: `core` ~50+ ГБ, архив десятки ГБ — экспорт/перенос долгий (для core часто
  удобнее rsync, см. ниже).
- `core` может содержать `wallet.dat` — **не импортируйте core на ноду с другими
  ключами** (исключить: `CORE_RSYNC_EXCLUDES` неприменимо к tar; вручную не переносить core).
- Env-переопределения: `CORE_VOLUME_SUFFIX`, `ABCI_VOLUME_SUFFIX`,
  `TENDERDASH_VOLUME_SUFFIX`, `BUSYBOX_IMG`, `DASHMATE_BIN`.

---

# Альтернатива: перенос через rsync (`state_sync_full.sh`)

```
┌────────────────────────────────────────────────┐
│ БЛОК 3 — Альтернатива: перенос через rsync       │
│ скрипт: state_sync_full.sh                       │
└────────────────────────────────────────────────┘
```

**Скрипт:** [`state_sync_full.sh`](https://github.com/sibTamias/platform-migration-scripts/blob/master/state_sync_full.sh)

```bash
BASE=https://raw.githubusercontent.com/sibTamias/platform-migration-scripts/master
curl -fsSL -o ~/bin/state_sync_full.sh "$BASE/state_sync_full.sh"
chmod +x ~/bin/state_sync_full.sh
```

**Вариант 1.** Переносит: `core` (L1) + `abci` + `tenderdash` (L2) — весь узел. Метод: **прямой rsync** томов (без архивов). Запускается **на server1**.

```bash
# запускать на server1 (источнике):
server2="ip"   # цель

~/bin/state_sync_full.sh --component full --to mno@$server2 --live
~/bin/state_sync_full.sh --component full --to mno@$server2
```

**Вариант 2.** Переносит: только `core` (L1). Метод: **прямой rsync**.

```bash
# на server1; server2 — как в Варианте 1
~/bin/state_sync_full.sh --component core --to mno@$server2 --live
~/bin/state_sync_full.sh --component core --to mno@$server2
```

**Вариант 3.** Переносит: только `abci` или только `tenderdash`. Метод: **прямой rsync**.

```bash
# на server1; server2 — как в Варианте 1
~/bin/state_sync_full.sh --component abci       --to mno@$server2
~/bin/state_sync_full.sh --component tenderdash --to mno@$server2
```

---

Вместо tar-архивов можно синхронизировать тома **напрямую по rsync** скриптом
[`state_sync_full.sh`](./state_sync_full.sh). Инкрементально, возобновляемо, без
места под архив — особенно полезно для `core` (~54 ГБ) и поддерживает `full`
(core + abci + tenderdash).

## Модель
- Запуск **на source-сервере**, push → target.
- Доступ к данным тома (`/var/lib/docker/volumes/<vol>/_data`) — через `sudo`.
- Удалённый `sudo` **без NOPASSWD**: используется `PKI_SUDO_PASS` из `~/.zevo.env`
  через временный `SUDO_ASKPASS`-wrapper и `--rsync-path` (как в `rsyncDownloadL1`
  из evo-node-deploy/zevo.sh).
- SSH-вызовы мультиплексируются (`ControlMaster`), чтобы не ловить троттлинг sshd.

## Предусловия
- SSH-ключ **source → target** работает (`ssh mno@TARGET "echo OK"`).
  - Локальный rsync идёт под `sudo` (root), поэтому его дочерний ssh использует
    ключ через `-i` (скрипт сам подставляет `~/.ssh/id_ed25519[_mesh]` вызывающего
    пользователя).
- На **обоих** хостах есть `~/.zevo.env` с `PKI_SUDO_PASS`.

## CLI
```
state_sync_full.sh --component core|abci|tenderdash|full --to mno@TARGET \
    [--config NAME] [--live] [--no-start-source]
```
- `--live` — без остановки нод (предварительный «прогрев» большого core; копия
  при этом **не консистентна**).
- по умолчанию — консистентный режим: `dashmate stop` на обоих → rsync →
  `dashmate start`.

## Рекомендуемый порядок для большого `core`
```bash
# 1) Пред-синк вживую (можно повторять, ускоряет финальный проход) — на source:
~/bin/state_sync_full.sh --component full --to mno@TARGET --live

# 2) Финальный консистентный проход (короткая дельта, ноды останавливаются):
~/bin/state_sync_full.sh --component full --to mno@TARGET
```

## Безопасная проверка без записи
```bash
RSYNC_OPTS_BASE="-aH --numeric-ids --partial --dry-run --stats" \
  ~/bin/state_sync_full.sh --component full --to mno@TARGET --live
```
Покажет план переноса (сколько файлов/байт) по всем компонентам, ничего не записывая.

## Нюансы
- `core` может содержать `wallet.dat` — на ноду с другими ключами L1 обычно не льют;
  исключить: `CORE_RSYNC_EXCLUDES="wallet.dat wallets"`.
- `tenderdash` синхронизируется **селективно** (только `blockstore.db`, `state.db`,
  `evidence.db`, `tx_index.db`), локальные `cs.wal`, `priv_validator_state.json`,
  `peerstore.db` не трогаются.
- Имена томов на обоих хостах должны совпадать (общий `COMPOSE_PROJECT_NAME`).

## Типичные проблемы (rsync)

| Симптом | Причина | Решение |
|---------|---------|---------|
| `Permission denied (publickey)` внутри rsync | rsync под `sudo` → ssh от root без ключа | скрипт добавляет `-i <ключ mno>`; проверьте `SSH_IDENTITY` |
| `Connection refused` / «volume not found» на части вызовов | троттлинг sshd (MaxStartups/fail2ban) от множества SSH | включено `ControlMaster` (мультиплексирование) + retry |
| запрос пароля sudo на удалённой стороне | нет `PKI_SUDO_PASS` в `~/.zevo.env` на target | добавить `PKI_SUDO_PASS` в `~/.zevo.env` на обоих хостах |
| `Platform Status: error`, `peerstore.db: permission denied` | после rsync каталог `data/` на tenderdash-томе root-owned | в актуальном скрипте: `chown 100:1000` после sync tenderdash |

## Очистка server2 вручную (на цели, `mno@server2`)

Перед «чистым» переносом с нуля (как в тестах) или если нужно гарантированно
затереть старые данные на цели:

```bash
# 1) остановить ноду
dashmate stop --force

# 2) очистить 3 тома (включая dotfiles в core)
for v in core_data drive_abci_data drive_tenderdash; do
  vn="dashmate_7f6222c5_mainnet_$v"   # если другой project — подставь свой
  docker run --rm -v "$vn:/data" busybox:1.36 sh -c \
    'cd /data && for e in * .[!.]* ..?*; do [ -e "$e" ] && rm -rf "$e"; done; true'
  docker run --rm -v "$vn:/d:ro" busybox:1.36 du -sh /d
done
```

**Проверка:** каждый том ~**4.0K**. Контейнеры dashmate не должны быть запущены.

Если имя проекта не `dashmate_7f6222c5_mainnet`, узнай так:

```bash
docker volume ls | grep -E 'core_data|drive_abci|drive_tenderdash'
```

> **Конфиг и ключи не трогаются:** очистка затрагивает только три Docker-тома
> (данные блокчейна). `~/.dashmate/config.json`, ключи, сертификаты, `~/.zevo.env`,
> SSH и `~/bin/` остаются без изменений.

> Скрипт rsync всегда использует **`--delete`** на цели (лишние файлы в томах
> удаляются). Отдельно передавать `--delete` в CLI не нужно — он зашит в
> `state_sync_full.sh`.

## Кто останавливает / запускает dashmate

| Прогон | Stop | Start после sync |
|--------|------|------------------|
| **`--live`** | **Нет** — обе ноды работают | **Нет** — скрипт не трогает start/stop |
| **без `--live`** | **Да** — stop на источнике и цели | **Да** — start на обеих (если не `--no-start-source`) |

**Первый прогон (`--live`):** dashmate **не остановит**. Нода на server1 и server2
продолжают работать; копия **неконсistentна** — это нормально для прогрева.

**Второй прогон (без `--live`):** скрипт **сам** сделает `dashmate stop` → rsync →
`dashmate start` на обеих машинах. Вручную stop/start **не нужен**, если только не
нужен `--no-start-source` (оставить источник остановленным).

## Как запускать (на server1, источник)

```bash
server2="37.60.235.215"   # IP цели

# прогрев, ~40 мин, простоя нет
~/bin/state_sync_full.sh --component full --to mno@$server2 --live

# финал: stop → дельта → start на обеих
~/bin/state_sync_full.sh --component full --to mno@$server2
```

**Замер времени (опционально):**

```bash
time ~/bin/state_sync_full.sh --component full --to mno@$server2 --live 2>&1 | tee ~/rsync_live.log
time ~/bin/state_sync_full.sh --component full --to mno@$server2       2>&1 | tee ~/rsync_final.log
```

## Перед первым запуском

- На **server1** в `~/bin/state_sync_full.sh` — актуальная версия (в т.ч. `chown 100:1000` для tenderdash после rsync).
- SSH-ключ **server1 → server2**, `PKI_SUDO_PASS` в `~/.zevo.env` на **обоих**.
- Холодный полный перенос с нуля (без предварительного `--live`) даёт простой на источнике **~40–45 мин**; с `--live` + финальный проход простой обычно **короче** (только дельта).

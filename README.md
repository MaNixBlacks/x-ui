# X-UI (`MaNixBlacks/x-ui`)

<p>
  <a href="https://github.com/MaNixBlacks/x-ui/releases/latest"><img src="https://img.shields.io/github/v/release/MaNixBlacks/x-ui" alt="Release"></a>
  <a href="https://github.com/MaNixBlacks/x-ui/actions"><img src="https://img.shields.io/github/actions/workflow/status/MaNixBlacks/x-ui/release.yml" alt="Build"></a>
  <a href="https://www.gnu.org/licenses/gpl-3.0.en.html"><img src="https://img.shields.io/badge/license-GPL%20V3-blue.svg" alt="License"></a>
</p>

## О проекте и зачем он нужен

Кастомная сборка панели **3X-UI** со встроенным пропатченным **Xray-core `v26.12.22` (`Karing Compatible`)**, рассчитанная на стабильную работу со **100 000–200 000+ пользователей на одном сервере** исключительно на базе **PostgreSQL**.

**Зачем сделан этот форк:**
- **Быстрая работа на 100k–200k+ клиентах (`O(1)` без JSON-блоба):** устранена главная проблема оригинального 3X-UI (`#7207`), когда при каждом добавлении, изменении, удалении клиента или тике трафика переписывался массив `clients` в `inbounds.settings` размером 40–80 МБ. Все операции выполняются напрямую по нормализованным таблицам PostgreSQL с частичными индексами и батчевым обновлением трафика.
- **Пропатченный Xray-core `v26.12.22`:** сохранена поддержка старых клиентов Karing/sing-box (`X25519`) без отключения `X25519MLKEM768` и криптографической проверки REALITY, а также исправлены баги `padding: -4` (`#7243`) и `tls: bad record MAC` в `xtls-rprx-vision` (`#6794`).
- **Только PostgreSQL + автотюнинг:** инсталлятор и апдейтер автоматически настраивают PostgreSQL под объём RAM сервера, а при обновлении старых серверов на SQLite выполняют перенос в PostgreSQL с бэкапом и откатом при ошибке.
- **Полная автономность:** панель, Xray и базы GeoIP/GeoSite загружаются только из `MaNixBlacks/x-ui` с проверкой SHA-256.
- **Без лишнего:** удалены спонсоры, встроенный сервер/страницы подписок и Dependabot. Одиночные ссылки ключей (`vless://...` + QR), поле `subId` и оба API (`/panel/api/clients/*` и `/panel/api/inbounds/*Client`) полностью сохранены.

---

## Установка и обновление

Поддерживаемые архитектуры: **`linux/amd64`**, **`linux/arm64`**.

### Чистая установка (всегда последняя версия + PostgreSQL)

```bash
bash <(curl -Ls https://raw.githubusercontent.com/MaNixBlacks/x-ui/main/install.sh)
```

Установщик автоматически скачает последний релиз, проверит контрольную сумму SHA-256, установит и настроит локальный PostgreSQL (или подключится к внешнему, если задан `XUI_DB_DSN`), применит тюнинг `/etc/postgresql/*/main/conf.d/99-xui-tuning.conf` и сгенерирует данные для входа.

### Обновление существующего сервера (всегда до последней версии)

```bash
bash <(curl -Ls https://raw.githubusercontent.com/MaNixBlacks/x-ui/main/update.sh)
```

Что делает `update.sh`:
- Если сервер ещё на **SQLite** — создаёт резервные копии `/etc/x-ui/x-ui.db` и `/etc/default/x-ui`, устанавливает и тюнит локальный PostgreSQL, переносит базу через `x-ui migrate-db` (при любой ошибке откатывается назад на SQLite), переключает панель на PostgreSQL и запускает `x-ui migrate`.
- Если сервер уже на **PostgreSQL** — применяет/обновляет `99-xui-tuning.conf`, обновляет бинарники и прогоняет `x-ui migrate` (индексы + очистка старого JSON-блоба `settings.clients`).

### Установка конкретной версии (опционально)

```bash
bash <(curl -Ls https://raw.githubusercontent.com/MaNixBlacks/x-ui/main/install.sh) v3.13.3
```

### После установки

- Меню управления в консоли: `x-ui`
- Проверка встроенного Xray: `/usr/local/x-ui/bin/xray-linux-amd64 version` → `Xray 26.12.22 (Xray-core v26.12.22 Karing Compatible)`
- Основные параметры в `/etc/default/x-ui`:

| Переменная | По умолчанию | Назначение |
| --- | --- | --- |
| `XUI_DB_TYPE` | `postgres` | Драйвер БД (используется только PostgreSQL) |
| `XUI_DB_DSN` | *(авто)* | Строка подключения к локальному или внешнему PostgreSQL |
| `XUI_DB_MAX_OPEN_CONNS` / `XUI_DB_MAX_IDLE_CONNS` | `32` / `32` | Размер пула соединений PostgreSQL |
| `XUI_TRAFFIC_POLL_INTERVAL` | `10s` | Интервал опроса трафика Xray gRPC (`5s`..`10m`) |

---

## История изменений

### `2026-12-27 16:38 (UTC+3)` — Релиз [`v3.13.3`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.3) — Исправление паники `x-ui migrate` на blobless PostgreSQL
- Устранён `SIGSEGV` (`nil pointer dereference` в `ListForInbound`) при повторном запуске `x-ui migrate` / `update.sh` на серверах, где `inbounds.settings` уже переведён в blobless (`"clients": []`): внутри `openPanelDatabase` миграция выполняется до публикации глобального `database.GetDB()`.
- В `migrationRequirements(tx)` добавлен быстрый путь для blobless-инбаундов: вместо загрузки 100k–200k клиентов в память, 200k `SELECT COUNT(*)` и повторного `SyncInbound` недостающие строки `client_traffics` досоздаются одним SQL-запросом `INSERT ... SELECT ... NOT EXISTS ... ON CONFLICT (email) DO NOTHING`, а `testseed` для Vision VLESS проверяется через `client_inbounds`.
- Для legacy-инбаундов при первой миграции также убран N+1 цикл `COUNT(*)` (заменён на батч `WHERE email IN ?`) и убран вызов `database.GetDB()`.
- Добавлен регрессионный CI-тест `TestBloblessMigrateOnNilPublishedDB` (в отдельном процессе `go test`, где `database.GetDB() == nil`) и замер `migrate_50k` на живом PostgreSQL 17.

### `2026-12-27 16:23 (UTC+3)` — Релиз [`v3.13.2`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.2) — Исправление списка версий Xray
- Исправлено окно **«Обновления Xray»** (`GET /panel/api/server/getXrayVersion`, `POST /panel/api/server/installXray/:version` и `VersionModal.tsx`):
  - Вместо тегов панели (`v3.13.1`, `v3.13.0`) теперь извлекаются и дедуплицируются реальные версии нашего кастомного Xray (`v26.12.22`, а в будущем — любые новые сборки Xray из релизов `MaNixBlacks/x-ui` или отдельных тегов `xray-vX.Y.Z`).
  - Активная радиокнопка корректно совпадает с текущей запущенной версией Xray (`v26.12.22`), а если локально установлена другая сборка — она также отображается как текущая.
  - Установка выбранной версии Xray автоматически сопоставляет `v26.12.22` → самый свежий релиз-тег `MaNixBlacks/x-ui` с архивом `Xray-linux-*.zip` и проверкой `.dgst` SHA-256.
- Исправлена генерация release notes в `.github/workflows/release.yml` (динамический тег релиза вместо жёстко прописанного `v3.13.0`) и добавлен unit-тест `TestGetXrayVersionsCatalogAndResolution` + прогон `TestUpdateXray` в CI.

### `2026-12-27 16:07 (UTC+3)` — Документация (`main`)
- Переработана главная страница `README.md`: добавлены мини-инструкция о назначении проекта, актуальные команды установки/обновления и хронология изменений.
- Удалены устаревшие многоязычные upstream-файлы `README.*.md`.

### `2026-12-27 15:59 (UTC+3)` — Релиз [`v3.13.1`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.1) — O(1) Blobless PostgreSQL Edition
- **Истинное `O(1)` хранение клиентов без JSON-блоба `inbounds.settings`:**
  - Для локальных Xray-протоколов (`vless`, `vmess`, `trojan`, `shadowsocks`, `hysteria`, `masque`) единственным источником правды стали таблицы `clients`, `client_inbounds`, `client_traffics`; в `inbounds.settings` хранится `"clients": []`.
  - Переведены на `O(1)` все операции CRUD и bulk-API (нового `/panel/api/clients/*` и legacy `/panel/api/inbounds/*Client`), сохранение настроек инбаунда, сброс/отключение/автопродление трафика и чтение runtime-конфигов.
  - Добавлена автоматическая идемпотентная миграция `MigrateBloblessInboundSettingsOn` при старте и в `x-ui migrate`.
  - Удалён синхронный `O(N)` orphan-скан из `removeClientsFast`; для `bin/config.json` используется компактный `json.Marshal`.
  - Протоколы `WireGuard`, `AmneziaWG`, `MTProto`, `TUIC` и удалённые ноды сохраняют прежний формат.
- **Ускорение тиков трафика, индексы и таймауты PostgreSQL:**
  - Батч-обновление трафика через `UPDATE ... FROM jsonb_to_recordset(...)` (по 500 строк за запрос) и 1-запросная проверка отложенного старта (`WHERE expiry_time < 0`).
  - Добавлены частичные индексы (`idx_ct_delayed_expiry`, `idx_ct_active_expiry`, `idx_ct_active_total`, `idx_ci_inbound_client`), `fillfactor=70`, агрессивный `autovacuum`, `PrepareStmt: true`, пул `32/32`.
  - Интервал опроса трафика Xray по умолчанию `10s` (`XUI_TRAFFIC_POLL_INTERVAL`), увеличены таймауты (`ReadTimeout=60s`, `WriteTimeout=120s`, `trafficWriterSubmitTimeout=30s`), добавлен лог медленных операций `[SLOW_OP]` (≥ 500 ms).
- **Замеры в CI на живом PostgreSQL 17 (50 000 клиентов в одном VLESS inbound):**
  - создание клиента `32 ms`, обновление `18 ms`, удаление `59 ms`, сохранение inbound `9 ms`, тик трафика (1 500 активных + 48 500 idle) `204 ms`.
- **PostgreSQL-only установка и автоперенос с SQLite:**
  - `install.sh` всегда ставит и тюнит PostgreSQL (`99-xui-tuning.conf`, `synchronous_commit = off`, параметры памяти от RAM).
  - `update.sh` автоматически переносит существующие SQLite-серверы на PostgreSQL с резервной копией и откатом при ошибке.
- **Очистка от лишнего:**
  - Полностью удалены спонсоры (backend + UI), сервер/страницы/настройки подписок (`subServer`, `RemoteRoutingJob`, `subpage.html`) и `.github/dependabot.yml`.
  - Сохранены одиночные ключи (`vless://...` + QR) и поле `subId` в БД/API.

### `2026-12-27 15:18 (UTC+3)` — Релиз [`v3.13.0`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0) — Базовый кастомный релиз с Xray `v26.12.22`
- Импортирован официальный `MHSanaei/3x-ui v3.13.0` (`522ad1e4b1da`).
- Настроена сборка кастомного **Xray-core `v26.12.22` (`Karing Compatible`)** из официальных исходников + 4 патча в [`xray-patches/`](xray-patches/):
  - `01-reality-allow-classic-x25519-karing-compat.patch` — обратная совместимость REALITY с `X25519` для старых клиентов Karing/sing-box при сохранении `X25519MLKEM768` и полной криптографической проверки;
  - `02-reality-remove-servername-ack-padding-fix.patch` — удаление `serverNameAck` в REALITY (фикс `padding: -4`, `XTLS/Xray-core#7243`);
  - `04-xray-core-local-reality-and-build-id.patch` — локальный модуль REALITY и идентификатор сборки;
  - `05-xray-core-vision-suppress-closenotify-on-direct-cmd.patch` — подавление внешнего `close_notify` в `xtls-rprx-vision` на коротких TLS 1.3 ответах (фикс `tls: bad record MAC`, `XTLS/Xray-core#6794`).
- Все обновления панели, Xray и GeoIP/GeoSite переведены исключительно на `MaNixBlacks/x-ui` с проверкой SHA-256 и автоматической установкой `releases/latest`.
- Настроена CI-сборка для `linux/amd64` и `linux/arm64`.

Подробный технический список изменений также ведётся в [`CUSTOMIZATIONS.md`](CUSTOMIZATIONS.md).

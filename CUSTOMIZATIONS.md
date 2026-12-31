# Кастомизации `MaNixBlacks/x-ui` (поверх `MHSanaei/3x-ui`)

Этот файл фиксирует все изменения нашего форка относительно официального `MHSanaei/3x-ui` и обновляется в каждом релизе.

---

## `2026-12-31 11:45 (UTC+3)` — `v3.13.5.0` — Слияние с `MHSanaei/3x-ui v3.13.5` + апгрейд `Xray-core v26.12.31+singbox`

- **База панели обновлена с `3X-UI v3.13.0` → `v3.13.5` (`internal/config/version = 3.13.5.0`):**
  - Влиты все исправления и функции `v3.13.1..v3.13.5` (мульти-нодная консистентность, `CollectOutgoingCore` при остановке Xray, очистка осиротевших процессов ядра, `RunningAmneziaWGOutbounds` + кэш `currentOutboundReach`, `ip_ssl_refresh_runner` в `install.sh`/`update.sh`/`x-ui.sh`, CLI/systemd-обслуживание PostgreSQL, VLESS 0-RTT/1-RTT шифрование, Happ proxy ping, детекция шаринга подписок, улучшения UI/валидации/IPv6/роутинга).
  - В каждом конфликтном узле сохранён наш более быстрый/надёжный вариант: blobless `O(1)` PostgreSQL (`client_bulk*`, `client_inbound_apply`, `inbound_summary` с `ObserveFolded`, `inbound_traffic` с `jsonb_to_recordset` + `#7804` scoped first-use + `EXISTS` в `autoRenewClients`, `inbound_badge_clients` с `buildInboundDisplayTrafficIndex`), `presenceCache` + idle fast-path в `node_traffic_sync_job.go` (`cleanups`) и `activeOutboundsSplitOn`, 4-значные версии + dev/channel хелперы (`version.go`), торрент-блокер + UI/API, `MaNixBlacks/x-ui` + прокси-фолбэк в `panel.go`/`server.go`/`install.sh`/`update.sh`/`x-ui.sh`, авто-PostgreSQL UTF8/55P03 и RPS/RFS/TCP-тюнинг.
- **Апгрейд встроенного `XTLS/Xray-core v26.12.22` → `v26.12.31` (`b1ed35b-karing-compat` / `-v3`):**
  - Все 4 патча REALITY (`01..03b`) и 23 патча Xray-core (`04..26`) перенесены и адаптированы на `v26.12.31` (нативный `net/http` HTTP/2 gRPC в патчах `15`/`17`, `userLevel` в 64-шардовом кэше роутера `21`, конкретный `*router.Context` в `12`, `common/websocket` в `13`, `session.OutboundFromContext` в `16`/`18`/`26`, `NewDialContext` в `22`, `TimeoutWrapperReader.Interrupt/Close` в `20`, `CopyRawConnIfExist` 4-arg в `08`, Go PGO `default.pgo` в CI).

---

## `2026-12-29 00:55 (UTC+3)` — `v3.13.0.15` — Торрент-блокер выкл. по умолчанию, выбор длительности, `/panel/api/xray/update` и фикс i18n `{count}`

- **По умолчанию `torrentBlockerMode = "off"`** (`setting.go`, `xray_perf.go`, `torrent_blocker.go`, `frontend/src/models/setting.ts`, `GeneralTab.tsx`).
- **`POST /panel/api/xray/update` (`xray_setting.go`):** поддержка необязательных form-полей `torrentBlockerMode` (`on`/`off`/`auto`) и `torrentBlockerDuration` (`30..86400` сек.), применяемых атомарно перед `RestartXray(false)`.
- **Выбор длительности в UI (`GeneralTab.tsx`):** выпадающий список пресетов (1/3/5/10/15/30 мин, 1/3/24 ч, по умолчанию 5 мин).
- **Фикс интерполяции (`en-US.json`, `ru-RU.json`, `TorrentBlockModal.tsx`):** `{{count}}`/`{{email}}` → `{count}`/`{email}` под `INTERPOLATION` (`prefix: '{', suffix: '}'`).

---

## `2026-12-28 20:25 (UTC+3)` — `v3.13.0.14` — Автоблокировка торрентов (BitTorrent) в Xray-core (`16`) + журнал, JSON API и UI

- **`xray-patches/16-xray-core-torrent-blocker-and-sniffers.patch` (`Xray-core`):**
  - `common/protocol/bittorrent/{bittorrent,dht,udp_tracker,bittorrent_test}.go`: 5 строгих протокольных снифферов (BEP 3 TCP handshake, BEP 3/48 HTTP tracker announce/scrape, BEP 5 Mainline DHT KRPC bencode, BEP 15 UDP tracker `0x41727101980`, BEP 29 hardened uTP `ST_SYN` с фильтрами TURN/DNS + `ST_DATA` BT handshake, BEP 14 LSD).
  - `common/torrentblocker/{blocker,blocker_test}.go`: 64-шардовый fail-safe in-memory бан-лист (`email → blockedUntilUnix`, fast-path из 2 atomic load), автоматическое снятие по времени (300с по умолчанию), пороги 1 hit / 2 hits за 30с для uTP `ST_SYN`, опциональный MSE/PE fanout-детектор (выкл. по умолчанию), кольцевой буфер на 200 событий и фоновый очиститель раз в 30с.
  - `proxy/vless/{validator,validator_test}.go`, `proxy/vless/inbound/inbound.go`: `MemoryValidator.KickUser(email)` (мгновенная отмена `UserContext` без удаления пользователя) + мгновенный отказ заблокированным пользователям сразу после аутентификации.
  - `app/dispatcher/{sniffer,default}.go`, `app/stats/command/command.go`: перехват BitTorrent-трафика с привязкой к `email` + loopback RPC `torrent_blocker>>>list[:N]`, `torrent_blocker>>>unblock>>><email>`, `torrent_blocker>>>clear` в `StatsService`.
- **X-UI бэкенд (`internal/database`, `internal/xray`, `internal/web`):**
  - `model.TorrentBlock` + `allModels()`/`migrationModels()`, `xray.Config.ExtraEnv` (с проверкой в `Equals` и `ComputeHotDiff`), `buildXrayChildEnv(extra...)`, `applyTorrentBlockerSettings` в `xray_perf.go` (режимы `auto`/`on`/`off`, гарантия `sniffing` при активности).
  - `internal/xray/api.go`, `internal/web/service/{xray,torrent_blocker,setting}.go`, `internal/web/job/xray_traffic_job.go`: gRPC-клиент, периодическая синхронизация в PostgreSQL (автоподчистка до 500 записей, дедупликация, сверка с живым Xray), JSON API `/panel/api/server/torrentBlocks`, `/unblock`, `/clear` и allowlist для `monitor`/`node-sync`/`node-admin` токенов.
- **X-UI фронтенд и переводы:**
  - `frontend/src/pages/index/{TorrentBlockModal.tsx,OverviewActionBar.tsx,IndexPage.tsx}`: кнопка «Торрент-блокировки» рядом с «Логи доступа» и модальное окно журнала с живым обратным отсчётом, фильтрацией, разблокировкой и экспортом JSON.
  - `frontend/src/{models,schemas}/setting.ts`, `frontend/src/pages/settings/GeneralTab.tsx`, `internal/web/translation/{en-US,ru-RU}.json`: настройки `torrentBlockerMode`, `torrentBlockerDuration`, `torrentBlockerFanoutEnable`, `torrentBlockerWhitelist`.

---

## `2026-12-28 16:40 (UTC+3)` — `v3.13.0.13` — Фикс накопления сокетов/RAM/CPU на VLESS gRPC (`15` + `03` + `gc_env`)

- **`xray-patches/15-xray-core-grpc-server-keepalive-and-readbuf.patch` (`Xray-core`):**
  - `transport/internet/grpc/hub.go` (+ `hub_keepalive_test.go`): серверные дефолты `keepalive.ServerParameters{MaxConnectionIdle: 5m, Time: 60s, Timeout: 30s}` (с уважением кастомных `IdleTimeout`/`HealthCheckTimeout`), `keepalive.EnforcementPolicy{MinTime: 10s, PermitWithoutStream: true}` и `grpc.ReadBufferSize(16 KiB)`.
- **`xray-patches/03-reality-loopback-template-cache-and-buffer-pool.patch` (`REALITY`):**
  - `loopback_cache.go` (+ `TestLoopbackHandshakeTimeoutOnStalledClient`): `15s` таймаут хендшейка (`ClientHello`/`ClientFinished` и захват шаблона) со сбросом дедлайна после хендшейка/перед fallback, без dial к локальному target для 0-байтовых зависших подключений.
- **X-UI (`internal/xray/gc_env.go`, `gc_env_test.go`):**
  - `GOMEMLIMIT` для серверов `>= 8 GiB` увеличен с `50%` до `65%` RAM (оставляя `35%` под ОС/сокеты/PostgreSQL/Caddy).

---

## `2026-12-28 15:45 (UTC+3)` — `main` (`install.sh` / `update.sh` / `x-ui.sh`) — Принудительная кодировка `UTF8` для PostgreSQL БД

- **`install.sh`, `update.sh`, `x-ui.sh`:**
  - `CREATE DATABASE "xui"` теперь всегда задаёт `ENCODING 'UTF8' LC_COLLATE 'C' LC_CTYPE 'C' TEMPLATE template0` (с фолбэком на `ENCODING 'UTF8' TEMPLATE template0`) и `ALTER DATABASE "xui" SET client_encoding TO 'UTF8'` — исправляет ошибку `pgx/v5` (`simple protocol queries must be run with client_encoding=UTF8`) на старых/минимальных серверах с кластером PostgreSQL в `SQL_ASCII` / `C`.
  - Если пустая БД `xui` уже успела создаться в не-`UTF8` кодировке при прошлой попытке, установщик автоматически пересоздаёт её в `UTF8` (непустую БД не трогает).

---

## `2026-12-28 12:55 (UTC+3)` — `main` (`install.sh` / `update.sh`) — Автотюнинг сетевых очередей RPS/RFS под любой сервер (2..256+ ядер)

- **`install.sh`, `update.sh` (`setup_network_rps`):**
  - Устанавливает и сразу запускает `/usr/local/bin/x-ui-tune-rps.sh` с автозапуском после перезагрузки (`x-ui-rps.service` на systemd / `/etc/local.d/x-ui-rps.start` на Alpine).
  - Корректно собирает Linux 32-битную hex-маску `bitmap_parse` с запятыми для любого числа ядер (`4` → `f`, `64` → `ffffffff,ffffffff`, `72` → `ff,ffffffff,ffffffff`, `128` → `ffffffff,ffffffff,ffffffff,ffffffff`) без 64-битного переполнения bash.
  - На многосокетных NUMA-серверах (например, 72/128 ядер) ограничивает RPS локальной NUMA-нодой сетевой карты (`/sys/class/net/<dev>/device/local_cpus`, без кросс-сокетных IPI), а если аппаратный RSS уже даёт `>= 1` RX-очереди на локальное ядро — не мешает ему.
  - Автоматически разворачивает `lower_*` для VLAN/bond/bridge и масштабирует RFS (`rps_sock_flow_entries` / `rps_flow_cnt`) до `262144` / `65536` (не уменьшая уже заданные большие значения и безопасно пропуская read-only контейнеры).

---

## `2026-12-28 12:20 (UTC+3)` — `v3.13.0.12` — Оптимизация CPU для 4-ядерных / 4 ГБ VPS и нод с локальным Caddy (`03` + `14` + `gc_env` + `xray_perf`)

- **`xray-patches/03-reality-loopback-template-cache-and-buffer-pool.patch` (`REALITY`):**
  - `loopback_cache.go` (+ `loopback_cache_test.go`), `tls.go`: 10-минутный кэш шаблона `ServerHello` и `handshakeLen[0..6]` (включая coalesced-режим Go/Caddy `handshakeLen[2] > 512`) для локальных loopback-таргетов (`127.0.0.1:*` / `[::1]:*` / Unix), с генерацией свежего `random`, `sessionId` и эфемерных ключей X25519/ML-KEM-768 на каждый хендшейк; живой прозрачный fallback на target для неавторизованных подключений; `sync.Pool` для 17 КБ буферов + стековые `[32]byte` + ленивый `RemoteAddr().String()`.
- **`xray-patches/14-xray-core-zero-alloc-online-map.patch` (`Xray-core`):**
  - `common/net/address.go`, `app/stats/online_map.go` (+ `online_map_test.go`), `app/dispatcher/default.go`: zero-alloc `net.NetipAddr` + `AddAddr`/`RemoveAddr` на `netip.Addr` вместо аллокации строки IP на каждом соединении.
- **X-UI (`internal/xray/gc_env.go`, `internal/web/service/xray_perf.go`):**
  - Порог `GOGC=400` снижен с `4 GiB` до `3 GiB` (учитывая резерв ядра на 4 ГБ VPS `~3.82 GiB`) с `GOMEMLIMIT=55%` (3–8 GiB) и `50%` (`≥8 GiB`).
  - `applyFreedomCachedDNS`: при `xrayDnsCacheEnable=true` выставляет `domainStrategy: "UseIPv4v6"` для `freedom`-аутбаундов без явной стратегии (убирает запросы в `systemd-resolved`).

---

## `2026-12-28 01:05 (UTC+3)` — `v3.13.0.11` — Возврат штатного сбора системной статистики и истории графиков

- **`internal/web/controller/server.go`, `internal/web/web.go`:** возвращён безусловный тик `RefreshStatus` + `XrayMetricsService.Sample` каждые **2с 24/7**, а также безусловные `RestoreSystemMetrics` при старте и `PersistSystemMetrics` (раз в минуту и на shutdown).
- **`internal/web/entity/entity.go`, `internal/web/service/{setting,xray_perf_test}.go`, `internal/web/translation/{en-US,ru-RU}.json`, `frontend/src/{models/setting,schemas/setting,pages/settings/GeneralTab}`:** полностью удалена настройка `metricsHistoryPersistEnable`.

---

## `2026-12-28 00:45 (UTC+3)` — `v3.13.0.10` — Zero-buffer idle ReadV, 64-шардовый VLESS validator, zero-reflection Addons и бэкпорты оптимизаций (`13` + `#7871`)

- **`xray-patches/13-xray-core-idle-readv-zero-alloc-vless-sniff-udp.patch`:**
  - `common/buf/buffer.go`, `readv_reader.go`, `readv_posix.go`, `readv_windows.go` (+ `readv_idle_test.go`): co-located `managedBuffer` slab pool для `buf.New()`/`Release()` + zero-alloc `Buffer.WriteString`; zero-buffer idle `ReadVReader` (`Jolymmiles/Xray-core` PR `#123`) — буферы выделяются только при готовности сокета внутри `rawConn.Read` и освобождаются при `EAGAIN`.
  - `proxy/vless/validator.go` (+ `validator_test.go`): 64-шардовый cache-line-padded `MemoryValidator`, `O(1)` `GetCount()` (`atomic.Int64`), zero-alloc ASCII `normalizeEmail`, сохранён ленивый `UserContext`.
  - `proxy/vless/encoding/addons.go` (+ `addons_test.go`): быстрый wire-кодер/декодер `Addons` для `xtls-rprx-vision` без protobuf-рефлексии (с проверкой UTF-8 и откатом на `proto.Unmarshal` для нестандартных тегов; отдельный экземпляр `*Addons` на вызов).
  - `app/dispatcher/default.go`, `proxy/vless/inbound/inbound.go`, `transport/internet/raw/{hub,dialer}.go`, `transport/internet/system_dialer.go`: предел 32 КБ на буферизацию sniffing (`Jolymmiles` PR `#88`), кэширование неизменяемого `sessionPolicy`, `log.GetSeverity()`-гарды на горячих `LogInfo`/`LogDebug`.
  - `proxy/freedom/freedom.go` (+ `packet_writer_test.go`), `proxy/vless/encryption/common.go`: zero-alloc кэш `(lastDest, lastAddr)` в `PacketWriter` (`Jolymmiles` PR `#111`), пул указателей `*[5+8192+16]byte` в `OutBytesPool` (`XTLS/Xray-core` PR `#7497`).
  - `common/geodata/ip_matcher.go` (+ `ip_matcher_single_test.go`): одноцикловый битовый fast-path для одиночных IPv4 CIDR + `ipx.Unmap()` для IPv4-mapped IPv6 (`Jolymmiles` PR `#112`).
  - `transport/internet/tls/config.go` + исходящие dialers (`raw`, `splithttp`, `websocket`, `grpc`, `httpupgrade`, `hysteria`, `kcp`, `masque`, `xdrive`, `finalmask/{realm,xdns}`): `GetClientTLSConfig` без серверных `GetCertificate` и утечки OCSP-горутин (`Jolymmiles` PR `#62`).
  - `app/dns/dns.go`, `app/dns/nameserver_local.go`, `infra/conf/socks.go`: бэкпорт апстрим-фиксов `XTLS/Xray-core` `#7752` (default `localhost` DNS init) и `#7775` (SOCKS UDP ASSOCIATE без паники при пустом `ip`).
- **X-UI (`MHSanaei/3x-ui` PR `#7871`):**
  - `internal/logger/coalescer.go` (+ `coalescer_test.go`), `internal/xray/library_log.go` (+ `library_log_test.go`), `main.go`: интеграция встроенных логов `xray-core` в `internal/logger` и схлопывание повторяющихся warning-сообщений (1 раз в 10 мин, lazy LRU без фоновых горутин).

---

## `2026-12-27 23:55 (UTC+3)` — `v3.13.0.9` — Глубокие hot-path оптимизации Xray-core (`12`) и экономия CPU/RAM на нодах X-UI

- **`xray-patches/12-xray-core-hotpath-copy-router-pipe-dns.patch`:**
  - `common/buf/copy.go`, `writer.go`, `readv_reader.go`: типизированные поля обработчиков вместо `[]dataHandler`/замыканий на каждом `buf.Copy`; кэшированный `readFn` в `ReadVReader`; удаление 3 `defer` и fast-path `len(mb)==1` в `BufferToBytesWriter.WriteMultiBuffer`.
  - `common/pipe/impl.go` (+ `TestPipeSignalStress`): `writeWaiting` + `wasEmpty` для устранения лишних сигналов, fast-path немедленного чтения в `ReadMultiBufferTimeout` без `time.NewTimer`.
  - `common/errors/errors.go`: ленивое разрешение `runtime.FuncForPC` с кэшем `sync.Map` (убрана стоимость на внутренних `io.EOF` / `ErrClose`).
  - `app/router/session/context.go`, `condition.go`, `config.go`: стековые `[1]net.IP`, кэшированный ASCII-lowercase домена, прямой возврат одиночного условия без обёртки `*ConditionChan`.
  - `proxy/freedom/freedom.go`, `app/dns/dns.go`, `app/dns/localdns/client.go`: переиспользование pre-resolved IP в `freedom` (убирает двойной DNS-запрос на каждый direct TCP-коннект, сохраняя Happy Eyeballs для смешанных v4+v6), precomputed `defaultClients` + debug-guard в `app/dns`, 1 слайс вместо 3 в `localdns`.
- **X-UI (standalone-ноды 100k–200k клиентов):**
  - `internal/web/service/presence_cache.go` (+ `presence_cache_test.go`), `node.go`, `inbound.go`, `inbound_mtproto.go`, `inbound_amneziawg.go`, `inbound_tuic.go`, `inbound_move_driver.go`, `outbound_subscription.go`, `node_snapshot_merge.go`, `internal/web/job/{node_traffic_sync_job,node_heartbeat_job,mtproto_job,tuic_job}.go`: отрицательный кэш «0 записей в БД» (30с TTL + GORM write-хуки + post-commit сброс) и idle fast-paths в фоновых задачах.
  - `internal/web/controller/server.go`, `internal/web/web.go`, `internal/web/service/setting.go`, `internal/web/entity/entity.go`, `frontend/src/{models,schemas}/setting.ts`, `GeneralTab.tsx`, `translation/{en-US,ru-RU}.json`: адаптивный `RefreshStatus` (2с с WebSocket / 10с в простое) и настройка `metricsHistoryPersistEnable` (по умолчанию `false`).
  - `internal/web/web.go`, `internal/database/db.go`, `internal/web/service/inbound_node.go`, `internal/web/controller/client.go`: `gzip.BestSpeed`, пропуск `last_online = 0` в `/panel/api/clients/lastOnline` (`?includeZero=1` для полного списка), покрывающий частичный индекс PostgreSQL `idx_ct_last_online_pos`.
  - `internal/xray/api.go`, `internal/web/service/{server,inbound_traffic,client_lookup}.go`: удаление 400k-среза `live` в `getTraffic`, кэширование `cachedCpuCores`, zero-clone fast-path в `canonicalizeClientTraffic`, интернирование `[]int` по CSV в `loadAllClientInboundAggregated`.

---

## `2026-12-27 23:15 (UTC+3)` — `v3.13.0.8` — Оптимизации CPU и RAM для нод (100% без изменения поведения)

- **`xray-patches/11-xray-core-lockfree-router-balancer-observatory-quic.patch`:**
  - `app/proxyman/outbound/outbound.go`: lock-free `GetHandler`/`GetDefaultHandler`/`Select` через `atomic.Pointer[outboundSnapshot]`.
  - `app/observatory/observer.go`, `app/router/balancing.go`, `strategy_random.go`: race-free/zero-alloc `observerSnapshot` (`AliveMap()`), lock-free `RoundRobinStrategy` (`atomic.Uint64`) с zero-alloc проверкой живых аутбаундов.
  - `app/router/condition.go`: `O(1)` map-поиск для `UserMatcher` и `InboundTagMatcher` при >8 записях.
  - `common/protocol/quic/sniff.go`: быстрая проверка заголовка/версии до аллокации 32 КБ + 8 КБ буферов.
  - `common/pipe/pipe.go`, `app/dispatcher/default.go`: `pipe.NewWithLimit` без аллокаций `[]Option` и замыкания на соединение.
- **X-UI и PostgreSQL:**
  - `internal/util/sys/sys_linux.go` (+ `sockstat_linux_test.go`): `O(1)` чтение `/proc/net/sockstat[6]` вместо сканирования `/proc/net/tcp[6]` и `udp[6]` каждые 2с.
  - `internal/web/service/xray_metrics.go`, `internal/web/job/amneziawg_job.go`: кэширование парсинга `xrayTemplateConfig` по строке шаблона.
  - `internal/web/service/inbound_node.go`: стриминг `clientsLastOnline` через `sql.Rows`.
  - `internal/web/service/inbound_util.go`, `inbound.go`, `inbound_traffic_global.go`, `internal/database/db.go`: zero-copy `attachClientStats` для 1 инбаунда, `O(1)` пропуск backfill JOIN (+ индекс `idx_ct_inbound_id`), ранняя проверка `hasFreshGlobalTraffic` до аллокации слайса указателей.
  - `internal/web/service/blobless.go`: типизированный `[]bloblessRuntimeClient` из `sql.Rows` вместо 200k `map[string]any`.
  - `internal/web/service/metric_history.go`: in-place сдвиг кольца `tierBuf.flush()`.

---

## `2026-12-27 20:05 (UTC+3)` — `v3.13.0.7` — Глубокие кодовые CPU-оптимизации Xray-core (`09`–`10`) + PostgreSQL и удаление `xrayLowLogEnable`/`xrayFastSniffingEnable`

- **Удалены настройки `xrayLowLogEnable` и `xrayFastSniffingEnable`** (бэкенд, фронтенд, переводы, `xray_perf.go`); `sniffing` и `log` в конфиге Xray больше не модифицируются панелью. Оставлены `clientIpTrackingEnable` (выкл. по умолчанию) и `xrayDnsCacheEnable` (вкл. по умолчанию).
- **`xray-patches/09-xray-core-sharded-global-counters-and-fast-querystats.patch`:**
  - `app/stats/counter.go`, `app/stats/manager.go`: 128-шардовый cache-line-padded `shardedCounterImpl` (per-P `sync.Pool`) для глобальных счётчиков `inbound>>>` / `outbound>>>` — устранён кросс-NUMA cache-line bounce на 72 ядрах.
  - `app/stats/command/command.go`: единый смежный буфер `[]Stat` в `QueryStats` (2 аллокации вместо 200k–400k на каждый опрос трафика).
- **`xray-patches/10-xray-core-lockfree-log-and-hotpath-cpu.patch`:**
  - `common/log/log.go`, `app/log/log.go`: lock-free `Handle()` через `atomic.Pointer[logState]` + `log.HasAccessLogger()`, убирающий глобальный `RWMutex` и лишние аллокации `AccessMessage`/`Detour` при `access: "none"`.
  - `common/signal/timer.go`: `ActivityTimer.updated` переведён с `chan struct{}` на `atomic.Bool` (убран `hchan.lock` на каждый пакет).
  - `app/dispatcher/default.go`, `sniffer.go`: `cachedReader.hasCache` (`atomic.Bool`, убран `sync.Mutex` с каждого uplink-пакета), общий `defaultSniffers` и стековый массив в `Sniff()`.
  - `proxy/proxy.go`: `math/rand/v2.IntN` (ChaCha8) вместо `crypto/rand.Int` + `big.Int` в `XtlsPadding`, zero-copy `tlsRecordEnd` для одиночного буфера, отключение сборки `toPrint` в `ReshapeMultiBuffer` вне `debug`, переиспользование `io.LimitedReader` в splice-цикле.
  - `proxy/vless/inbound/inbound.go`, `transport/internet/stat/connection.go`: пулированный `buf.New()` вместо `make([]byte, 8192)` на каждом VLESS-соединении, пропуск `.Add(0)`.
- **PostgreSQL (`internal/database/db.go`, `inbound_traffic.go`, `inbound_disable.go`):**
  - Частичные индексы `idx_ct_quota_exceeded` и `idx_ct_auto_renew`, перевод `autoRenewClients` на коррелированный `EXISTS`, пропуск пустого `UPDATE` в `disableInvalidInbounds`.

---

## `2026-12-27 19:15 (UTC+3)` — `v3.13.0.6` — Оптимизация CPU Xray-core (`06`–`08`, `GOAMD64=v3`), X-UI и PostgreSQL

- **`xray-patches/06`–`08`:** lock-free `GetOrRegisterUserStats` (`sync.Map`), lazy `UserContext(u)` в VLESS validator, Linux kernel `splice(2)` в `proxy/socks/client.go`.
- **Автовыбор `GOAMD64=v3`** в CI, `install.sh`, `update.sh` и `downloadXRay`.
- **`internal/xray/api.go`, `gc_env.go`, `db.go`, `check_client_ip_job.go`:** zero-alloc парсер `GetTraffic` с пропуском неизменившихся idle-счётчиков, `GOGC=300`/`GOMEMLIMIT=50% RAM`, индекс `idx_clients_limit_ip_pos`, настройки `clientIpTrackingEnable` и `xrayDnsCacheEnable`.

---

## `2026-12-27 17:25 (UTC+3)` — `v3.13.0.5` — Маркировка ядра Xray `26.12.22+singbox`

- **`xray-patches/04-xray-core-local-reality-and-build-id.patch`:** `common/version/version.go` возвращает `26.12.22+singbox` (при сохранении `Major/Minor/Patch = 26/12/22` в протоколе REALITY).
- **`internal/web/service/server.go`, `VersionModal.tsx`, `server_xray_catalog_test.go`, `release.yml`:** поддержка build-суффиксов `+singbox` в каталоге версий Xray и `installXray/:version`.

---

## `2026-12-27 16:55 (UTC+3)` — `v3.13.0.4` — Онлайн на входящих, возврат `suburl`, фолбэк GitHub и 4-значные версии

- **Счётчики клиентов и «В сети» на странице входящих:**
  - `frontend/src/pages/inbounds/InboundsPage.tsx`: включён `summaryMode = true` по умолчанию (`/panel/api/inbounds/summary` + постраничный `/panel/api/inbounds/:id/clients`).
  - `internal/web/service/inbound_summary.go` и `inbound_badge_clients.go`: гарантирован непустой `panelGuid` при сборе локального онлайна.
- **Возврат `suburl` (подписки):**
  - Восстановлены `sub.NewServer()` (`main.go`), `RemoteRoutingJob` (`internal/web/web.go`), реальные флаги `GetSubEnable`/`GetHappLinkEnable`/`GetSubJsonEnable`/`GetSubClashEnable` (`setting.go`), `frontend/subpage.html`, `frontend/src/pages/sub/*`, вкладки настроек подписок в `SettingsPage.tsx`, `CommandPalette.tsx` и `vite.config.js`. Спонсоры и Dependabot остаются удалены.
- **Поочерёдный фолбэк GitHub через исходящие прокси Xray:**
  - `internal/web/service/github_fallback.go` (+ `github_fallback_test.go`): `DoGitHubRequest` и `WithGitHubFallbackClient` пробуют прямое соединение (или `panelOutbound`), а при ошибке сети / таймауте / HTTP 403/429/5xx автоматически поочерёдно пробуют все `socks`/`http` outbounds из конфига Xray (`socks5h://` с удалённым DNS). Подключено для `panel.go` (проверка обновлений + скачивание `update.sh` с передачей `XUI_UPDATE_PROXY`), `server.go` (список и архивы Xray + GeoIP/GeoSite).
  - `update.sh`, `install.sh`, `x-ui.sh`: добавлен автоперебор `socks`/`http` outbounds из `/usr/local/x-ui/bin/config.json` при недоступности GitHub напрямую.
- **4-значные версии (`3.13.0.x`):**
  - `internal/util/version/version.go` (+ `version_test.go`), `x-ui.sh`, `.github/workflows/release.yml`: добавлена поддержка 4-компонентных версий (`v3.13.0.0`..`v3.13.0.4`), старые релизы переименованы.

---

## `2026-12-27 16:38 (UTC+3)` — `v3.13.0.3` (ранее `v3.13.3`) — Фикс `x-ui migrate` (nil `publishedDB` + быстрая миграция на 200k клиентах)

- **`internal/web/service/inbound.go`:** в `GetClients` добавлена защита `if db := database.GetDB(); db != nil` для предотвращения паники при вызове до публикации глобального пула.
- **`internal/web/service/inbound_migration.go`:**
  - `migrationRequirements(tx)` больше не вызывает `s.GetClients` (`database.GetDB()`) и не переписывает уже blobless-инбаунды через `json.MarshalIndent` / `SyncInbound`; недостающие строки `client_traffics` досоздаются одним SQL-запросом `ensureMissingBloblessClientTraffics(tx, ib.Id)`, а `testseed` проверяется по `client_inbounds.flow_override`.
  - Для legacy-инбаундов при первичной миграции N+1 цикл `SELECT COUNT(*)` заменён батч-проверкой `WHERE email IN ?`; `migrationRestoreVisionFlow` парсит `restored` напрямую через `ParseInboundSettingsClients`.
- **Тесты (`blobless_scale_test.go`, `release.yml`):** добавлен отдельный прогон `TestBloblessMigrateOnNilPublishedDB` (строго с `database.GetDB() == nil` внутри `MaintenanceLease.InitDB`) и замер `MigrateDBOn` на 50 000 клиентах в PostgreSQL 17.

---

## `2026-12-27 16:23 (UTC+3)` — `v3.13.0.2` (ранее `v3.13.2`) — Реальный каталог версий Xray в окне «Обновления Xray»

- **`internal/web/service/server.go`:**
  - `fetchXrayReleaseCatalog()` извлекает реальную версию Xray (`vX.Y.Z`) из релизов `MaNixBlacks/x-ui` (поддерживаются: теги `xray-vX.Y.Z`, маркер `Xray-core vX.Y.Z` в описании/заголовке релиза и прямые semver-теги `v24+`), отфильтровывает черновики и релизы без `Xray-*.zip`, дедуплицирует версии (берётся самый свежий релиз с этой версией Xray) и никогда не возвращает теги панели `v3.x.y`.
  - `UpdateXray(version)` разрешает выбранную версию Xray (например `v26.12.22`) в соответствующий релиз-тег `MaNixBlacks/x-ui` для скачивания `Xray-linux-*.zip` и `.dgst`.
- **`frontend/src/pages/index/VersionModal.tsx`:**
  - Корректно отмечает текущую запущенную версию Xray (`v26.12.22`), а если локально запущена версия, отсутствующая в списке релизов, также отображает её первой как текущую.
- **Тесты и CI:** добавлен `TestGetXrayVersionsCatalogAndResolution` (`internal/web/service/server_xray_catalog_test.go`), включён `TestUpdateXray` в `test-postgres`, исправлены динамические release notes в `.github/workflows/release.yml`.

---

## `2026-12-27 15:59 (UTC+3)` — `v3.13.0.1` (ранее `v3.13.1`) — O(1) Blobless PostgreSQL Edition (100k–200k+ клиентов)

### 1. Истинное O(1) хранение клиентов без JSON-блоба `inbounds.settings`
- **Проблема (#7207 / #7217):** на одном инбаунде со 100k–200k клиентами колонка `inbounds.settings` разрасталась до 40–80 МБ, и каждое добавление/изменение/удаление клиента, тик трафика или сохранение инбаунда переписывало этот JSON-блоб в PostgreSQL TOAST (и делало до 250–500 `SELECT` в `addOrphanPositions`).
- **Решение (`internal/web/service/blobless.go` и сопутствующие сервисы):**
  - Для локальных Xray-протоколов (`vless`, `vmess`, `trojan`, `shadowsocks`, `hysteria`, `masque`) единственным источником правды стали нормализованные таблицы `clients` + `client_inbounds` + `client_traffics`.
  - В `inbounds.settings` хранится только конфигурация самого инбаунда с пустым массивом `"clients": []` (~200 байт вне зависимости от числа пользователей).
  - При первом запуске и в `x-ui migrate` автоматически выполняется идемпотентная миграция `MigrateBloblessInboundSettingsOn(db)`: все существующие клиенты из `inbounds.settings["clients"]` гарантированно переносятся в `clients` / `client_inbounds` / `client_traffics`, после чего массив в `inbounds.settings` очищается до `[]`.
  - Все пути записи переведены на O(1) без чтения/перезаписи `inbounds.settings`:
    - Новый API: `/panel/api/clients/add`, `/clients/update`, `/clients/del`, `/clients/attach`, `/clients/bulkCreate`, `/clients/bulkDel`, `/clients/bulkAttach`, `/clients/bulkEnable`, `/clients/bulkDisable`, `/clients/bulkAdjust`.
    - Классический API: `AddInboundClient`, `UpdateInboundClient`, `DelInboundClientByEmail`, `delInboundClients`.
    - Сохранение настроек инбаунда (`UpdateInboundContext`): мгновенное обновление ~200 байт; метаданные (`Remark`, `Total`, `TrafficReset` и т.д.) не трогают Xray вовсе.
    - Жизненный цикл трафика: `adjustTraffics`, `autoRenewClients`, `disableInvalidClients`, `ResetClientTraffic`, `DelDepletedClients`.
  - Все пути чтения переведены на нормализованные таблицы: `GetXrayConfig`, `GetClients`, `GetAllEmails`, `GetInboundSummaries`, `GetInboundBadgeClients`, `GetInboundInfo`, `buildInboundForLocalRuntime`, `CheckClientIpJob`.
  - Для `bin/config.json` (`internal/xray/process.go`) используется компактный `json.Marshal` вместо `json.MarshalIndent` (~35–40% меньше размер файла, быстрее запись и старт Xray).
  - Из `removeClientsFast` удалён синхронный O(N) orphan-скан (250–500 SQL-запросов на удаление), а `inboundSettingsIdxCache` включён и для PostgreSQL.
  - Протоколы `WireGuard`, `AmneziaWG`, `MTProto`, `TUIC` и удалённые ноды (`node_id IS NOT NULL`) сохраняют полную совместимость со старым форматом.

### 2. Ускорение тиков трафика, пула PostgreSQL и диагностика
- **PostgreSQL-батч трафика (`internal/web/service/inbound_traffic.go`):**
  - Вместо цикла из 1,500+ отдельных `UPDATE client_traffics ... WHERE email = ?` выполняется батч-обновление через `UPDATE ... FROM jsonb_to_recordset(...)` по 500 строк за запрос (1–3 SQL-запроса вместо 1,500).
  - Вместо сотен `SELECT ... WHERE email IN (...) AND expiry_time < 0` по неактивным клиентам выполняется 1 быстрый запрос по частичному индексу `idx_ct_delayed_expiry`.
- **Индексы и тюнинг таблиц PostgreSQL (`internal/database/db.go`):**
  - Включён `PrepareStmt: true` для PostgreSQL, пул по умолчанию поднят до `32/32` (`XUI_DB_MAX_OPEN_CONNS` / `XUI_DB_MAX_IDLE_CONNS`).
  - Автоматически создаются частичные индексы `idx_ct_delayed_expiry`, `idx_ct_active_expiry`, `idx_ct_active_total` и композитный `idx_ci_inbound_client`.
  - Для `client_traffics` и `inbounds` включаются `fillfactor = 70` (HOT-обновления без раздувания индексов) и более частый `autovacuum`.
- **Таймауты и интервал опроса (`internal/web/web.go`, `traffic_writer.go`):**
  - HTTP-таймауты панели подняты до `ReadTimeout=60s`, `WriteTimeout=120s`; `trafficWriterSubmitTimeout=30s`.
  - Интервал опроса трафика Xray по умолчанию установлен в **`10s`** и настраивается через переменную окружения `XUI_TRAFFIC_POLL_INTERVAL` (например `5s`, `10s`, `15s`, `30s`).
- **Лог медленных операций (`[SLOW_OP]`):** предупреждение в журнал при операциях > 500 мс с разбивкой `total_ms`, `db_ms`, `grpc_ms`, `count`.

### 3. Удаление спонсоров, страниц подписок и Dependabot
- **Спонсоры полностью удалены:** удалены `sponsor.go`, API-роуты `/sponsors` и `/sponsors/logo/:name`, страница `/sponsors`, `SponsorSlot` на логине и дашборде, кнопка Donate в сайдбаре и пункты CommandPalette.
- **Сервер и страницы подписок удалены:**
  - В `main.go` отключён запуск/перезапуск `sub.NewServer()` (порт подписок не слушается).
  - В `web.go` отключён фоновый `RemoteRoutingJob`.
  - Из фронтенда удалены `subpage.html`, `src/pages/sub/`, вкладки настроек подписок (`SubscriptionGeneralTab`, `SubscriptionFormatsTab`, `SubscriptionBalancersTab`, `HappSettingsContent`, `SubBalancerFormModal`), пункты сайдбара и CommandPalette.
  - **Сохранено:** генерация одиночных ссылок ключей (`vless://...`, QR-коды) через `sub.NewLinkProvider()` и поле `subId` в БД/API для полной совместимости с внешними ботами/биллингом.
- Удалён `.github/dependabot.yml`.

### 4. PostgreSQL по умолчанию, тюнинг и автоперенос с SQLite
- **`install.sh`:** без вопросов устанавливает и настраивает локальный PostgreSQL (либо использует переданный `XUI_DB_DSN`), применяет drop-in тюнинг `/etc/postgresql/*/main/conf.d/99-xui-tuning.conf` по объёму RAM (`shared_buffers`, `effective_cache_size`, `work_mem`, `synchronous_commit = off`, `wal_compression = on`, `random_page_cost = 1.1`, `autovacuum`).
- **`update.sh`:** при обновлении старого сервера на SQLite автоматически:
  1. Делает бэкап `/etc/x-ui/x-ui.db.pre-pg-backup.<timestamp>` и копию env-файла.
  2. Устанавливает и тюнит локальный PostgreSQL.
  3. Выполняет `x-ui migrate-db --src /etc/x-ui/x-ui.db --dsn ...` (при ошибке миграции откатывает env-файл и оставляет SQLite нетронутым).
  4. Переключает `/etc/default/x-ui` на `XUI_DB_TYPE=postgres`, запускает `x-ui migrate` (индексы + blobless-конвертация) и стартует панель уже на PostgreSQL.
  - Если сервер уже на PostgreSQL — просто применяет/обновляет `99-xui-tuning.conf`.

---

## `2026-12-27 15:18 (UTC+3)` — `v3.13.0.0` (ранее `v3.13.0`) — Базовый кастомный релиз поверх `MHSanaei/3x-ui v3.13.0`

- **Вшитый кастомный Xray-core `v26.12.22` (`Xray-core v26.12.22 Karing Compatible`):**
  - Собирается из официального `XTLS/Xray-core v26.12.22` + `XTLS/REALITY` (`4bb46b2afd8b`) с 4 патчами в `xray-patches/`:
    - `01-reality-allow-classic-x25519-karing-compat.patch` — обратная совместимость с классическим `X25519` для старых клиентов Karing/sing-box при сохранении `X25519MLKEM768` и полной криптографической проверки REALITY.
    - `02-reality-remove-servername-ack-padding-fix.patch` — удаление `serverNameAck` в `handshake_server_tls13.go` (фикс регрессии `padding: -4`, `XTLS/Xray-core#7243`).
    - `04-xray-core-local-reality-and-build-id.patch` — подключение пропатченного REALITY и идентификатор сборки `Xray-core v26.12.22 Karing Compatible`.
    - `05-xray-core-vision-suppress-closenotify-on-direct-cmd.patch` — подавление внешнего `close_notify` в `xtls-rprx-vision` на коротких TLS 1.3 ответах (фикс `tls: bad record MAC`, `XTLS/Xray-core#6794`).
- **Полная автономность от сторонних GitHub-репозиториев в рантайме:**
  - Все обновления панели (`install.sh`, `update.sh`, `x-ui.sh`, `panel.go`), обновления Xray (`Xray-linux-64.zip` + `.dgst`, `Xray-linux-arm64-v8a.zip` + `.dgst`) и обновления GeoData (`geoip.dat`, `geosite.dat`, `geoip_RU.dat`, `geosite_RU.dat`, `geoip_IR.dat`, `geosite_IR.dat` + `.sha256sum`) скачиваются исключительно из `MaNixBlacks/x-ui`.
  - Автоматическая установка и обновление на `releases/latest` через HTTP redirect (без лимита GitHub API 60 req/h) с сохранением возможности указать конкретный тег.
  - Сборка в GitHub Actions для `linux/amd64` и `linux/arm64` со статической линковкой musl (Bootlin).

---

## Полезные переменные окружения (`/etc/default/x-ui`)

| Переменная | По умолчанию | Описание |
| --- | --- | --- |
| `XUI_DB_TYPE` | `postgres` | Драйвер БД (`postgres`) |
| `XUI_DB_DSN` | *(авто)* | Строка подключения PostgreSQL |
| `XUI_DB_MAX_OPEN_CONNS` | `32` | Максимум открытых соединений пула PostgreSQL |
| `XUI_DB_MAX_IDLE_CONNS` | `32` | Максимум idle-соединений пула PostgreSQL |
| `XUI_TRAFFIC_POLL_INTERVAL` | `10s` | Интервал опроса трафика Xray gRPC (`5s`..`10m`) |

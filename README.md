# X-UI (`MaNixBlacks/x-ui`)

<p>
  <a href="https://github.com/MaNixBlacks/x-ui/releases/latest"><img src="https://img.shields.io/github/v/release/MaNixBlacks/x-ui" alt="Release"></a>
  <a href="https://github.com/MaNixBlacks/x-ui/actions"><img src="https://img.shields.io/github/actions/workflow/status/MaNixBlacks/x-ui/release.yml" alt="Build"></a>
  <a href="https://www.gnu.org/licenses/gpl-3.0.en.html"><img src="https://img.shields.io/badge/license-GPL%20V3-blue.svg" alt="License"></a>
</p>

## О проекте и зачем он нужен

Кастомная сборка панели **3X-UI** со встроенным пропатченным **Xray-core `v26.12.31` (`Karing Compatible`)**, рассчитанная на стабильную работу со **100 000–200 000+ пользователей на одном сервере** исключительно на базе **PostgreSQL**.

Нумерация версий привязана к базе официального 3X-UI: **`<версия_оригинала>.<наш_номер>`** (например, база `3.13.5` → `v3.13.5.0`, `v3.13.5.1`, ...).

**Зачем сделан этот форк:**
- **Быстрая работа на 100k–200k+ клиентах (`O(1)` без JSON-блоба):** устранена проблема оригинального 3X-UI (`#7207`), когда при каждом добавлении, изменении, удалении клиента или тике трафика переписывался массив `clients` в `inbounds.settings` размером 40–80 МБ. Все операции выполняются напрямую по нормализованным таблицам PostgreSQL с частичными индексами, батчевым обновлением трафика и серверной сводкой на странице входящих.
- **Пропатченный Xray-core `v26.12.31`:** сохранена поддержка старых клиентов Karing/sing-box (`X25519`) без отключения `X25519MLKEM768` и криптографической проверки REALITY, а также исправлены баги `padding: -4` (`#7243`) и `tls: bad record MAC` в `xtls-rprx-vision` (`#6794`), перенесены все 27 кастомных патчей оптимизации CPU/пинга (включая zero-copy gRPC поверх нового `net/http` HTTP/2, кэш роутера с `userLevel`, кэш шаблонов REALITY, Vision uplink `splice`, `recvmmsg`/`sendmmsg`, торрент-блокер и автофолбэк SNI для `cloudflared`).
- **Только PostgreSQL + автотюнинг:** инсталлятор и апдейтер автоматически настраивают PostgreSQL под объём RAM сервера, а при обновлении старых серверов на SQLite выполняют перенос в PostgreSQL с бэкапом и откатом при ошибке.
- **Полная автономность + фолбэк через исходящие прокси:** панель, Xray и базы GeoIP/GeoSite загружаются только из `MaNixBlacks/x-ui` с проверкой SHA-256. Если GitHub недоступен с основного сервера напрямую, запросы обновлений и скачивания автоматически поочерёдно пробуют все настроенные в Xray исходящие `socks`/`http` прокси.
- **Без лишнего:** удалены спонсоры и Dependabot. Подписки (`suburl`), одиночные ссылки ключей (`vless://...` + QR), поле `subId` и оба API (`/panel/api/clients/*` и `/panel/api/inbounds/*Client`) полностью сохранены.

---

## Установка и обновление

Поддерживаемые архитектуры: **`linux/amd64-v3`** (AVX2/BMI2, автовыбор), **`linux/amd64`**, **`linux/arm64`**.

Одна команда для **новой установки** и **обновления любого существующего сервера** (всегда ставит последнюю версию):

```bash
bash <(curl -Ls https://raw.githubusercontent.com/MaNixBlacks/x-ui/main/install.sh)
```

Что установщик делает сам:
- **На чистом сервере:** скачивает последний релиз с проверкой SHA-256, устанавливает и тюнит локальный PostgreSQL (`/etc/postgresql/*/main/conf.d/99-xui-tuning.conf`, либо подключается к внешнему по `XUI_DB_DSN`) и настраивает панель.
- **На существующем сервере с SQLite:** делает резервные копии `/etc/x-ui/x-ui.db` и `/etc/default/x-ui`, ставит и тюнит PostgreSQL, переносит базу через `x-ui migrate-db` (при ошибке откатывается обратно на SQLite), переключает панель на PostgreSQL, сохраняя все настройки/ключи, и запускает `x-ui migrate`.
- **На существующем сервере с PostgreSQL:** обновляет бинарники, применяет `99-xui-tuning.conf`, включает автотюнинг сетевых очередей RPS/RFS (`/usr/local/bin/x-ui-tune-rps.sh` + `x-ui-rps.service`) и запускает `x-ui migrate` (индексы + очистка старого JSON-блоба `settings.clients`).
- **Если GitHub недоступен напрямую:** автоматически поочерёдно пробует исходящие `socks`/`http` прокси из `/usr/local/x-ui/bin/config.json`.

Установка конкретной версии (опционально):

```bash
bash <(curl -Ls https://raw.githubusercontent.com/MaNixBlacks/x-ui/main/install.sh) v3.13.5.0
```

### После установки

- Меню управления в консоли: `x-ui`
- Проверка встроенного Xray: `/usr/local/x-ui/bin/xray-linux-amd64 version` → `Xray 26.12.31+singbox (Xray-core v26.12.31 Karing Compatible)`
- Основные параметры в `/etc/default/x-ui`:

| Переменная | По умолчанию | Назначение |
| --- | --- | --- |
| `XUI_DB_TYPE` | `postgres` | Драйвер БД (используется только PostgreSQL) |
| `XUI_DB_DSN` | *(авто)* | Строка подключения к локальному или внешнему PostgreSQL |
| `XUI_DB_MAX_OPEN_CONNS` / `XUI_DB_MAX_IDLE_CONNS` | `32` / `32` | Размер пула соединений PostgreSQL |
| `XUI_TRAFFIC_POLL_INTERVAL` | `10s` | Интервал опроса трафика Xray gRPC (`5s`..`10m`) |

---

## История изменений

### `2026-12-31 11:45 (UTC+3)` — Релиз [`v3.13.5.0`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.5.0) — Слияние с `3X-UI v3.13.5` + апгрейд встроенного `Xray-core v26.12.31+singbox`
- **Полный синхронизированный перенос `MHSanaei/3x-ui v3.13.0 → v3.13.5` с сохранением всех наших преимуществ:**
  - **Многосерверность и учёт трафика:** единая консистентность статуса синхронизации нод, дренаж исходящего трафика при остановке/перезапуске Xray (`CollectOutgoingCore`), автоочистка осиротевших процессов ядра при рестарте, перенос всех фиксов IPv6/SSL (`ip_ssl_refresh_runner`), AmneziaWG (`RunningAmneziaWGOutbounds` с кэшированным `currentOutboundReach` + наш `presenceCache`), роутинга и валидации, выбор шифрования VLESS 0-RTT/1-RTT, Happ proxy ping mode, детекция шаринга подписок и JSON-стратегии роутинга, CLI/systemd-обслуживание PostgreSQL (`pg-maint-status` / `scripts/install-postgres-maintenance.sh`).
  - **Сохранены все наши оптимизации там, где наш вариант лучше:** blobless `O(1)` PostgreSQL-движок (включая `jsonb_to_recordset` батч-апдейт трафика, коррелированный `EXISTS` в `autoRenewClients` + фикс мульти-нод, прямой `ObserveFolded` для blobless-сводки, быстрый режим сводки по умолчанию), `O(1)` `/proc/net/sockstat`, RAM-адаптивный `GOGC`/`GOMEMLIMIT`, `presenceCache` + idle fast-path в `NodeTrafficSyncJob`, 4-значные версии, торрент-блокер + UI/API, `MaNixBlacks/x-ui` для всех обновлений/Xray/GeoData с последовательным прокси-фолбэком, автоустановка/UTF8-фикс PostgreSQL и автотюнинг RPS/RFS/TCP в `install.sh`/`update.sh`/`x-ui.sh`.
- **Апгрейд встроенного Xray-core `v26.12.22` → `v26.12.31+singbox` (`b1ed35b-karing-compat` / `-v3`):**
  - Включены все новшества апстрима `XTLS/Xray-core v26.12.31`: нативный `net/http` HTTP/2 gRPC-транспорт (заменивший `google.golang.org/grpc`), собственный `common/websocket`, `userLevel`-маршрутизация (`#7790`), `tsudoku`, улучшения XDRIVE/DB/WAL и общие фиксы стабильности.
  - Все 27 патчей (`01..03b` для REALITY + `04..26` для Xray-core) адаптированы под `v26.12.31` и прошли полный набор Go-тестов:
    - Патч `15` и `17` переписаны под новый нативный `net/http` HTTP/2 gRPC-сервер: серверные `SendPingTimeout: 60s` / `PingTimeout: 30s`, `bufio.NewReaderSize(r.Body, 32 KiB)`, zero-copy пул буферов и прямая запись в `http.ResponseWriter` без лишних `bytespool.Alloc`/копий, 32 КБ коалесинг Hunk-фреймов и батч-чтение до 4 буферов.
    - Патч `21` (64-шардовый кэш роутера) дополнен полем `userLevel` для полной совместимости с `UserLevelList` (`#7790`).
    - Патчи `08`, `12`, `13`, `16`, `18`, `20`, `22`, `26` адаптированы к новым сигнатурам `v26.12.31` с сохранением 100% функциональности и боевого Go PGO (`default.pgo`).

### `2026-12-30 17:50 (UTC+3)` — Релиз [`v3.13.0.19`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.19) — Автофолбэк на исходный IP при нерезолвящемся SNI (фикс Cloudflare Tunnel / `cloudflared` TCP + QUIC)
- **Умный фолбэк на исходный IP в `freedom` + поддержка каскадов в `dispatcher` (патч `26-xray-core-sniff-nodata-original-ip-fallback.patch`):**
  - Если клиент подключался по реальному IP (`OriginalTarget`), серверный `sniffing` перезаписал цель на служебный SNI без публичных A/AAAA-записей (например, `h2.cftunnel.com` / `quic.cftunnel.com` у `cloudflared`, либо любой другой сервис со служебным/нерезолвящимся SNI), и DNS вернул `NODATA` / `NXDOMAIN` — `freedom` автоматически и без лишних ретраев подключается к исходному реальному IP (`TCP` и `UDP`), сохраняя все правила фаервола (`geoip:private` и др.) и исключая FakeDNS-диапазоны (`198.18.0.0/15`, `fc00::/18`).
  - Для `*.cftunnel.com` при наличии реального исходного IP в `DefaultDispatcher` автоматически сохраняется `routeOnly`-семантика (`ob.RouteTarget`), чтобы Cloudflare Tunnel работал без сбоев **и на прямых, и на каскадных нодах**.
  - Для всех обычных сайтов и защиты от отравленного DNS провайдеров поведение не меняется на 100%.

### `2026-12-30 02:25 (UTC+3)` — Релиз [`v3.13.0.18`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.18) — Глубокая CPU-оптимизация XUDP/QUIC, Linux `recvmmsg`/`sendmmsg`, `AES-128-GCM` на AES-NI и буферизация чтения REALITY
- **Коалесинг XUDP и `SequentialWriter` (патч `24-xray-core-xudp-and-sequential-writer-coalescing.patch`):**
  - В `proxy/vless/multiplex` (`encodeBatch` / `carrier.controlLoop`) метаданные фрейма и тело UDP-пакета упаковываются подряд в общий 8 КБ буфер (до 8 фреймов за ход и до 14 КБ по готовым сессиям за 1 физическую запись), а в `common/buf.SequentialWriter.WriteMultiBuffer` мелкие буферы потоковых писателей (`reality.Conn`/`tls.Conn`, без затрагивания `net.PacketConn`) склеиваются до 16 КБ (ровно 1 TLS 1.3 record). Убирает раздельные TLS-рекорды и `syscall.write` для 12-байтовых заголовков XUDP, снижая число `write(2)` и AEAD-шифрований на XUDP/QUIC в **2–8 раз** без задержек.
- **Linux UDP `recvmmsg` / `sendmmsg` + zero-alloc `freedom` UDP (патч `25-xray-core-freedom-udp-mmsg-batching.patch`):**
  - `PacketReader` переведён на zero-alloc `ReadFromUDPAddrPort` (0 аллокаций `*net.UDPAddr`) + адаптивный Linux `recvmmsg(2)` (до 8 UDP-пакетов за 1 syscall при активном потоке QUIC/видео с нулевым расходом буферов на простаивающих сокетах) и кэш вердикта `matchRule` по последнему peer `IP:port`.
  - `PacketWriter` использует zero-alloc `WriteToUDPAddrPort` + Linux `sendmmsg(2)` при пачках (поддержка и IPv4, и dual-stack `[::]` сокетов) и одноэлементный кэш `ResolvedUDPAddr` / `matchRule`.
- **REALITY приоритет `AES-128-GCM` на AES-NI + буферизованное чтение (патч `03b-reality-aesgcm-preference-and-read-buffering.patch`):**
  - На CPU с аппаратным `AES-GCM` (`AES-NI` / ARMv8 `AES+PMULL`) REALITY автоматически выбирает `TLS_AES_128_GCM_SHA256` вместо `TLS_CHACHA20_POLY1305_SHA256`, если сам клиент предложил `0x1301` в `ClientHello` (длины `ServerHello` и всех TLS-записей идентичны байт-в-байт; отключается через `XRAY_REALITY_KEEP_CHACHA=1`).
  - В `REALITY/conn.go` (`readFromUntil`) `maxIdleInputCap` увеличен до 2 КБ (обычные XUDP/QUIC-записи читаются за 1 `read(2)` без переброса через `rawInputPool`), а для крупных gRPC/потоковых записей пул-буфер вычитывает упреждающе до 32 КБ за 1 `read(2)` и сразу возвращается в `rawInputPool` при простое (полная совместимость с Vision `rawInput` `splice`).

### `2026-12-30 00:15 (UTC+3)` — Релиз [`v3.13.0.17`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.17) — Боевой Go PGO, zero-goroutine sniffing, кэш роутера, pre-connect VLESS и защита для многомесячного аптайма
- **Go Profile-Guided Optimization (`xray-patches/default.pgo`):**
  - В сборку `Xray 26.12.22+singbox` вшит объединённый боевой CPU-профиль (`default.pgo`, 120с реального трафика с нагруженных 4-ядерных TCP-нод) — компилятор Go автоматически инлайнит и девиртуализует горячие пути I/O, криптографии и XUDP/Vision (`-pgo=default.pgo` в CI).
- **Zero-goroutine `TimeoutWrapperReader` + zero-copy sniffing (патч `20-xray-core-timeout-reader-and-zerocopy-sniff.patch`):**
  - `TimeoutWrapperReader.ReadMultiBufferTimeout` больше не запускает 2 горутины, 2 канала и неубиваемый `time.Sleep(200ms)` на каждом новом VLESS-подключении: при уже вычитанных байтах (`BufferedReader` / `VisionReader`) чтение идёт синхронно без единой горутины, а на медленном пути используется `sync.Pool` таймеров с `defer Stop()`.
  - `DefaultDispatcher.sniff` / `cachedReader.CacheView` сниффят одиночный первый буфер напрямую (zero-copy) без аллокации и `memcpy` 32 КБ на каждое соединение (а `SniffQUIC` работает с локальной пул-копией только для QUIC Initial и не портит входной буфер).
- **64-шардовый кэш решений роутера (патч `21-xray-core-router-decision-cache.patch`):**
  - Автоматический потокобезопасный кэш (64 шарда × 256 записей = до 16 384 записей) по `(inboundTag, network, protocol, targetPort, domain/targetIP)` с атомарной инвалидацией при `ReloadRules`/`RemoveRule` и 60с TTL для `IpOnDemand`/`IpIfNonMatch`. Кэширует индекс правила, поэтому `Balancer` (`roundrobin`/`leastping`/`leastload`) и `Observatory` продолжают работать вживую на каждом запросе.
- **Адаптивный pre-connect пул VLESS outbound + кэш `reflect` в REALITY (патч `22-xray-core-vless-outbound-preconnect-and-reality-reflect.patch`):**
  - В `reality.UConn.VerifyPeerCertificate` смещение `peerCertificates` вычисляется 1 раз через `sync.Once` вместо `reflect.FieldByName` на каждом исходящем хендшейке.
  - Для каскадных raw TCP+REALITY/TLS `vless`-аутбаундов добавлен адаптивный on-demand пул заранее прогретых соединений (0 сокетов и 0 горутин на простаивающих аутбаундах — одиночные пробы Observatory не триггерят прогрев; плавно масштабируется 2→4→8 при активном трафике; мгновенная неблокирующая проверка живости `POLLRDHUP` + `MSG_PEEK` на Linux и автооткат при коротком handshake-таймауте удалённого узла; отключается через `XRAY_VLESS_PRECONN_DISABLE=1`).
- **Защита многомесячного аптайма без перезапусков Xray и без обрыва долгих ИИ-сессий (патч `23-xray-core-long-uptime-stats-keepalive-dns-cap.patch`):**
  - `RemoveUser` в VLESS inbound сразу выгружает из `stats.Instance` осиротевшие счётчики (`uplink`/`downlink`), `onlineMap` и `userCache` удалённого пользователя.
  - На входящих TCP-листенерах по умолчанию включён мягкий ОС-уровня TCP KeepAlive (`Idle: 120s`, `Interval: 30s`, `Count: 5` → зависшие мобильные/NAT полуоткрытые сокеты умирают за ~4.5 мин вместо 24 ч; долгие тихие ИИ-запросы не обрываются — стек ОС отвечает на keepalive сам даже при 0 байт трафика приложения; отключается через отрицательные `tcpKeepAlive*` или `XRAY_DEFAULT_KEEPALIVE_DISABLE=1`).
  - Добавлен мягкий потолок DNS-кэша Xray (`100 000` записей с вытеснением сначала протухших записей до 80 000) для защиты ОЗУ при долгом аптайме.

### `2026-12-29 23:05 (UTC+3)` — Релиз [`v3.13.0.16`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.16) — Глобальная оптимизация CPU и пинга в Xray-core / REALITY + Linux TCP тюнинг и Go PGO
- **REALITY (обновлён патч `03-reality-loopback-template-cache-and-buffer-pool.patch`):**
  - **Кэширование шаблона REALITY расширено на внешние домены («чужой соседний домен»):** авторизованные клиенты больше не открывают TCP+TLS к внешнему `dest` на каждый коннект — убираются 1–2 лишних RTT на старте соединения и снижается нагрузка CPU. Неавторизованные сканеры/DPI по-прежнему проксируются вживую на реальный домен с исходным `ClientHello`.
  - **`singleflight` + stale-while-revalidate (TTL 15 мин / stale до 2 ч):** при холодном старте шторм подключений схлопывается в 1 запрос на TLS-профиль; при истечении TTL шаблон обновляется в фоне без задержек для клиентов и защищает VPN от кратковременных сбоев внешнего домена (отключается при необходимости через `XRAY_REALITY_CACHE_DISABLE=1`).
- **Xray-core gRPC (патч `17-xray-core-grpc-zero-copy-codec-and-windows.patch`, 100% совместим с любыми клиентами):**
  - **Zero-reflection `HunkCodecV2` (`Name() == "proto"`):** кодирует/декодирует `Hunk` и `MultiHunk` напрямую между пулом `mem.BufferSlice` и `managedBufferPool` без `proto.Marshal`/`Unmarshal`, без `data.Materialize()` и без двойного копирования, плюс объединяет `MultiBuffer` до 32 КБ в один gRPC-фрейм.
  - **Увеличенные окна HTTP/2 и компактный буфер записи:** `InitialWindowSize = 256 KiB`, `InitialConnWindowSize = 1 MiB` (вместо 64 KiB — меньше `WINDOW_UPDATE` и выше скорость на 1 поток) и `WriteBufferSize = 16 KiB`.
- **Xray-core VLESS Vision Uplink `splice()` (патч `18-xray-core-vision-uplink-splice.patch`):**
  - Включён Linux kernel zero-copy `splice(2)` для **исходящего (uplink)** трафика VLESS Vision (`freedom`, `socks` и `vless` outbound) через независимый атомарный флаг `CanUplinkSpliceCopy` (не конфликтует с downlink), с гарантированной вычиткой буферов sniffing/Vision, точным учётом статистики и немедленным выходом при отмене контекста.
- **Xray-core `TCP_FASTOPEN` + `SIGUSR2` PGO + CI `-pgo` (патч `19-xray-core-default-tfo-and-pgo-sigusr2.patch` и `.github/workflows/release.yml`):**
  - На всех входящих TCP-листенерах Linux автоматически включается `TCP_FASTOPEN` (`qlen = 1024`), если в конфиге `tcpFastOpen` не отключён явно (экономит 1 RTT для TFO-клиентов).
  - Добавлен zero-overhead обработчик `SIGUSR2` для снятия 60-секундного CPU-профиля без перезапуска Xray и без открытия портов (`kill -USR2 $(pgrep -f 'bin/xray-linux')` → `/tmp/xray-default.pgo`) + автоподхват `xray-patches/default.pgo` в CI (`go build -pgo=...`).
- **Установщик и апдейтер (`install.sh` / `update.sh`):**
  - В `/usr/local/bin/x-ui-tune-rps.sh` и `/etc/sysctl.d/99-xui-network.conf` добавлен низколатентный TCP-тюнинг Linux: `tcp_fastopen=3`, `tcp_slow_start_after_idle=0`, `tcp_notsent_lowat=131072` (убирает bufferbloat внутри gRPC/HTTP2), `tcp_mtu_probing=1` и `fq + bbr` (при доступности и без перезаписи кастомного `bbr2`/`bbr3`).

### `2026-12-29 00:55 (UTC+3)` — Релиз [`v3.13.0.15`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.15) — Торрент-блокер выкл. по умолчанию, выбор длительности, управление через `/panel/api/xray/update` и фикс счётчика активных
- **Торрент-блокер отключён по умолчанию (`torrentBlockerMode = "off"`):** включается явно в `Настройки → Общие` либо передаётся контроллером при обновлении роутинга.
- **Выбор длительности блокировки (`torrentBlockerDuration`):** удобный выпадающий выбор (1 / 3 / 5 / 10 / 15 / 30 мин / 1 / 3 / 24 ч, по умолчанию **5 минут / 300с**).
- **Управление из `/panel/api/xray/update`:** принимает необязательные поля `torrentBlockerMode` (`on`/`off`/`auto`) и `torrentBlockerDuration` (сек.) и сохраняет их до перезапуска Xray в одном запросе обновления роутинга.
- **Исправлен вывод `Активных: {count}` и `Блокировка снята для {email}`** в окне «Торрент-блокировки» (одиночные скобки i18next).

### `2026-12-28 20:25 (UTC+3)` — Релиз [`v3.13.0.14`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.14) — Встроенная автоблокировка торрентов (BitTorrent) в Xray-core + журнал, JSON API и UI
- **Xray-core (патч `16-xray-core-torrent-blocker-and-sniffers.patch`):**
  - **5 строгих zero-false-positive детекторов BitTorrent** (на базе `Jolymmiles/Xray-core`): BitTorrent TCP handshake (BEP 3), HTTP-трекеры (`info_hash` + `peer_id` / `/scrape`, BEP 3/48), Mainline DHT KRPC (BEP 5), UDP-трекеры (`0x41727101980`, BEP 15), усиленный uTP (BEP 29 `ST_SYN` с фильтрами TURN/DNS + `ST_DATA` handshake) и LSD (BEP 14).
  - **Гарантия отсутствия зависших блокировок (`common/torrentblocker`):** 64-шардовый in-memory бан-лист `email → blockedUntilUnix` прямо внутри Xray-core (2 атомарных чтения в нормальном трафике, без мутации `clients.enable` в PostgreSQL). При срабатывании немедленно разрывает все активные TCP/UDP/gRPC/Vision сессии пользователя через `MemoryValidator.KickUser(email)` и гарантированно снимает блокировку по таймеру (по умолчанию **5 минут / 300с**) даже при сбое/рестарте панели или БД.
  - **Пороги срабатывания:** 1 совпадение для 100%-сигнатур (`bittorrent-tcp`, `bittorrent-http-tracker`, `bittorrent-dht`, `bittorrent-udp-tracker`, `bittorrent-utp-handshake`, `bittorrent-lsd`), 2 совпадения за 30с для `bittorrent-utp` (`ST_SYN`, с немедленным дропом первого пакета) + отдельный опциональный детектор шифрованного P2P-веера (MSE/PE fanout, выкл. по умолчанию).
  - **Встроенный RPC без новых портов и парсинга access.log:** передача снимка блокировок и досрочная разблокировка через существующий loopback `StatsService` gRPC.
- **X-UI бэкенд, JSON API и интерфейс:**
  - **Режим работы `torrentBlockerMode` (`Настройки → Общие`):** `auto` (по умолчанию — включается только на серверах с включённым `log.access`), `on` (всегда включена) или `off` (выключена); настройка длительности (`30–86400с`, по умолчанию `300с`), тумблер MSE/PE-веера и белый список email. При активности автоматически гарантирует `sniffing` на пользовательских входящих (без изменения настроек уже включённого sniffing).
  - **Журнал в PostgreSQL (`torrent_blocks`, автоподчистка до 500 записей) и JSON API (последние 50 записей по умолчанию):**
    - `GET` / `POST /panel/api/server/torrentBlocks?limit=50&filter=...` (доступен для `admin`, `monitor` и `node-sync` токенов).
    - `POST /panel/api/server/torrentBlocks/unblock` (`{"email":"..."}`) — досрочная разблокировка.
    - `POST /panel/api/server/torrentBlocks/clear` — очистка журнала.
  - **Главная страница X-UI:** новая кнопка **«Торрент-блокировки»** рядом с «Логи доступа» с модальным окном (статус модуля, обратный отсчёт активных блокировок, фильтр, автообновление 5с, ручная разблокировка, очистка и выгрузка JSON).

### `2026-12-28 16:40 (UTC+3)` — Релиз [`v3.13.0.13`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.13) — Фикс накопления TCP-сокетов/RAM/CPU на VLESS gRPC + таймаут хендшейка REALITY
- **Xray-core gRPC сервер (патч `15-xray-core-grpc-server-keepalive-and-readbuf.patch`):**
  - Включены безопасные дефолты `keepalive.ServerParameters` (`Time: 60s`, `Timeout: 30s`, `MaxConnectionIdle: 5m`) и `EnforcementPolicy` (`MinTime: 10s`, `PermitWithoutStream: true`), когда в `grpcSettings` не заданы таймауты: мёртвые полуоткрытые клиенты очищаются за 90с вместо 2 часов, а пустые HTTP/2 соединения с 0 стримов закрываются через 5 минут (активные тихие ИИ-стримы не затрагиваются вообще — `MaxConnectionIdle` считает только простой при 0 активных RPC, а HTTP/2 PING раз в 60с дополнительно защищает их от NAT/DPI-таймаутов).
  - `grpc.ReadBufferSize(16 KiB)` вместо `32 KiB` — вдвое меньше закреплённой RAM на каждое gRPC-соединение без потери скорости.
- **REALITY (обновлён патч `03-reality-loopback-template-cache-and-buffer-pool.patch`):**
  - Добавлен `15s` read-таймаут на фазу хендшейка (`ClientHello` / `ClientFinished` и захват шаблона) в `serverLoopback()` с немедленным сбросом после хендшейка/перед fallback, а 0-байтовые зависшие сканеры закрываются без лишнего подключения к Caddy.
- **X-UI (`internal/xray/gc_env.go`):**
  - Для серверов `>= 8 ГБ` RAM поднят `GOMEMLIMIT` с `50%` до `65%` (устраняет преждевременный GC thrashing на крупных транзитных gRPC-нодах).
- **Установщик (`install.sh` / `update.sh` / `x-ui.sh`):**
  - Автотюнинг сетевых очередей **RPS/RFS** под любой сервер (2..256+ ядер, NUMA-aware, с автозапуском `x-ui-rps.service`).
  - Принудительное создание PostgreSQL БД `xui` в кодировке `UTF8` (`LC_COLLATE 'C' LC_CTYPE 'C' TEMPLATE template0`) и автопересоздание пустых `LATIN1`/`SQL_ASCII`-баз.

### `2026-12-28 12:20 (UTC+3)` — Релиз [`v3.13.0.12`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.12) — Оптимизация CPU для 4-ядерных / 4 ГБ VPS и нод с локальным Caddy
- **REALITY (патч `03-reality-loopback-template-cache-and-buffer-pool.patch`, 100% идентичные wire-байты):**
  - **Кэш шаблона локального loopback-таргета (`127.0.0.1:*` / `[::1]:*`, TTL 10 мин):** для авторизованных VPN-клиентов REALITY больше не открывает повторный loopback-коннект к локальному Caddy (`127.0.0.1:7777`) на каждый хендшейк — используются свежий `random`, свежие эфемерные X25519/ML-KEM-768 ключи и закэшированный шаблон длин записей Caddy (`caddy` CPU падает с `25%` на 4 ядрах / `144%` на 72 ядрах до `~0%`, одновременно уходит loopback `%sys`/`%soft`). Все неавторизованные подключения (сканеры, цензор, браузер) по-прежнему прозрачно проксируются на живой Caddy с передачей исходного `ClientHello`.
  - **`sync.Pool` для 17 КБ буферов хендшейка + стековые `[32]byte` + ленивый `RemoteAddr().String()`:** убрано ~34 КБ мусора GC на каждый хендшейк (в том числе для внешних target).
- **Xray-core (патч `14-xray-core-zero-alloc-online-map.patch`):**
  - `common/net/address.go`, `app/stats/online_map.go`, `app/dispatcher/default.go`: zero-alloc `net.NetipAddr` и хранение `netip.Addr` вместо форматирования строки IP на каждом новом соединении.
- **X-UI (`gc_env.go`, `xray_perf.go`):**
  - **Исправлен порог RAM для 4 ГБ VPS (`gc_env.go`):** Linux на 4 ГБ VPS отдаёт `~3.82 GiB < 4 GiB`, из-за чего включался `GOGC=200`. Порог снижен до `3 GiB` и выставлен **`GOGC=400`** при безопасном потолке `GOMEMLIMIT=55%` (и `50%` на `≥8 GiB`) — в ~2 раза меньше циклов Go GC на 4 ядрах без риска OOM.
  - **Реальный обход `systemd-resolved` при `xrayDnsCacheEnable=true` (`xray_perf.go`):** для `freedom`-аутбаундов с дефолтной стратегией (`AsIs`/пусто) автоматически выставляется `domainStrategy: "UseIPv4v6"` (IPv4 сначала с откатом на IPv6 и системный DNS при ошибке), убирая нагрузку `systemd-resolved` (~15–19% CPU) с сохранением всех пользовательских стратегий.

### `2026-12-28 01:05 (UTC+3)` — Релиз [`v3.13.0.11`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.11) — Возврат штатного сбора системной статистики и истории графиков
- **Возвращено штатное поведение системных метрик 3X-UI (`internal/web/controller/server.go`, `web.go`):**
  - `RefreshStatus` и `XrayMetricsService.Sample` снова выполняются каждые **2 секунды 24/7** независимо от наличия открытых WebSocket-вкладок.
  - Восстановление (`RestoreSystemMetrics`) при запуске и сохранение 7-дневной истории системных графиков на диск (`PersistSystemMetrics` раз в минуту и при остановке панели) снова работают безусловно; настройка `metricsHistoryPersistEnable` полностью удалена из бэкенда, фронтенда и переводов.
  - Все внутренние оптимизации CPU/RAM (`01`–`13` в Xray-core, `O(1)` `sockstat`, кэширование пустых таблиц, `gzip.BestSpeed`, лёгкий `lastOnline`, PR `#7871`) сохранены.

### `2026-12-28 00:45 (UTC+3)` — Релиз [`v3.13.0.10`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.10) — Zero-buffer idle ReadV, 64-шардовый VLESS validator, zero-reflection Addons и бэкпорты оптимизаций сообщества
- **Xray-core (патч `13-xray-core-idle-readv-zero-alloc-vless-sniff-udp.patch`, 100% без изменения поведения протокола):**
  - **Zero-buffer idle `ReadVReader` (`common/buf/readv_*.go`, по мотивам `Jolymmiles/Xray-core` PR `#123`):** сокеты в простое больше не удерживают по 8–64 КБ буферов — буфер выделяется только внутри `rawConn.Read` после готовности дескриптора и сразу возвращается в пул при `EAGAIN` (сотни МБ–ГБ экономии RAM и нагрузки на Go GC при 100k+ idle-соединений).
  - **Co-located slab pool для `buf.New()` + zero-alloc `WriteString` (`common/buf/buffer.go`):** структура `Buffer` и её 8 КБ массив объединены в один `managedBuffer` (вдвое меньше аллокаций и сканируемых указателей Go GC на каждый буфер).
  - **64-шардовый cache-line-padded VLESS `MemoryValidator` (`proxy/vless/validator.go`):** 64 шарда с `RWMutex` + `map[[16]byte]*MemoryUser`, `O(1)` `GetCount()` через `atomic.Int64` (вместо скана 200k записей), ASCII-быстрый `normalizeEmail` без аллокаций и сохранённый ленивый `UserContext` (~45% меньше RAM и 0 аллокаций на каждый VLESS handshake при 200k клиентов).
  - **Zero-reflection VLESS `Addons` (`proxy/vless/encoding/addons.go`):** прямое кодирование/декодирование wire-формата `xtls-rprx-vision` без protobuf-рефлексии (с полным откатом на `proto.Unmarshal` для нестандартных тегов и проверкой UTF-8).
  - **Лимит буфера sniffing (`app/dispatcher/default.go`, по мотивам `Jolymmiles` PR `#88`):** жёсткий предел 32 КБ на буферизацию до завершения sniffing (защита от всплесков RAM на сломанных/медленных загрузках) + кэш `sessionPolicy` в `proxy/vless/inbound` и защита горячих `LogInfo`/`LogDebug` через `log.GetSeverity()` в `dispatcher`, `vless/inbound`, `raw/hub`, `raw/dialer`, `system_dialer`.
  - **Zero-alloc кэш `*net.UDPAddr` в `freedom` + пул указателей `OutBytesPool` (`proxy/freedom/freedom.go`, `proxy/vless/encryption/common.go`):** кэш последнего `net.Destination` → `*net.UDPAddr` (0 аллокаций на каждый UDP/QUIC-пакет вместо 2) и фикс боксинга `[]byte` из `XTLS/Xray-core` PR `#7497`.
  - **Быстрый IPv4-битмаск для одиночных CIDR + unmap `::ffff:` (`common/geodata/ip_matcher.go`, по мотивам `Jolymmiles` PR `#112`):** 1 побитовая операция вместо бинарного поиска `netipx.IPSet`.
  - **Устранение утечки OCSP-горутин на исходящих TLS-подключениях (`transport/internet/tls/config.go` + dialers, по мотивам `Jolymmiles` PR `#62`):** добавлен `GetClientTLSConfig`, пропускающий серверную загрузку сертификатов и фоновые тикеры при исходящем dial.
  - **Апстрим-фиксы стабильности `XTLS/Xray-core` после `v26.12.22`:** `#7752` (корректная инициализация `localhost` DNS + guard на info-лог) и `#7775` (защита от паники в SOCKS UDP ASSOCIATE при пустом `settings.ip`).
- **X-UI (`MHSanaei/3x-ui` PR `#7871`):**
  - Встроенные логи библиотеки `xray-core` перенаправлены в `internal/logger` (с соблюдением уровня логирования и записью в `3xui.log` / веб-просмотрщик), а повторяющиеся предупреждения схлопываются через `WarningCoalescer` (раз в 10 минут с счётчиком подавленных повторов, без фоновых горутин).

### `2026-12-27 23:55 (UTC+3)` — Релиз [`v3.13.0.9`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.9) — Глубокие оптимизации горячих путей Xray-core + экономия CPU/RAM на нодах X-UI
- **Xray-core (патч `12-xray-core-hotpath-copy-router-pipe-dns.patch`, 100% без изменения поведения):**
  - **Zero-alloc `buf.Copy`, `ReadVReader` и `BufferToBytesWriter` (`common/buf/`):** убраны аллокации среза/замыканий `[]dataHandler` и `readFn` на каждом TCP-соединении и `readv`-сисколле, убраны 3 `defer` на каждую запись `WriteMultiBuffer` + fast-path для одиночного буфера.
  - **Оптимизация `common/pipe` (`common/pipe/impl.go`):** убраны лишние сигналы `writeSignal`/`readSignal` при отсутствии ожидающих писателей и непустом буфере, а `ReadMultiBufferTimeout` проверяет уже буферизованные данные до создания `time.NewTimer`.
  - **Ленивое форматирование `errors.New` (`common/errors/errors.go`):** `runtime.FuncForPC` + кэш `sync.Map` вызываются только при реальном чтении `.Error()` или логировании (а не на каждом внутреннем `io.EOF` / `ErrClose`).
  - **Ускорение маршрутизатора (`app/router/`):** встроены стековые `[1]net.IP` массивы в `session.Context` (0 heap-аллокаций на `GetSourceIPs`/`GetTargetIPs`/`GetLocalIPs`), однократный ASCII-lowercase домена на все правила, пропуск обёртки `*ConditionChan` для правил с 1 условием.
  - **Устранение двойного DNS-запроса на каждом direct TCP-соединении (`proxy/freedom/freedom.go`, `app/dns/`):** `freedom` переиспользует IP, уже разрешённый для проверки приватных адресов (с сохранением RFC 6555 Happy Eyeballs для смешанных v4+v6 и откатом на домен при ошибке); precomputed `defaultClients` и защита debug-форматирования в `app/dns/dns.go`; 1 аллокация вместо 3 в `localdns`.
- **X-UI и PostgreSQL (авто-экономия ресурсов на standalone-нодах):**
  - **Кэш пустых таблиц (`presence_cache.go`) + idle fast-paths в фоновых джобах:** `NodeTrafficSyncJob`, `NodeHeartbeatJob`, `MtprotoJob`, `AmneziaWGJob`, `TuicJob`, `OutboundSubscriptionJob` и `InboundMoveJob` кэшируют «0 записей в БД» на 30с и мгновенно сбрасываются через GORM write-хуки + post-commit инвалидацию при добавлении любой ноды/сайдкар-инбаунда/подписки — 0 лишних SQL-запросов, горутин и `os.ReadDir` на нодах, с полной работоспособностью при подключении любой функции.
  - **Адаптивный `RefreshStatus` + настройка `metricsHistoryPersistEnable` (выкл. по умолчанию):** сбор системных метрик и `XrayMetricsService.Sample` работают раз в **2с**, когда открыт браузер (WebSocket), и автоматически замедляются до **10с** в простое; минутная и shutdown-запись 7-дневной истории на диск отключена по умолчанию (живые графики в ОЗУ работают, включается тумблером в Настройки → Общие).
  - **`gzip.BestSpeed` + лёгкий `/panel/api/clients/lastOnline`:** сжатие API переведено с уровня 6 на `BestSpeed` (1), `/panel/api/clients/lastOnline` по умолчанию опускает клиентов с `last_online = 0` (`?includeZero=1` для полного списка), добавлен покрывающий частичный индекс PostgreSQL `idx_ct_last_online_pos`.
  - **Дополнительные zero-overhead оптимизации:** убран 8 МБ срез `live` на 400k счётчиков в `internal/xray/api.go`, закэшировано число физических ядер CPU (убран парсинг 120 КБ `/proc/cpuinfo` на каждом тике), zero-clone fast-path в `canonicalizeClientTraffic`, интернирование `[]int` в `loadAllClientInboundAggregated` (1 слайс вместо 200k в `ClientService.List()`).

### `2026-12-27 23:15 (UTC+3)` — Релиз [`v3.13.0.8`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.8) — Оптимизации CPU и RAM для нод (100% без изменения поведения)
- **Xray-core (патч `11-xray-core-lockfree-router-balancer-observatory-quic.patch`):**
  - **Lock-free `OutboundManager` (`app/proxyman/outbound/outbound.go`):** убран глобальный `RWMutex` с `GetHandler`, `GetDefaultHandler` и `Select` через неизменяемый `atomic.Pointer[outboundSnapshot]` + zero-alloc ключ для одиночных селекторов.
  - **Race-free и zero-alloc `Observatory` + lock-free `RoundRobinStrategy` (`app/observatory/observer.go`, `app/router/balancing.go`, `strategy_random.go`):** устранён data race на `o.status`, убраны `sync.Mutex` (заменён на `atomic.Uint64`) и аллокации `map`/`slice` на каждом соединении через балансир.
  - **`O(1)` `UserMatcher` и `InboundTagMatcher` (`app/router/condition.go`):** списки пользователей >8 (правила `user: [...]`) и тегов переводятся в хэш-таблицу вместо линейного сканирования на каждом соединении.
  - **Zero-alloc быстрый отказ в `SniffQUIC` (`common/protocol/quic/sniff.go`):** проверка заголовка и версии QUIC до выделения 32 КБ + 8 КБ буферов на каждом non-QUIC UDP пакете.
  - **`pipe.NewWithLimit` (`common/pipe/pipe.go`, `app/dispatcher/default.go`):** убраны лишние аллокации `[]Option` и замыкания на каждом соединении.
- **X-UI и PostgreSQL (ноды со 100k–200k клиентов и 150k+ сокетов):**
  - **`O(1)` подсчёт TCP/UDP сокетов (`internal/util/sys/sys_linux.go`):** вместо чтения ~25 МБ `/proc/net/tcp[6]` и `/proc/net/udp[6]` каждые 2 секунды читаются ~400 байт `/proc/net/sockstat[6]` (с прозрачным откатом на старый метод при отсутствии файла).
  - **Кэширование разбора шаблона Xray:** `XrayMetricsService.Sample` (@2s) и `AmneziaWGJob` (@10s) больше не вызывают `json.Unmarshal` на всём 50–200 КБ шаблоне Xray при неизменном конфиге.
  - **Стриминг `/panel/api/clients/lastOnline` (`inbound_node.go`):** чтение `email, last_online` напрямую из `sql.Rows` без промежуточного слайса на 200k структур `ClientTraffic` (−32…50 МБ RAM и 3–5× быстрее).
  - **Ускорение `/panel/api/inbounds/list/slim` и `clients/list`:** zero-copy `attachClientStats` для одиночного инбаунда, `O(1)` пропуск 200k-строчного backfill-JOIN при отсутствии сторонних `inbound_id` (+ индекс `idx_ct_inbound_id`), и ранняя проверка `hasFreshGlobalTraffic` до аллокации 200k-указателей.
  - **Компактная сборка `config.json` при рестарте Xray (`blobless.go`):** типизированный `[]bloblessRuntimeClient` из `sql.Rows` вместо 200k `map[string]any` (−150 МБ пиковой RAM на рестарте).
  - **In-place сдвиг буфера метрик (`metric_history.go`):** убраны периодические реаллокации 16 серий истории.

### `2026-12-27 20:05 (UTC+3)` — Релиз [`v3.13.0.7`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.7) — Глубокие кодовые оптимизации CPU (Xray-core патчи `09`–`10` + PostgreSQL) и чистка настроек
- **Удалены настройки `xrayFastSniffingEnable` («Оптимизация Sniffing Xray (routeOnly)») и `xrayLowLogEnable` («Минимальное логирование Xray»):** конфиги `sniffing` и `log` больше не переопределяются панелью; оставлены только **«Сбор IP пользователей и проверка лимитов»** (выкл. по умолчанию) и **«Встроенный DNS-кэш Xray»** (вкл. по умолчанию).
- **Новые кодовые оптимизации CPU в Xray-core (`09`–`10`, 100% без изменения поведения протокола):**
  - **128-шардовые cache-line-padded счётчики (`09-xray-core-sharded-global-counters-and-fast-querystats.patch`):** глобальные счётчики `inbound>>>` и `outbound>>>` используют 128 изолированных по 64-байтным кэш-линиям шардов с per-P `sync.Pool` привязкой — полностью устранён кросс-NUMA cache-line ping-pong на 72 ядрах на каждом пакете (при этом пер-юзерные счётчики остаются компактными 8-байтными).
  - **Быстрый `QueryStats`:** один смежный срез `[]Stat` вместо 200k–400k отдельных heap-аллокаций `*Stat` каждые 10 секунд.
  - **Lock-free логирование (`10-xray-core-lockfree-log-and-hotpath-cpu.patch`):** `app/log/Instance.Handle()` переведён с глобального `sync.RWMutex` на неизменяемый снимок `atomic.Pointer[logState]`, плюс при `access: "none"` пропускаются аллокации `AccessMessage`, `context.WithValue` и склейка строки `Detour` на каждом соединении.
  - **Lock-free `ActivityTimer` (`common/signal/timer.go`):** `chan struct{}` (бравший `hchan.lock` на каждом пакете!) заменён на `atomic.Bool` — 0 блокировок, 0 аллокаций канала на 124k соединений.
  - **Lock-free `cachedReader` + zero-alloc `Sniffer` (`app/dispatcher/`):** убран `sync.Mutex` с каждого uplink-пакета после окончания sniffing; 5 stateless-снифферов вынесены в общий слайс + стековый буфер в `Sniff()`.
  - **Оптимизации Vision и VLESS (`proxy/proxy.go`, `proxy/vless/inbound/inbound.go`):** в `XtlsPadding` системный вызов `crypto/rand.Int` + `big.Int` заменён на ChaCha8 `math/rand/v2.IntN` (0 сисколлов, 0 аллокаций); zero-copy `tlsRecordEnd` для одиночного буфера; убрана безусловная склейка debug-строк в `ReshapeMultiBuffer`; начальный 8 КБ буфер VLESS-подключения переведён с `make([]byte, 8192)` на пул `buf.New()`.
- **Оптимизации PostgreSQL в X-UI (устранение полных сканов на 200k строках каждые 10 секунд):**
  - Добавлены частичные индексы **`idx_ct_quota_exceeded`** (`WHERE enable = true AND total > 0 AND up + down >= total` — 0 КБ для клиентов в пределах лимита, сохраняет HOT-обновления) и **`idx_ct_auto_renew`** (`WHERE (reset > 0 OR reset_day > 0 OR reset_weekday > 0) AND expiry_time > 0`).
  - В `autoRenewClients` подзапрос `WHERE email IN (SELECT ... 200k rows)` переписан на коррелированный `EXISTS`, использующий `idx_ct_auto_renew`; в `disableInvalidInbounds` убран лишний `UPDATE`, когда `SELECT` вернул 0 строк.

### `2026-12-27 19:15 (UTC+3)` — Релиз [`v3.13.0.6`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.6) — Крупная оптимизация CPU для Xray-core, X-UI и PostgreSQL (72 ядра / 100k–200k клиентов)
- **Оптимизации Xray-core `26.12.22+singbox` (патчи `06`–`08` + `GOAMD64=v3`):**
  - **Автовыбор сборки `GOAMD64=v3` (AVX2 + BMI2 + AES-NI):** CI собирает `x-ui-linux-amd64-v3.tar.gz` и `Xray-linux-64-v3.zip` рядом с универсальной `amd64` (`v1`); `install.sh`, `update.sh` и `downloadXRay` автоматически определяют флаги `/proc/cpuinfo` и ставят `-v3` (с прозрачным откатом на `amd64` на старых CPU).
  - **Lock-free горячий путь статистики (`06-xray-core-stats-lockfree-hotpath.patch`):** в `app/stats/manager.go` добавлен `sync.Map` кэш `GetOrRegisterUserStats` + fast-path `RLock` в `GetOrRegisterCounter`/`GetOrRegisterOnlineMap` — устранён глобальный write-lock и склейка строк на каждом новом подключении.
  - **Ленивый `context.WithCancel` в VLESS (`07-xray-core-vless-lazy-user-context.patch`):** контексты отмены создаются только для реально подключившихся пользователей, а не для 100k–200k оффлайновых.
  - **Kernel zero-copy `splice(2)` для `socks` outbound (`08-xray-core-socks-outbound-splice.patch`):** в `proxy/socks/client.go` добавлен `CopyRawConnIfExist` (как в `freedom`) для TCP downlink через `vps-psiphon` и другие SOCKS5 outbound.
- **Оптимизации X-UI и PostgreSQL:**
  - **Частичный индекс `idx_clients_limit_ip_pos`** на `clients (id) WHERE limit_ip > 0` (убирает Seq Scan по 200k строкам в PostgreSQL).
  - **Zero-alloc парсер статистики в `GetTraffic` (`internal/xray/api.go`):** убраны регулярные выражения и аллокации `ClientTraffic` для неизменившихся оффлайновых счётчиков.
  - **Умный Go GC тюнинг (`GOGC` / `GOMEMLIMIT`):** для `xray` автоматически выставляется `GOGC=300` (при ≥4 ГБ RAM) и `GOMEMLIMIT=50% RAM` (переопределяется через `XRAY_GOGC` / `XRAY_GOMEMLIMIT`), для `x-ui` — `GOGC=200`.
  - **Новые переключатели в Настройках панели (вкладка «Общие»):**
    - **Сбор IP пользователей и проверка лимитов (`clientIpTrackingEnable`)** — **выключено по умолчанию** (экономит CPU X-UI, Xray API и PostgreSQL, когда `limitIp` не используется).
    - **Встроенный DNS-кэш Xray (`xrayDnsCacheEnable`)** — **включено по умолчанию** (подставляет кэширующий `1.1.1.1`/`8.8.8.8`, если в шаблоне не заданы свои DNS — снимает нагрузку с `systemd-resolved`).
    - **Минимальное логирование Xray (`xrayLowLogEnable`)** — **включено по умолчанию** (`loglevel=none`, `access=none`, с сохранением явного `debug`).
    - **Оптимизация Sniffing (`xrayFastSniffingEnable`)** — **включено по умолчанию** (`routeOnly=true` на пользовательских входящих + исключение лишнего `quic`-сниффинга).
- **Установщик и апдейтер (`install.sh` / `update.sh`):** добавлено безопасное обнаружение и завершение реально зависших `apt`/`dpkg`-локов + потоковый вывод `apt-get`.

### `2026-12-27 17:25 (UTC+3)` — Релиз [`v3.13.0.5`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.5) — Маркировка ядра Xray `26.12.22+singbox`
- Встроенное пропатченное ядро Xray теперь возвращает версию **`26.12.22+singbox`** (`common/version/version.go`: `String()`), при этом байты протокола `Major/Minor/Patch` остаются `26/12/22` без изменений в REALITY handshake.
- В каталоге версий Xray (`internal/web/service/server.go`) и `VersionModal.tsx` добавлена полная поддержка суффиксов вида `+singbox` (включая `encodeURIComponent` при установке).
- Позволяет панели, `XuiManagerController` и расширению мгновенно отличать наше кастомное ядро от оригинального `26.12.22` прямо по web-API без SSH SHA-256 проверок.

### `2026-12-27 16:55 (UTC+3)` — Релиз [`v3.13.0.4`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.4) — Онлайн на входящих, возврат `suburl`, фолбэк GitHub через исходящие и 4-значные версии
- **Исправлены счётчики клиентов и «В сети» на странице входящих (`InboundsPage`):**
  - Страница входящих переведена на серверный `summaryMode` (`/panel/api/inbounds/summary` + постраничный `/panel/api/inbounds/:id/clients`), поэтому вместо `0 0 В сети: 0` отображаются точные количества клиентов и живой онлайн (2k+), а объём передаваемого в браузер JSON сокращён с ~25 МБ до ~1 КБ.
  - В `GetInboundSummaries` и `GetInboundBadgeClients` добавлена гарантия непустого `panelGuid` для локального онлайна.
- **Возвращён `suburl` (сервер, страницы и настройки подписок):**
  - Восстановлены `sub.NewServer()` в `main.go`, `RemoteRoutingJob` в `web.go`, настройки `GetSubEnable`/`GetHappLinkEnable`/`GetSubJsonEnable`/`GetSubClashEnable`, страница `subpage.html` (`pages/sub/`) и вкладки подписок в Настройках.
  - Спонсоры и Dependabot остаются полностью удалены.
- **Автоматический поочерёдный фолбэк GitHub через исходящие прокси Xray:**
  - В Go (`DoGitHubRequest` / `WithGitHubFallbackClient`) при недоступности GitHub напрямую (или 403/429/5xx) все запросы проверки обновлений панели, скачивания `update.sh`, списка/архивов Xray и GeoIP/GeoSite поочерёдно перебирают настроенные `socks`/`http` outbounds из конфига Xray (`psiphon_1`, `psiphon_2`, ...), с удалённым DNS (`socks5h://`).
  - Аналогичный поочерёдный перебор исходящих прокси из `/usr/local/x-ui/bin/config.json` добавлен в `update.sh`, `install.sh` и `x-ui.sh`.
- **4-значная нумерация версий (`3.13.0.x`):**
  - Поддержка 4-компонентных версий добавлена в `internal/util/version`, `x-ui.sh`, `install.sh`, `update.sh` и `.github/workflows/release.yml`.
  - Все предыдущие релизы переименованы в единый формат: `v3.13.0` → `v3.13.0.0`, `v3.13.1` → `v3.13.0.1`, `v3.13.2` → `v3.13.0.2`, `v3.13.3` → `v3.13.0.3`.

### `2026-12-27 16:38 (UTC+3)` — Релиз [`v3.13.0.3`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.3) — Исправление паники `x-ui migrate` на blobless PostgreSQL
- Устранён `SIGSEGV` (`nil pointer dereference` в `ListForInbound`) при повторном запуске `x-ui migrate` / `update.sh` на blobless-серверах (внутри `openPanelDatabase` миграция выполняется до публикации `database.GetDB()`).
- В `migrationRequirements(tx)` добавлен быстрый путь для blobless-инбаундов (`INSERT ... SELECT ... NOT EXISTS ... ON CONFLICT (email) DO NOTHING`, `migrate_50k = 208 ms` на 50k клиентах в CI) и батч-проверка `WHERE email IN ?` для legacy-миграций.
- Добавлен регрессионный CI-тест `TestBloblessMigrateOnNilPublishedDB`.

### `2026-12-27 16:23 (UTC+3)` — Релиз [`v3.13.0.2`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.2) — Исправление списка версий Xray
- В окне **«Обновления Xray»** вместо тегов панели отображаются реальные дедуплицированные версии нашего кастомного Xray (`v26.12.22` + будущие сборки из `MaNixBlacks/x-ui` или тегов `xray-vX.Y.Z`) с корректной отметкой текущей версии.
- Добавлены `TestGetXrayVersionsCatalogAndResolution` и прогон `TestUpdateXray` в CI.

### `2026-12-27 15:59 (UTC+3)` — Релиз [`v3.13.0.1`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.1) — O(1) Blobless PostgreSQL Edition
- Истинное `O(1)` хранение клиентов для локальных Xray-протоколов (`vless`, `vmess`, `trojan`, `shadowsocks`, `hysteria`, `masque`) без JSON-блоба `inbounds.settings["clients"]`, батч-обновление трафика через `jsonb_to_recordset`, частичные индексы, `fillfactor=70`, `PrepareStmt: true`, пул `32/32`, `XUI_TRAFFIC_POLL_INTERVAL=10s`, `[SLOW_OP]` логгер.
- Замеры CI на живом PostgreSQL 17 (50 000 клиентов на 1 inbound): создание `22–39 ms`, обновление `11–19 ms`, удаление `32–59 ms`, сохранение inbound `5–10 ms`, тик трафика (1 500 активных + 48 500 idle) `158–261 ms`.
- `install.sh` и `update.sh` переведены только на PostgreSQL с автотюнингом `99-xui-tuning.conf` (`synchronous_commit = off`, параметры по RAM) и автопереносом с SQLite с бэкапом и откатом.
- Полностью удалены спонсоры (backend + UI) и `.github/dependabot.yml`.

### `2026-12-27 15:18 (UTC+3)` — Релиз [`v3.13.0.0`](https://github.com/MaNixBlacks/x-ui/releases/tag/v3.13.0.0) — Базовый кастомный релиз с Xray `v26.12.22`
- Импортирован официальный `MHSanaei/3x-ui v3.13.0` (`522ad1e4b1da`).
- Вшит кастомный **Xray-core `v26.12.22` (`Karing Compatible`)** с 4 патчами в [`xray-patches/`](xray-patches/) (классический `X25519` для Karing, фикс `padding: -4` `#7243`, фикс `tls: bad record MAC` в Vision `#6794`).
- Все обновления панели, Xray и GeoIP/GeoSite переведены на `MaNixBlacks/x-ui` (`linux/amd64` + `linux/arm64`).

Подробный технический список изменений также ведётся в [`CUSTOMIZATIONS.md`](CUSTOMIZATIONS.md).

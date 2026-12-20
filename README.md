<div align="center">

# 🎧 Zapret Discord YouTube Linux 📺

### Форк с поддержкой zapret2 (nfqws2) и быстрым автоподбором стратегий

[![zapret](https://img.shields.io/badge/zapret-v72.9-blue?style=flat-square)](https://github.com/bol-van/zapret)
[![zapret2](https://img.shields.io/badge/zapret2-v1.0.8-green?style=flat-square)](https://github.com/bol-van/zapret2)
[![upstream](https://img.shields.io/badge/upstream-Sergeydigl3%2Fzapret--discord--youtube--linux-lightgrey?style=flat-square)](https://github.com/Sergeydigl3/zapret-discord-youtube-linux)

</div>

> **Это форк проекта [Sergeydigl3/zapret-discord-youtube-linux](https://github.com/Sergeydigl3/zapret-discord-youtube-linux).**
> Основное отличие — полноценная поддержка **zapret2 / nfqws2**, портированные
> стратегии, подбор по результатам `blockcheck2` и переработанный `auto_tune.sh`.
>
> Оригинальный проект основан на стратегиях [Flowseal](https://github.com/Flowseal/zapret-discord-youtube)
> и движке [zapret](https://github.com/bol-van/zapret) / [zapret2](https://github.com/bol-van/zapret2) от bol-van.

Поддерживаются оба поколения движка:

- **nfqws** — zapret 1, стратегии `.bat`;
- **nfqws2** — zapret 2, стратегии `.nfqws2`.

Движок определяется автоматически по расширению файла стратегии.

<div align="center">

[Быстрый старт](#быстрый-старт) • [Что нового](#что-нового-в-этом-форке) • [Стратегии](#стратегии-zapret2-nfqws2) • [Автоподбор](#автоматический-подбор-стратегий) • [Поддержка](#поддержка-и-помощь)

</div>

---

## Что нового в этом форке

- **Поддержка zapret2 (`nfqws2`)** — парсинг `.nfqws2`, запуск с `--lua-init`,
  корректный сброс прав до владельца проекта, чтобы читались `lists/` и `bin/`.
- **Скачивание zapret2** — `./service.sh download-deps -z2 v1.0.8`
  (или обе версии сразу через `--default`).
- **Новые стратегии zapret2** в `custom-strategies/`:
  `general2` … `general6` с разными TCP TLS desync-профилями.
- **Конвертер стратегий `.bat` → `.nfqws2`** — `convert_zapret1_to_zapret2.py`
  и команда `./service.sh convert`: поддерживает старые winws-стратегии и
  нативные winws2-стратегии Flowseal, синхронизирует недостающие Lua-файлы и
  блобы в `zapret-latest` без перезаписи существующих файлов и проверяет
  результат через `nfqws2 --dry-run`. Результаты по умолчанию попадают в
  `generated-strategies/` — этот каталог исключён из git и автоматически
  перегенерируется при обновлении Flowseal через `download-deps`.
- **Имена стратегий с пробелами и скобками** поддерживаются без переименования
  файлов. Конфиг разбирается построчно, поэтому `strategy=general (ALT).nfqws2`
  работает и в кавычках, и без них; старые underscore-имена тоже принимаются.
- **Стратегия по умолчанию `general3`** — `fake TLS + multidisorder:pos=host+1`.
  Этот вариант был общим победителем `blockcheck2` для YouTube, googlevideo
  и Discord на TLS 1.2/1.3.
- **Новый `auto_tune.sh` v0.3** — быстро перебирает стратегии, проверяет
  TLS 1.2, TLS 1.3 и (опционально) QUIC, не меняет `conf.env`, перед проверками
  останавливает `nfqws`/`nfqws2` и очищает правила nftables/iptables, а после
  теста восстанавливает сервис и не оставляет временных процессов.
- **Исправления инфраструктуры** — `config set` теперь загружает init-backend,
  а остановка процессов использует точное совпадение `pkill -x nfqws/nfqws2`
  и не убивает чужие shell-команды.

---

## Быстрый старт

```bash
git clone https://github.com/Yinkahah/zapret-discord-youtube-linux2.git
cd zapret-discord-youtube-linux2

./service.sh download-deps --default
./service.sh
```
`download-deps` скачает `nfqws`, `nfqws2`, Lua-библиотеки и набор стратегий.
Бинарники и списки специально не хранятся в git — их не нужно коммитить.

Дальше интерактивное меню предложит запуск, установку сервиса или настройку.

> 💡 **Работа без пароля:** `./service.sh setup-permissions` — настроит NOPASSWD
> для `nft`/`iptables`, `nfqws`/`nfqws2` и `pkill`.

### Требования

- Linux с **nftables** (рекомендуется) или **iptables**;
- `bash`, `curl`, `git`; `python3` — для конвертера стратегий (`./service.sh convert`);
- права root или `sudo` для файрвола и запуска `nfqws`/`nfqws2`;
- поддерживаемые архитектуры: **x86_64, ARM, MIPS и другие**
  (бинарник определяется автоматически).

Поддерживаемые системы инициализации: **systemd, OpenRC, runit, s6, dinit**.

---

## О версиях

Адаптер по умолчанию использует:

- **nfqws** (zapret 1): `v72.9` — `ZAPRET_RECOMMENDED_VERSION` в `src/lib/constants.sh`;
- **nfqws2** (zapret 2): `v1.0.8` — `ZAPRET2_RECOMMENDED_VERSION` в `src/lib/constants.sh`;
- **Стратегии**: [коммит ef19845a801e4e743f7bdfdbd58f9745c6adbd60](https://github.com/Flowseal/zapret-discord-youtube/commit/ef19845a801e4e743f7bdfdbd58f9745c6adbd60)
  — `MAIN_REPO_REV` в `src/lib/constants.sh`.

Изменить версии можно так:

```bash
# Интерактивный выбор версий
./service.sh download-deps

# Обе версии одной командой
./service.sh download-deps -z v72.9 -z2 v1.0.8 -s main

# Только zapret2
./service.sh download-deps -z2 v1.0.8

# Вручную — отредактировать константы в src/lib/constants.sh
```

---

# Использование

## Интерактивный режим

```bash
./service.sh
```

Меню предлагает:

1. **Запустить** — выбор интерфейса, GameFilter и стратегии, запуск в терминале;
2. **Управление сервисом** — установка, удаление, перезапуск системного сервиса;
3. **Изменить конфигурацию** — редактирование `conf.env`;
4. **Управление зависимостями** — загрузка и обновление `nfqws`, `nfqws2`, стратегий;
5. **Управление ярлыком** — создание или удаление ярлыка в меню приложений;
6. **Настроить работу без пароля** — NOPASSWD для `nft`/`iptables`, `nfqws`/`nfqws2` и `pkill`;
7. **Сменить режим ipset** — переключение режима работы списков;
8. **Конвертировать стратегии** — `.bat` (zapret1 и нативные zapret2) → `.nfqws2`.

## Конфигурация (`conf.env`)

Создайте файл `conf.env` в корне проекта:

```bash
# .bat    — стратегия zapret1 (nfqws)
# .nfqws2 — стратегия zapret2 (nfqws2)
strategy="general3_(FAKE_TLS_MULTIDISORDER).nfqws2"
interface=any
gamefiltertcp=false
gamefilterudp=false
firewall_backend=auto
```

Движок определяется автоматически:

- `*.bat` → `nfqws` (zapret 1);
- `*.nfqws2` → `nfqws2` (zapret 2).

GameFilter поддерживается только стратегиями zapret1. Для `.nfqws2`
параметры `gamefiltertcp`/`gamefilterudp` игнорируются.

## Управление зависимостями

```bash
# Интерактивный выбор версий nfqws, nfqws2 и стратегий
./service.sh download-deps

# Рекомендованные версии без вопросов
./service.sh download-deps --default

# Конкретные версии
./service.sh download-deps -z v72.9 -z2 v1.0.8 -s main

# Только zapret2
./service.sh download-deps -z2 v1.0.8

# Список доступных стратегий
./service.sh strategy list
```

---

## Стратегии zapret2 (`.nfqws2`)

Стратегии лежат в `custom-strategies/`, `generated-strategies/` или
`zapret-latest/` и имеют расширение `.nfqws2`. Это обычные bash-файлы
с массивами аргументов `nfqws2`:

```bash
ZAPRET2_TCP_PORTS="80,443"
ZAPRET2_UDP_PORTS="443"

ZAPRET2_BLOBS=(
    "quic_google:@bin/quic_initial_www_google_com.bin"
)

ZAPRET2_ARGS=(
    "--filter-udp=443 --filter-l7=quic --payload=quic_initial --lua-desync=fake:blob=quic_google:repeats=11"
    --new
    "--filter-tcp=443 --filter-l7=tls --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls"
)
```

Особенности формата:

- `ZAPRET2_TCP_PORTS` / `ZAPRET2_UDP_PORTS` используются для правил файрвола;
- `ZAPRET2_BLOBS` загружает бинарные данные: `имя:@путь_к_файлу`
  (путь относительно `zapret-latest/`);
- `ZAPRET2_ARGS` — аргументы `nfqws2`; каждый элемент может содержать
  несколько аргументов через пробел;
- `--new` разделяет независимые desync-профили;
- встроенные блобы (`fake_default_tls`, `fake_default_http`,
  `fake_default_quic`) можно использовать без `--blob`.

Имена стратегий могут содержать пробелы, скобки и дефисы — указывайте их
в кавычках:

```bash
./service.sh config set "general (ALT).nfqws2"
./service.sh run -s "general (ALT).nfqws2" -i any
```

Репозиторий Flowseal клонируется без переименования файлов, поэтому
`general (ALT).bat` остаётся с пробелами и скобками. Старые underscore-имена
(`general_(ALT)`, `general_(FAKE_TLS_AUTO_ALT3).nfqws2`) тоже принимаются:
парсер сам находит соответствующий файл. Если указано имя без расширения,
сначала выбирается `.nfqws2`, затем `.bat`.

`custom-strategies/` — отслеживаемые git пользовательские стратегии.
`generated-strategies/` — производный кэш: он создаётся конвертером из
`.bat`-файлов Flowseal, исключён из git и полностью перезаписывается при
`./service.sh download-deps`. Правки в этом каталоге будут потеряны; если
нужна своя версия стратегии, положите её в `custom-strategies/` — она имеет
приоритет над сгенерированной.

### Переключение стратегий

```bash
# Текущая стратегия по умолчанию
./service.sh config set "general3_(FAKE_TLS_MULTIDISORDER).nfqws2"

# Альтернативы для другого провайдера
./service.sh config set "general4_(FAKE_TLS_MULTISPLIT).nfqws2"
./service.sh config set "general5_(WSSIZE_FAKE_TLS_MULTIDISORDER).nfqws2"
./service.sh config set "general6_(FAKE_TLS_ONLY).nfqws2"

# Исходная портированная стратегия
./service.sh config set "general2_(FAKE_TLS_AUTO_ALT3).nfqws2"

# Нативная стратегия Flowseal с пробелами в имени
./service.sh config set "general (ALT).nfqws2"

# Откат на zapret1
./service.sh config set "general (FAKE_TLS_AUTO_ALT3).bat"
```

---

## Конвертация стратегий (`.bat` → `.nfqws2`)

Конвертер `convert_zapret1_to_zapret2.py` доступен через `service.sh`:

```bash
# Перегенерировать все .bat из zapret-latest -> generated-strategies
./service.sh convert
# то же самое через конвертер (нужен --force для перезаписи)
./service.sh convert --all --force

# Все .bat из клона Flowseal (включая нативные winws2-стратегии)
./service.sh convert --all --force --input-dir /path/to/Flowseal/zapret-discord-youtube

# Один файл в указанный путь (--force нужен только для перезаписи)
./service.sh convert -o custom-strategies/test.nfqws2 \
    "zapret-latest/general (FAKE_TLS_AUTO_ALT3).bat"

# Не копировать отсутствующие Lua-файлы и блобы в zapret-latest
./service.sh convert --all --force --no-sync-assets

# Справка по команде и все опции конвертера
./service.sh convert --help
python3 convert_zapret1_to_zapret2.py --help
```

По умолчанию результаты пишутся в `generated-strategies/` — этот каталог
исключён из git. При `./service.sh download-deps` конвертация всех `.bat`
из свежего клона Flowseal выполняется автоматически; новый набор сначала
собирается во временном каталоге и заменяет старый только после успешной
проверки.

Исходные `.bat` не изменяются. Существующий `.nfqws2` по умолчанию не
перезаписывается — для перезаписи используйте `--force`.

Что поддерживается:

- **старые стратегии zapret1 (`winws.exe`)** — табличная конвертация
  `--dpi-desync` в `--lua-desync` (`fake`, `multisplit`, `multidisorder`,
  `fakedsplit`, `hostfakesplit`, `syndata`), TTL/autottl, fooling, `seqovl`,
  блобы и порты; `syndata`/`wssize` становятся zero-phase действиями до
  `--payload`; неподдерживаемые опции и действия пропускаются с предупреждением;
- **нативные стратегии zapret2 (`winws2.exe`)** — определяются по `winws2.exe`,
  `--lua-desync` или `--wf-tcp-out`/`--wf-udp-out` и не прогоняются через
  эвристики zapret1:
  - `--wf-tcp-out`/`--wf-udp-out` и `--wf-tcp`/`--wf-udp` переносятся в
    `ZAPRET2_TCP_PORTS`/`ZAPRET2_UDP_PORTS`;
  - `--blob` и `lua/blobs.lua` раскрываются в `ZAPRET2_BLOBS` с путями
    `@bin/...`;
  - `%BIN%`, `%LISTS%`, `%LUA%`, переменные YouTube WS из `service.bat` и
    `utils/youtube_ws.enabled` раскрываются в относительные пути;
  - `--lua-init` сохраняет существующие Lua-файлы Flowseal
    (`--lua-init=@lua/...`), отсутствующие custom Lua пропускаются с
    предупреждением, для `zapret-lib.lua`/`zapret-antidpi.lua` используется
    fallback на `zapret2-latest/lua`;
  - `--name` сохраняется в комментарии профиля, `--template`, `--import`,
    `--out-range`, `--ipcache-*` и другие опции `nfqws2` сохраняются;
  - между профилями расставляется `--new`, глобальные `--lua-init` переносятся
    в первый профиль;
  - действия `--lua-desync`, для которых нет функции в доступных Lua-файлах,
    пропускаются с предупреждением;
- **синхронизация runtime-ресурсов**: отсутствующие Lua-файлы и блобы, на
  которые ссылается стратегия, копируются из `--zapret-dir` в `--runtime-dir`
  (по умолчанию `zapret-latest`). Существующие файлы **не перезаписываются**;
  если файл уже есть и отличается, выводится предупреждение. Копирование
  отключается флагом `--no-sync-assets`;
- **проверка результата**: после генерации выполняется `nfqws2 --dry-run` во
  временном sandbox с симлинками и пустыми заглушками пользовательских списков,
  исходный каталог при этом не изменяется. Флаг `--no-validate` отключает
  проверку.

Ограничения:

- GameFilter не поддерживается zapret2: профили только с `%GameFilterTCP%`/
  `%GameFilterUDP%` пропускаются, а эти порты удаляются из глобальных портов —
  с предупреждениями;
- Windows-специфичные `--wf-tcp-empty` и прочие WinDivert-фильтры (кроме
  переноса портовых) пропускаются с предупреждением;
- полного 1:1 эмулирования Lua-движка zapret1 нет: сложные и редкие действия
  пропускаются с предупреждениями.

Дополнительные опции конвертера: `--zapret-dir DIR` (каталог с `bin/`,
`lists/`, `lua/`; по умолчанию берётся каталог входного `.bat`, если там есть
`bin/` и `lists/`, иначе `zapret-latest`), `--runtime-dir DIR`, `--nfqws2 FILE`,
`--lua-dir DIR`, `-q/--quiet`.

---

## Запуск zapret

```bash
# Интерактивный режим
./service.sh run

# Загрузка из конфигурационного файла
./service.sh run --config conf.env

# Прямые параметры
./service.sh run -s "general3_(FAKE_TLS_MULTIDISORDER).nfqws2" -i any
./service.sh run -s "general (FAKE_TLS_AUTO_ALT3).bat" -i enp0s3 -gt -gu
```

`run` запускает движок в текущем терминале и блокирует его до `Ctrl+C`.

## Управление системным сервисом

```bash
# Интерактивное меню
./service.sh service

# Установить и запустить
./service.sh service install

# Статус
./service.sh service status

# Запуск / остановка / перезапуск
./service.sh service start
./service.sh service stop
./service.sh service restart

# Удалить сервис
./service.sh service remove
```

## Управление конфигурацией

```bash
# Показать текущую конфигурацию
./service.sh config show

# Интерактивное редактирование
./service.sh config edit

# Установить стратегию и перезапустить сервис
./service.sh config set "general3_(FAKE_TLS_MULTIDISORDER).nfqws2"

# Без перезапуска сервиса
./service.sh config set "general3_(FAKE_TLS_MULTIDISORDER).nfqws2" -n
```

## Ярлык в меню приложений

```bash
# Создать ярлык для GUI-запуска
./service.sh desktop install

# Удалить ярлык
./service.sh desktop remove
```

После установки zapret можно запускать из меню приложений
(категория «Сеть» или «Система»).

## Утилиты

```bash
# Остановить nfqws/nfqws2 и очистить правила файрвола
./service.sh kill
```

---

## Автоматический подбор стратегий

### `auto_tune.sh` — быстрый перебор для любых доменов

```bash
./auto_tune.sh
```

Скрипт:

1. Останавливает установленный сервис и очищает правила на время теста;
2. По очереди запускает стратегии `.bat` и `.nfqws2` через `service.sh run`;
3. Проверяет TLS 1.3, TLS 1.2 и, если включено, QUIC для каждого домена;
4. Записывает результаты в `auto_tune_results.txt`;
5. Восстанавливает сервис с прежней стратегией — `conf.env` не меняется;
6. В интерактивном режиме предлагает применить рабочую стратегию (`sN`).

Полезные варианты:

```bash
# Только универсальные: general3..general6, general2 и zapret1 fallback
./auto_tune.sh -q

# Без вопросов, домены по умолчанию
# (youtube.com, www.googlevideo.com, discord.com)
./auto_tune.sh -q -y

# Все найденные стратегии и свои домены
./auto_tune.sh -a -d "youtube.com discord.com rutracker.org"

# С проверкой QUIC/HTTP3
./auto_tune.sh -q --quic

# Только TLS 1.2/1.3, без QUIC
./auto_tune.sh -q -n
```

Если NOPASSWD не настроен, скрипт один раз запросит пароль `sudo`
(или отпечаток пальца, если так настроен sudo). Полностью без пароля:

```bash
sudo ./service.sh setup-permissions
```

> Во время теста обход отключён примерно на минуту. По завершении сервис
> восстанавливается автоматически, даже при `Ctrl+C`.

### `auto_tune_youtube.sh` — подбор под YouTube

```bash
./auto_tune_youtube.sh
```

Скрипт перебирает стратегии, тестирует доступ к YouTube и предлагает
сохранить рабочую стратегию в `conf.env`. Результаты пишет в
`auto_tune_youtube_results.txt`.

> Оба скрипта экспериментальные: итоговая скорость и стабильность зависят
> от провайдера, DPI и выбранной стратегии.

---

## Автозагрузка (системный сервис)

```bash
# Через CLI
./service.sh service install

# Или через интерактивное меню
./service.sh
# -> «Управление сервисом» -> «Установить и запустить сервис»
```

Скрипт:

- проверяет `conf.env` (если файла нет — предложит создать);
- создаёт сервис для systemd / OpenRC / runit / s6 / dinit;
- использует параметры из `conf.env`.

<details>
<summary>systemd</summary>

```bash
systemctl status zapret_discord_youtube.service
journalctl -u zapret_discord_youtube.service
```

</details>

<details>
<summary>OpenRC</summary>

```bash
rc-service zapret_discord_youtube status
rc-service zapret_discord_youtube logs
```

</details>

<details>
<summary>runit</summary>

```bash
sv status zapret_discord_youtube
tail -f /var/log/zapret_discord_youtube/current
```

</details>

<details>
<summary>s6</summary>

```bash
s6-svstat /var/service/zapret_discord_youtube
tail -f /var/log/zapret_discord_youtube/current
```

</details>

<details>
<summary>dinit</summary>

```bash
dinitctl status zapret_discord_youtube
dinitctl log zapret_discord_youtube
```

</details>

---

## Структура репозитория

```text
.
├── auto_tune.sh                 # быстрый перебор стратегий (v0.3)
├── auto_tune_youtube.sh         # подбор под YouTube
├── convert_zapret1_to_zapret2.py # конвертер .bat (zapret1/zapret2) -> .nfqws2
├── custom-strategies/           # пользовательские .bat (zapret1) и .nfqws2 (zapret2)
├── generated-strategies/        # сгенерированные из Flowseal .nfqws2 (gitignored)
├── src/
│   ├── cli/                     # команды service.sh (convert.sh и др.)
│   ├── firewall-backends/       # nftables / iptables
│   ├── init-backends/           # systemd / OpenRC / runit / s6 / dinit
│   └── lib/
│       ├── common.sh            # выбор движка и запуск
│       ├── zapret2.sh           # поддержка nfqws2
│       └── ...
├── service.sh                   # главная точка входа
└── README.md
```

Скачанные `zapret-latest/`, `zapret2-latest/`, `nfqws`, `user-lists/`,
`generated-strategies/`, `conf.env` и результаты тестов исключены через
`.gitignore`.

---

## Поддержка и помощь

> [!IMPORTANT]
> Это адаптер, а не источник стратегий. Он не гарантирует, что конкретная
> стратегия пробьёт DPI у вашего провайдера.

### Если ничего не работает

1. Посмотрите [Issues Flowseal](https://github.com/Flowseal/zapret-discord-youtube/issues)
   — возможно, проблема уже обсуждается там.
2. Попробуйте другие стратегии или запустите
   [автоматический подбор](#автоматический-подбор-стратегий).
3. Проверьте [Discussions Flowseal](https://github.com/Flowseal/zapret-discord-youtube/discussions).

### Вопросы по этому форку

- Ошибки в скриптах адаптера, zapret2-интеграции и `auto_tune.sh` —
  в [Issues этого репозитория](../../issues).
- Поиск стратегий и обмен опытом — в [Discussions](../../discussions).
- Новые стратегии и их работа на конкретном провайдере — сначала в
  [Issues Flowseal](https://github.com/Flowseal/zapret-discord-youtube/issues).

Pull Request'ы приветствуются: исправления скриптов, новые `.nfqws2`-стратегии,
поддержка других init-систем и firewall-бэкендов.

---

## Благодарности

- [bol-van](https://github.com/bol-van) — [zapret](https://github.com/bol-van/zapret)
  и [zapret2](https://github.com/bol-van/zapret2);
- [Flowseal](https://github.com/Flowseal/zapret-discord-youtube) — стратегии
  и оригинальный набор конфигов;
- [Sergeydigl3](https://github.com/Sergeydigl3/zapret-discord-youtube-linux) —
  Linux-адаптер, ставший основой этого форка;
- всем контрибьюторам upstream-проектов.

## Лицензия

Отдельного файла `LICENSE` в репозитории нет. Это форк: код и стратегии
принадлежат их авторам и распространяются на условиях соответствующих
upstream-проектов. Перед публикацией и распространением ознакомьтесь с
лицензиями [zapret](https://github.com/bol-van/zapret),
[zapret2](https://github.com/bol-van/zapret2) и
[Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube).

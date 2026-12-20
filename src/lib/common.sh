#!/usr/bin/env bash

# =============================================================================
# Общие функции для всех скриптов zapret-discord-youtube-linux
# =============================================================================

# Guard: проверяем что файл не был уже загружен
[[ -n "${_COMMON_SH_LOADED:-}" ]] && return 0
_COMMON_SH_LOADED=1

# Подключаем константы
source "$(dirname "${BASH_SOURCE[0]}")/constants.sh"

# Флаг отладки (можно переопределить в скрипте)
DEBUG=${DEBUG:-false}

# -----------------------------------------------------------------------------
# Логирование
# -----------------------------------------------------------------------------

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1"
}

debug_log() {
    if $DEBUG; then
        echo "[DEBUG] $1"
    fi
}

handle_error() {
    log "Ошибка: $1"
    exit 1
}

show_error() {
    echo -e "\e[31mОшибка: $1\e[0m"
    read -p "Нажмите Enter для продолжения..."
}

# -----------------------------------------------------------------------------
# Проверка зависимостей
# -----------------------------------------------------------------------------

check_dependencies() {
    export PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin"
    local deps=("git" "grep" "sed" "curl")

    for dep in "${deps[@]}"; do
        if ! command -v "$dep" >/dev/null 2>&1; then
            handle_error "Не установлена утилита $dep"
        fi
    done

    # Проверяем наличие хотя бы одного бэкенда файрвола
    if ! command -v nft &>/dev/null && ! command -v iptables &>/dev/null; then
        handle_error "Не установлен nftables или iptables. Установите один из них."
    fi
}

# -----------------------------------------------------------------------------
# Работа с конфигурацией
# -----------------------------------------------------------------------------

# Проверка существования conf.env и обязательных полей
# Использование: if check_conf_file "$CONF_FILE"; then ...
check_conf_file() {
    local conf_file="${1:-$CONF_FILE}"

    if [[ ! -f "$conf_file" ]]; then
        return 1
    fi

    local required_fields=("interface" "gamefiltertcp" "gamefilterudp" "strategy")
    for field in "${required_fields[@]}"; do
        if ! grep -qE "^[[:space:]]*${field}[[:space:]]*=[[:space:]]*[^[:space:]]" "$conf_file"; then
            return 1
        fi
    done

    # firewall_backend опционален — по умолчанию auto
    if ! grep -qE "^[[:space:]]*firewall_backend[[:space:]]*=" "$conf_file"; then
        echo "firewall_backend=auto" >> "$conf_file"
    fi

    return 0
}

# Обрезать пробелы и табы по краям строки
_conf_trim() {
    local value="$1"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    printf '%s' "$value"
}

# Разобрать значение из conf.env.
# Поддерживает кавычки и значения с пробелами (в том числе без кавычек),
# например: strategy="general (ALT).nfqws2" или strategy=general (ALT).nfqws2.
_conf_value() {
    local raw
    raw=$(_conf_trim "$1")

    if [[ "$raw" == \"* ]]; then
        # Берём содержимое до закрывающей двойной кавычки.
        raw="${raw:1}"
        raw="${raw%%\"*}"
    elif [[ "$raw" == \'* ]]; then
        # Берём содержимое до закрывающей одинарной кавычки.
        raw="${raw:1}"
        raw="${raw%%\'*}"
    else
        # Убираем inline-комментарий: пробел(ы) + #...
        raw="${raw%%[[:space:]]#*}"
        raw=$(_conf_trim "$raw")
    fi

    printf '%s' "$raw"
}

# Загрузка конфигурации из файла.
# Конфиг разбирается построчно, без source: это позволяет использовать
# имена стратегий с пробелами и скобками, в том числе без кавычек.
load_config() {
    local conf_file="${1:-$CONF_FILE}"

    if [[ ! -f "$conf_file" ]]; then
        handle_error "Файл конфигурации $conf_file не найден"
    fi

    local line key value
    local -A values=()

    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"

        # Пропускаем пустые строки и комментарии.
        [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue

        if [[ "$line" =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=(.*)$ ]]; then
            key="${BASH_REMATCH[1]}"
            value=$(_conf_value "${BASH_REMATCH[2]}")
            case "$key" in
                interface|gamefiltertcp|gamefilterudp|strategy|firewall_backend)
                    values["$key"]="$value"
                    ;;
            esac
        fi
    done < "$conf_file"

    interface="${values[interface]:-}"
    gamefiltertcp="${values[gamefiltertcp]:-}"
    gamefilterudp="${values[gamefilterudp]:-}"
    strategy="${values[strategy]:-}"
    firewall_backend="${values[firewall_backend]:-auto}"

    if [[ -z "$interface" ]] || [[ -z "$gamefiltertcp" ]] || [[ -z "$gamefilterudp" ]] || [[ -z "$strategy" ]]; then
        handle_error "Отсутствуют обязательные параметры в конфигурационном файле"
    fi

    # Приводим имя стратегии к реальному файлу: поддерживаем имена без
    # расширения, другой регистр и старые underscore-варианты с пробелами.
    local resolved_strategy
    if resolved_strategy=$(normalize_strategy "$strategy" 2>/dev/null); then
        strategy="$resolved_strategy"
    fi

    # По умолчанию автоопределение бэкенда
    FIREWALL_BACKEND="${firewall_backend:-auto}"
}

# -----------------------------------------------------------------------------
# Управление nfqws
# -----------------------------------------------------------------------------

check_nfqws_status() {
    if pgrep -x nfqws >/dev/null || pgrep -x nfqws2 >/dev/null; then
        echo "Демоны nfqws/nfqws2 запущены."
    else
        echo "Демоны nfqws/nfqws2 не запущены."
    fi
}

# Остановка всех процессов nfqws
stop_nfqws() {
    # -x: точное имя процесса, иначе pkill -f убивает и чужие команды,
    # в аргументах которых встречается "nfqws" (например, имя стратегии).
    elevate pkill -x nfqws 2>/dev/null || true
    elevate pkill -x nfqws2 2>/dev/null || true
}

# -----------------------------------------------------------------------------
# Работа со стратегиями
# -----------------------------------------------------------------------------

# Настройка репозитория со стратегиями
# Требует: REPO_DIR, REPO_URL, MAIN_REPO_REV, BASE_DIR, INTERACTIVE_MODE (опционально)
# Аргументы:
#   $1 - версия (коммит/тег/ветка), по умолчанию MAIN_REPO_REV
setup_repository() {
    local user_lists_dir="$BASE_DIR/user-lists"
    local version="${1:-$MAIN_REPO_REV}"

    if [ -d "$REPO_DIR" ]; then
        # В интерактивном режиме спрашиваем подтверждение
        if [[ "${INTERACTIVE_MODE:-false}" == "true" ]]; then
            log "Обнаружен существующий репозиторий стратегий."
            read -p "Удалить существующий репозиторий и загрузить заново? [y/N]: " confirm
            if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
                log "Использование существующей версии репозитория."
                return 0
            fi
        fi

        if [[ -d "$REPO_DIR/lists" && -d "$user_lists_dir" ]]; then
            log "Копирование lists"
            rm -f "$user_lists_dir"/*
            cp "$REPO_DIR/lists"/* "$user_lists_dir/"  
        fi
        log "Удаление существующего репозитория..."
        rm -rf "$REPO_DIR"
    fi

    log "Клонирование репозитория (версия: $version)..."

    # Проверяем, является ли версия хешем коммита (40 символов hex)
    if [[ "$version" =~ ^[0-9a-f]{40}$ ]]; then
        # Для хеша коммита клонируем весь репозиторий и делаем checkout
        git clone "$REPO_URL" "$REPO_DIR" || \
            handle_error "Ошибка при клонировании репозитория"

        cd "$REPO_DIR" || handle_error "Не удалось перейти в директорию $REPO_DIR"
        git checkout "$version" || \
            handle_error "Ошибка при переключении на коммит '$version'. Проверьте, что коммит существует."
        cd - > /dev/null
    else
        # Для тега или ветки используем shallow clone
        git clone --branch "$version" --depth 1 "$REPO_URL" "$REPO_DIR" || \
            handle_error "Ошибка при клонировании репозитория. Проверьте, что версия '$version' существует."
    fi

    rm -rf "$REPO_DIR/.git"

    # Имена стратегий Flowseal не переименовываем: пробелы, скобки и
    # регистр должны сохраняться. Парсер конфига и normalize_strategy
    # поддерживают такие имена.

    # Создаём пользовательские списки (только если в стратегиях есть директория lists)
    if [[ -d "$REPO_DIR/lists" ]]; then
        local user_lists_dir="$BASE_DIR/user-lists"
        mkdir -p "$user_lists_dir"

        # Создаем lists (touch не перезаписывает файлы если они существовали)
        touch "$user_lists_dir/ipset-exclude-user.txt"
        touch "$user_lists_dir/list-general-user.txt"
        touch "$user_lists_dir/list-exclude-user.txt"

        # Делаем файлы читаемыми для всех (nfqws запускается под nobody)
        chmod 644 "$user_lists_dir/ipset-exclude-user.txt"
        chmod 644 "$user_lists_dir/list-general-user.txt"
        chmod 644 "$user_lists_dir/list-exclude-user.txt"

        # Создаём хардлинки (не симлинки!) чтобы обойти проблемы с доступом к /home/user
        for file in "$user_lists_dir"/*; do
            ln -f "$file" "$REPO_DIR/lists/" 2>/dev/null || true
        done
    fi
}

# Проверка и создание конфига (helper для install_service и desktop)
ensure_config_exists() {
    if ! check_conf_file; then
        read -p "Конфигурация отсутствует или неполная. Создать конфигурацию сейчас? (y/n): " answer
        if [[ $answer =~ ^[Yy]$ ]]; then
            create_conf_file
        else
            echo "Операция отменена."
            read -p "Нажмите Enter для продолжения..."
            return 0
        fi
        # Перепроверяем конфигурацию
        if ! check_conf_file; then
            show_error "Файл конфигурации всё ещё некорректен. Операция отменена."
            return 0
        fi
    fi
    return 0
}

# Получение списка доступных стратегий (имена файлов)
# Требует: REPO_DIR, CUSTOM_STRATEGIES_DIR
get_strategies() {
    local generated_dir="${GENERATED_STRATEGIES_DIR:-${BASE_DIR:-.}/generated-strategies}"
    {
        # Кастомные стратегии (zapret1 и zapret2)
        if [ -d "$CUSTOM_STRATEGIES_DIR" ]; then
            find "$CUSTOM_STRATEGIES_DIR" -maxdepth 1 -type f \
                \( -name "*.bat" -o -name "*.nfqws2" \) -printf "%f\n" 2>/dev/null
        fi
        # Стратегии, сгенерированные из .bat репозитория Flowseal
        if [ -d "$generated_dir" ]; then
            find "$generated_dir" -maxdepth 1 -type f \
                -name "*.nfqws2" -printf "%f\n" 2>/dev/null
        fi
        # Стратегии из репозитория
        if [ -d "$REPO_DIR" ]; then
            find "$REPO_DIR" -maxdepth 1 -type f \
                \( -name "general*.bat" -o -name "discord*.bat" -o -name "general*.nfqws2" -o -name "discord*.nfqws2" \) \
                -printf "%f\n" 2>/dev/null
        fi
    } | sort -u
}

# Вывод списка стратегий
show_strategies() {
    echo "Доступные стратегии:"
    echo
    get_strategies
}

# Определение движка стратегии по расширению файла
# .nfqws2 -> zapret2 (nfqws2), всё остальное -> zapret1 (nfqws)
get_strategy_engine() {
    case "$1" in
        *.nfqws2) echo "zapret2" ;;
        *)        echo "zapret1" ;;
    esac
}

# Ключ для сравнения имён стратегий без учёта регистра, пробелов,
# подчёркиваний, скобок и расширения.
_strategy_name_key() {
    local name="${1,,}"
    name="${name%.bat}"
    name="${name%.nfqws2}"
    name="${name//[() ]/_}"
    while [[ "$name" == *__* ]]; do
        name="${name//__/_}"
    done
    name="${name#_}"
    name="${name%_}"
    printf '%s' "$name"
}

# Валидация и нормализация названия стратегии
# Возвращает 0 и выводит нормализованное имя, или 1 при ошибке
normalize_strategy() {
    local s="$1"
    local candidate variant
    local -a strategies=()

    mapfile -t strategies < <(get_strategies)

    # 1. Точное совпадение (включая расширение).
    for candidate in "${strategies[@]}"; do
        if [[ "$candidate" == "$s" ]]; then
            echo "$candidate"
            return 0
        fi
    done

    # 2. Совпадение без учёта регистра.
    for candidate in "${strategies[@]}"; do
        if [[ "${candidate,,}" == "${s,,}" ]]; then
            echo "$candidate"
            return 0
        fi
    done

    # 3. Имя без расширения: сначала пробуем .nfqws2 (zapret2), затем .bat.
    local -a variants=()
    if [[ "$s" == *.bat || "$s" == *.nfqws2 ]]; then
        variants+=("$s" "general_${s}")
    else
        variants+=("${s}.nfqws2" "${s}.bat" "general_${s}.nfqws2" "general_${s}.bat")
    fi
    # Важно: внешний цикл по вариантам, а не по файлам, иначе .bat
    # из zapret-latest может выиграть у .nfqws2 только из-за сортировки.
    for variant in "${variants[@]}"; do
        for candidate in "${strategies[@]}"; do
            if [[ "$candidate" == "$variant" || "${candidate,,}" == "${variant,,}" ]]; then
                echo "$candidate"
                return 0
            fi
        done
    done

    # 4. Мягкое совпадение: пробелы, подчёркивания, скобки и регистр
    #    считаются эквивалентными. Это поддерживает старые имена
    #    (general_(ALT)) и имена Flowseal с пробелами (general (ALT)).
    local s_key prefer_ext
    s_key=$(_strategy_name_key "$s")
    case "$s" in
        *.bat)    prefer_ext=".bat" ;;
        *.nfqws2) prefer_ext=".nfqws2" ;;
        *)        prefer_ext=".nfqws2" ;;
    esac
    local fallback=""
    for candidate in "${strategies[@]}"; do
        if [[ "$(_strategy_name_key "$candidate")" == "$s_key" ]]; then
            if [[ "$candidate" == *"$prefer_ext" ]]; then
                echo "$candidate"
                return 0
            fi
            [[ -z "$fallback" ]] && fallback="$candidate"
        fi
    done
    if [[ -n "$fallback" ]]; then
        echo "$fallback"
        return 0
    fi

    return 1
}

# Интерактивный выбор стратегии
# Записывает результат в переменную $selected_strategy
select_strategy_interactive() {
    local strategies_list
    mapfile -t strategies_list < <(get_strategies)

    if [ ${#strategies_list[@]} -eq 0 ]; then
        handle_error "Не найдены файлы стратегий .bat/.nfqws2"
    fi

    echo "Доступные стратегии:"
    select selected_strategy in "${strategies_list[@]}"; do
        if [ -n "$selected_strategy" ]; then
            log "Выбрана стратегия: $selected_strategy"
            return 0
        fi
        show_error "Неверный выбор. Попробуйте еще раз."
done
}

# Получение полного пути к файлу стратегии
# Возвращает путь к файлу или пустую строку если не найден
get_strategy_path() {
    local strategy="$1"
    local generated_dir="${GENERATED_STRATEGIES_DIR:-${BASE_DIR:-.}/generated-strategies}"

    if [ -f "$CUSTOM_STRATEGIES_DIR/$strategy" ]; then
        echo "$CUSTOM_STRATEGIES_DIR/$strategy"
    elif [ -f "$generated_dir/$strategy" ]; then
        echo "$generated_dir/$strategy"
    elif [ -f "$REPO_DIR/$strategy" ]; then
        echo "$REPO_DIR/$strategy"
    else
        echo ""
    fi
}

# -----------------------------------------------------------------------------
# Парсинг .bat файлов стратегий
# -----------------------------------------------------------------------------

# Парсинг параметров из bat файла
# Устанавливает глобальные переменные: tcp_ports, udp_ports, nfqws_params[]
# Требует: USE_GAME_FILTER, GAME_FILTER_PORTS
parse_bat_file() {
    local file="$1"
    local bin_path="bin/"
    debug_log "Parsing .bat file: $file"

    # Читаем весь файл целиком
    local content=$(cat "$file" | tr -d '\r')

    debug_log "File content loaded"

    # Заменяем переменные
    content="${content//%BIN%/$bin_path}"
    content="${content//%LISTS%/lists/}"

    # Обрабатываем GameFilter
    if [ "$USE_GAME_FILTER" = true ]; then
        content="${content//%GameFilter%/$GAME_FILTER_PORTS}"
        #TCP and UDP
        if [ "$USE_GAME_FILTER_TCP" = true ]; then
            content="${content//%GameFilterTCP%/$GAME_FILTER_PORTS}"
        else
            content="${content//%GameFilterTCP%/$GAME_FILTER_OFF_PORTS}"
        fi

        if [ "$USE_GAME_FILTER_UDP" = true ]; then
            content="${content//%GameFilterUDP%/$GAME_FILTER_PORTS}"
        else
            content="${content//%GameFilterUDP%/$GAME_FILTER_OFF_PORTS}"
        fi
    else
        content="${content//,%GameFilter%/}"
        content="${content//%GameFilter%,/}"
        #TCP and UDP
        content="${content//,%GameFilterTCP%/}"
        content="${content//%GameFilterTCP%,/}"
        content="${content//,%GameFilterUDP%/}"
        content="${content//%GameFilterUDP%,/}"
    fi

    # Ищем --wf-tcp и --wf-udp
    local wf_tcp_count=$(echo "$content" | grep -oP -- '--wf-tcp=' | wc -l)
    local wf_udp_count=$(echo "$content" | grep -oP -- '--wf-udp=' | wc -l)

    # Проверяем количество вхождений
    if [ "$wf_tcp_count" -eq 0 ] || [ "$wf_udp_count" -eq 0 ]; then
        echo "ERROR: --wf-tcp or --wf-udp not found in $file"
        exit 1
    fi

    if [ "$wf_tcp_count" -gt 1 ]; then
        echo "ERROR: Multiple --wf-tcp entries found in $file (found: $wf_tcp_count)"
        exit 1
    fi

    if [ "$wf_udp_count" -gt 1 ]; then
        echo "ERROR: Multiple --wf-udp entries found in $file (found: $wf_udp_count)"
        exit 1
    fi

    # Извлекаем порты
    tcp_ports=$(echo "$content" | grep -oP -- '--wf-tcp=\K[0-9,-]+' | head -n1)
    udp_ports=$(echo "$content" | grep -oP -- '--wf-udp=\K[0-9,-]+' | head -n1)

    debug_log "TCP ports: $tcp_ports"
    debug_log "UDP ports: $udp_ports"

    # Парсим с помощью grep -oP (Perl regex)
    nfqws_params=()
    while IFS= read -r match; do
        if [[ "$match" =~ --filter-(tcp|udp)=([0-9,%-]+)[[:space:]]+(.*) ]]; then
            local protocol="${BASH_REMATCH[1]}"
            local ports="${BASH_REMATCH[2]}"
            local nfqws_args="${BASH_REMATCH[3]}"

            # Очищаем лишние пробелы
            nfqws_args=$(echo "$match" | xargs)
            nfqws_args="${nfqws_args//=^!/=!}"

            nfqws_params+=("$nfqws_args")
            debug_log "Matched protocol: $protocol, ports: $ports"
            debug_log "NFQWS parameters: $nfqws_args"
        fi
    done < <(echo "$content" | grep -oP -- '--filter-(tcp|udp)=([0-9,-]+)\s+(?:[\s\S]*?--new|.*)')
}

# -----------------------------------------------------------------------------
# Запуск nfqws
# -----------------------------------------------------------------------------

# Запуск процесса nfqws
# Требует: NFQWS_PATH, REPO_DIR, NFT_MARK, NFT_QUEUE_NUM, nfqws_params[]
start_nfqws() {
    log "Запуск процесса nfqws..."
    stop_nfqws
    cd "$REPO_DIR" || handle_error "Не удалось перейти в директорию $REPO_DIR"

    local full_params=(
        "$NFQWS_PATH"
        --daemon
        --dpi-desync-fwmark="$NFT_MARK"
        --qnum="$NFT_QUEUE_NUM"
    )

    for params in "${nfqws_params[@]}"; do
        full_params+=($params)
    done

    debug_log "Запуск NFQWS с параметрами: ${full_params[@]}"
    elevate "${full_params[@]}" ||
        handle_error "Ошибка при запуске nfqws"
}

# -----------------------------------------------------------------------------
# Основная функция запуска zapret
# -----------------------------------------------------------------------------

# Запуск zapret с указанной конфигурацией
# Использует глобальные переменные из conf.env: interface, gamefiltertcp, gamefilterudp, strategy
# Требует: REPO_DIR, NFQWS_PATH, STOP_SCRIPT
run_zapret() {
    # Остановка предыдущего экземпляра и очистка правил всех бэкендов
    stop_nfqws
    firewall_clear_all
    sleep 1

    # Установка USE_GAME_FILTER
    if [ "$gamefiltertcp" == "true" -a "$gamefilterudp" == "true" ]; then
        USE_GAME_FILTER=true
        USE_GAME_FILTER_TCP=true
        USE_GAME_FILTER_UDP=true
        log "GameFilterTCP и GameFilterUDP включен"

    elif [ "$gamefiltertcp" == "true" ]; then
        USE_GAME_FILTER=true
        USE_GAME_FILTER_TCP=true
        USE_GAME_FILTER_UDP=false
        log "GameFilterTCP включен"

    elif [ "$gamefilterudp" == "true" ]; then
        USE_GAME_FILTER=true
        USE_GAME_FILTER_TCP=false
        USE_GAME_FILTER_UDP=true
        log "GameFilterUDP включен"

    else
        USE_GAME_FILTER=false
        USE_GAME_FILTER_TCP=false
        USE_GAME_FILTER_UDP=false
        log "GameFilter выключен"
    fi

    # Получаем путь к стратегии.
    # Если имя задано без расширения, в другом регистре или в старом
    # underscore-виде (general_(ALT)), нормализуем его к реальному файлу.
    local strategy_path
    strategy_path=$(get_strategy_path "$strategy")
    if [ -z "$strategy_path" ]; then
        local resolved_strategy
        if resolved_strategy=$(normalize_strategy "$strategy"); then
            strategy="$resolved_strategy"
            strategy_path=$(get_strategy_path "$strategy")
        fi
    fi
    if [ -z "$strategy_path" ]; then
        handle_error "Указанный файл стратегии $strategy не найден"
    fi

    # Определяем движок и парсим стратегию
    local strat_engine
    strat_engine=$(get_strategy_engine "$strategy")
    log "Движок: $strat_engine"

    if [[ "$strat_engine" == "zapret2" ]]; then
        if [[ "$USE_GAME_FILTER" == "true" ]]; then
            log "GameFilter не поддерживается стратегиями zapret2 — параметр пропущен"
        fi
        parse_nfqws2_strategy "$strategy_path"
    else
        parse_bat_file "$strategy_path"
    fi

    # Настройка файрвола
    local backend
    backend=$(detect_firewall_backend) || handle_error "Не удалось определить бэкенд файрвола"
    log "Настройка $backend..."
    firewall_setup "$tcp_ports" "$udp_ports" "$interface" ||
        handle_error "Ошибка при настройке $backend"

    # Запуск соответствующего движка
    if [[ "$strat_engine" == "zapret2" ]]; then
        start_nfqws2
    else
        start_nfqws
    fi
    log "Настройка успешно завершена"
}

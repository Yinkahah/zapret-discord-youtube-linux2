#!/usr/bin/env bash

# =============================================================================
# Auto Tune v0.3
# Быстрый перебор стратегий zapret1/zapret2 для произвольных доменов.
#
# Тестирование идёт через `service.sh run -s <strategy>` (временный запуск),
# без изменения установленного systemd-сервиса и без перезаписи conf.env.
# Перед первой проверкой останавливает nfqws/nfqws2 и очищает правила
# nftables/iptables, а после теста возвращает установленный сервис.
# =============================================================================

set -u

VERSION="0.3"

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

SCRIPT_DIR="$(realpath "$(dirname "$0")")"
SERVICE_SCRIPT="$SCRIPT_DIR/service.sh"
RESULTS_FILE="$SCRIPT_DIR/auto_tune_results.txt"
RUN_LOG="$SCRIPT_DIR/.auto_tune_run.log"

DEFAULT_DOMAINS=(youtube.com www.googlevideo.com discord.com)

DOMAINS=()
CHECK_QUIC="ask"       # ask | yes | no
MODE="ask"             # quick | all | select
ASSUME_YES=false
FAIL_FAST=true

SERVICE_WAS_ACTIVE=false
SERVICE_RESTORED=false
TEST_PID=""
TEST_ACTIVE=false
FOREGROUND_PID=""
LAST_DETAIL=""
CURRENT_STRATEGY=""

declare -a ALL_STRATEGIES=()
declare -a SELECTED=()
declare -a WORKING=()
declare -a RESULT_DETAILS=()

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

Быстрый тест стратегий zapret без изменения установленного сервиса.

Options:
    -d, --domains "a b c"   Домены/URL (по умолчанию: ${DEFAULT_DOMAINS[*]})
    -q, --quick             Только универсальные general2..general6
    -a, --all               Тестировать все найденные стратегии
    -n, --no-quic           Не проверять QUIC
        --quic              Проверять QUIC
    -y, --yes               Не задавать вопросов (быстрый режим)
    -h, --help              Эта справка

Examples:
    ./auto_tune.sh
    ./auto_tune.sh -q -y
    ./auto_tune.sh -a -d "youtube.com discord.com" --quic
EOF
}

log_error() {
    echo -e "${RED}$*${NC}" >&2
}

# -----------------------------------------------------------------------------
# Аргументы
# -----------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
    case "$1" in
        -d|--domains)
            [[ $# -lt 2 ]] && { log_error "Нужно значение для $1"; exit 1; }
            read -r -a DOMAINS <<< "$2"
            shift 2
            ;;
        -q|--quick)
            MODE="quick"
            shift
            ;;
        -a|--all)
            MODE="all"
            shift
            ;;
        -n|--no-quic)
            CHECK_QUIC="no"
            shift
            ;;
        --quic)
            CHECK_QUIC="yes"
            shift
            ;;
        -y|--yes)
            ASSUME_YES=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            log_error "Неизвестный аргумент: $1"
            usage
            exit 1
            ;;
    esac
done

if [[ ${#DOMAINS[@]} -eq 0 ]]; then
    if [[ "$ASSUME_YES" == true || ! -t 0 ]]; then
        DOMAINS=("${DEFAULT_DOMAINS[@]}")
    else
        read -r -p "Домены через пробел [${DEFAULT_DOMAINS[*]}]: " input_domains
        if [[ -n "${input_domains:-}" ]]; then
            read -r -a DOMAINS <<< "$input_domains"
        else
            DOMAINS=("${DEFAULT_DOMAINS[@]}")
        fi
    fi
fi

if [[ "$CHECK_QUIC" == "ask" ]]; then
    if [[ "$ASSUME_YES" == true || ! -t 0 ]]; then
        CHECK_QUIC="no"
    else
        read -r -p "Проверять QUIC/HTTP3? [y/N]: " quic_answer
        [[ "${quic_answer:-N}" =~ ^[Yy]$ ]] && CHECK_QUIC="yes" || CHECK_QUIC="no"
    fi
fi

# -----------------------------------------------------------------------------
# Проверки
# -----------------------------------------------------------------------------
if ! command -v curl >/dev/null 2>&1; then
    log_error "curl не установлен."
    exit 1
fi

if [[ ! -f "$SERVICE_SCRIPT" ]]; then
    log_error "service.sh не найден: $SERVICE_SCRIPT"
    exit 1
fi

if [[ "$CHECK_QUIC" == "yes" ]] && ! curl --version 2>/dev/null | grep -q HTTP3; then
    echo -e "${YELLOW}curl не поддерживает HTTP3 — проверка QUIC отключена.${NC}"
    CHECK_QUIC="no"
fi

# Для временного запуска нужен root (nft/iptables + nfqws/nfqws2).
# Если NOPASSWD не настроен, но есть терминал — попробуем один раз
# запросить пароль/отпечаток через sudo -v. Дальше sudo работает по кэшу.
if [[ $EUID -ne 0 ]]; then
    elevate_ok=false
    probe_ok() {
        local tool="$1"
        if command -v "$tool" >/dev/null 2>&1; then
            case "$tool" in
                nft) "${ELEVATE_PROBE[@]}" nft list tables >/dev/null 2>&1 ;;
                iptables) "${ELEVATE_PROBE[@]}" iptables -L -n >/dev/null 2>&1 ;;
                ip6tables) "${ELEVATE_PROBE[@]}" ip6tables -L -n >/dev/null 2>&1 ;;
            esac
        else
            return 1
        fi
    }
    if command -v sudo >/dev/null 2>&1; then
        ELEVATE_PROBE=(sudo -n)
        if probe_ok nft || probe_ok iptables || probe_ok ip6tables; then
            elevate_ok=true
        fi
    fi
    if [[ "$elevate_ok" != true ]] && command -v doas >/dev/null 2>&1; then
        ELEVATE_PROBE=(doas -n)
        if probe_ok nft || probe_ok iptables || probe_ok ip6tables; then
            elevate_ok=true
        fi
    fi
    if [[ "$elevate_ok" != true && -t 0 ]] && command -v sudo >/dev/null 2>&1; then
        echo "Для теста нужны права root (файрвол, nfqws/nfqws2, управление сервисом)."
        echo "Запрашиваю sudo один раз; дальше права берутся из кэша sudo."
        if sudo -v; then
            elevate_ok=true
        fi
    fi
    if [[ "$elevate_ok" != true ]]; then
        log_error "Нужны права root для файрвола и nfqws/nfqws2."
        echo "Выполните один раз: sudo ./service.sh setup-permissions"
        echo "или запустите скрипт из-под root."
        exit 1
    fi
fi

# -----------------------------------------------------------------------------
# Список стратегий
# -----------------------------------------------------------------------------
mapfile -t ALL_STRATEGIES < <("$SERVICE_SCRIPT" strategy list 2>/dev/null | grep -E '\.(bat|nfqws2)$')

if [[ ${#ALL_STRATEGIES[@]} -eq 0 ]]; then
    log_error "Стратегии не найдены. Запустите: ./service.sh download-deps --default"
    exit 1
fi

choose_mode_interactive() {
    echo
    echo "Режим тестирования:"
    echo "  1) Быстрый — только универсальные general2..general6"
    echo "  2) Все стратегии"
    echo "  3) Выбрать номера вручную"
    read -r -p "Выбор [1]: " mode_choice
    case "${mode_choice:-1}" in
        1) MODE="quick" ;;
        2) MODE="all" ;;
        3) MODE="select" ;;
        *) MODE="quick" ;;
    esac
}

if [[ "$MODE" == "ask" ]]; then
    if [[ "$ASSUME_YES" == true || ! -t 0 ]]; then
        MODE="quick"
    else
        choose_mode_interactive
    fi
fi

case "$MODE" in
    quick)
        # Сначала новые универсальные профили (general3..general6),
        # затем старая general2 и проверенная zapret1-стратегия.
        for strategy in "${ALL_STRATEGIES[@]}"; do
            case "$strategy" in
                general3_*|general4_*|general5_*|general6_*)
                    SELECTED+=("$strategy")
                    ;;
            esac
        done
        for strategy in "${ALL_STRATEGIES[@]}"; do
            [[ "$strategy" == general2_* ]] && SELECTED+=("$strategy")
        done
        for strategy in "${ALL_STRATEGIES[@]}"; do
            [[ "$strategy" == "general (FAKE_TLS_AUTO_ALT3).bat" ]] && SELECTED+=("$strategy")
        done
        if [[ ${#SELECTED[@]} -eq 0 ]]; then
            echo -e "${YELLOW}Универсальные стратегии не найдены, тестирую все.${NC}"
            SELECTED=("${ALL_STRATEGIES[@]}")
        fi
        ;;
    all)
        SELECTED=("${ALL_STRATEGIES[@]}")
        ;;
    select)
        echo
        local_i=1
        for strategy in "${ALL_STRATEGIES[@]}"; do
            printf "  %2d) %s\n" "$local_i" "$strategy"
            ((local_i++))
        done
        echo
        read -r -p "Номера через пробел (например: 1 3 4): " numbers
        for number in $numbers; do
            if [[ "$number" =~ ^[0-9]+$ ]] && (( number >= 1 && number <= ${#ALL_STRATEGIES[@]} )); then
                SELECTED+=("${ALL_STRATEGIES[number-1]}")
            fi
        done
        if [[ ${#SELECTED[@]} -eq 0 ]]; then
            log_error "Не выбрано ни одной стратегии."
            exit 1
        fi
        ;;
esac

# -----------------------------------------------------------------------------
# Временный запуск/остановка стратегии
# -----------------------------------------------------------------------------
daemons_running() {
    pgrep -x nfqws >/dev/null 2>&1 || pgrep -x nfqws2 >/dev/null 2>&1
}

# Остановить nfqws/nfqws2 и убрать правила nftables/iptables.
# `service.sh kill` завершает оба демона и очищает все бэкенды файрвола.
kill_bypass() {
    local i
    "$SERVICE_SCRIPT" kill >/dev/null 2>&1 || true

    # На случай задержки завершения — повторяем, пока демоны не исчезнут.
    for ((i = 0; i < 25; i++)); do
        daemons_running || return 0
        "$SERVICE_SCRIPT" kill >/dev/null 2>&1 || true
        sleep 0.2
    done
    ! daemons_running
}

stop_test_strategy() {
    local pid="${TEST_PID:-}"
    local had_test="$TEST_ACTIVE"
    local i
    TEST_PID=""
    TEST_ACTIVE=false

    if [[ -n "$pid" || "$had_test" == true ]]; then
        if [[ -n "$pid" ]]; then
            # Сначала завершаем дочерний `sleep infinity`: если убить только
            # родительский `service.sh run`, sleep осиротеет и останется в ps.
            pkill -TERM -P "$pid" 2>/dev/null || true
            kill -TERM "$pid" 2>/dev/null || true

            for ((i = 0; i < 20; i++)); do
                kill -0 "$pid" 2>/dev/null || break
                sleep 0.1
            done

            # Если обёртка не завершилась за 2 секунды — добиваем.
            pkill -KILL -P "$pid" 2>/dev/null || true
            kill -KILL "$pid" 2>/dev/null || true
            wait "$pid" 2>/dev/null || true
        fi

        kill_bypass
    fi
}

start_test_strategy() {
    local strategy="$1"
    local i=0

    rm -f "$RUN_LOG"
    "$SERVICE_SCRIPT" run -s "$strategy" -i any >"$RUN_LOG" 2>&1 &
    TEST_PID=$!
    TEST_ACTIVE=true

    # Ждём появления nfqws/nfqws2, но не дольше ~3 секунд.
    while (( i < 30 )); do
        if daemons_running; then
            break
        fi
        if ! kill -0 "$TEST_PID" 2>/dev/null; then
            break
        fi
        sleep 0.1
        ((i++))
    done
    sleep 1

    if ! kill -0 "$TEST_PID" 2>/dev/null; then
        echo -e "    ${RED}не удалось запустить (см. $RUN_LOG)${NC}"
        return 1
    fi
    return 0
}

restore_service() {
    [[ "$SERVICE_RESTORED" == true ]] && return 0
    SERVICE_RESTORED=true
    if [[ "$SERVICE_WAS_ACTIVE" == true ]]; then
        echo
        echo "Восстанавливаю установленный сервис с прежней стратегией..."
        if "$SERVICE_SCRIPT" service start; then
            echo -e "${GREEN}Сервис восстановлен.${NC}"
        else
            log_error "Не удалось запустить сервис автоматически."
            echo "Запустите вручную: ./service.sh service start"
        fi
    else
        # Сервис изначально был выключен — просто убираем тестовые правила.
        "$SERVICE_SCRIPT" kill >/dev/null 2>&1 || true
    fi
}

# Остановить стратегию, запущенную в текущем терминале по номеру.
stop_foreground() {
    local pid="${FOREGROUND_PID:-}"
    FOREGROUND_PID=""
    [[ -n "$pid" ]] || return 0

    pkill -TERM -P "$pid" 2>/dev/null || true
    kill -TERM "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
}

cleanup_on_exit() {
    stop_foreground
    stop_test_strategy
    restore_service
}

on_interrupt() {
    echo
    echo -e "${YELLOW}Прервано, очищаю правила...${NC}"
    exit 130
}

trap on_interrupt INT TERM
trap cleanup_on_exit EXIT

# -----------------------------------------------------------------------------
# Проверки доменов
# -----------------------------------------------------------------------------
normalize_url() {
    local value="$1"
    case "$value" in
        http://*|https://*) echo "$value" ;;
        *) echo "https://$value" ;;
    esac
}

curl_code() {
    local url="$1"
    shift
    curl -4 -sS -o /dev/null -L -w '%{http_code}' \
        --connect-timeout 3 --max-time 6 "$@" "$url" 2>/dev/null || true
}

http_ok() {
    [[ "$1" =~ ^(200|204|301|302|303|307|308|401|403|404|405|429)$ ]]
}

check_url() {
    local url="$1"
    shift
    local code attempt
    for attempt in 1 2; do
        code=$(curl_code "$url" "$@")
        if http_ok "$code"; then
            return 0
        fi
        [[ $attempt -eq 1 ]] && sleep 0.3
    done
    return 1
}

check_without_bypass() {
    local url="$1"
    local code
    code=$(curl_code "$url" --tlsv1.3)
    http_ok "$code"
}

check_tls13() { check_url "$1" --tlsv1.3; }
check_tls12() { check_url "$1" --tlsv1.2 --tls-max 1.2; }
check_quic()  { check_url "$1" --http3; }

test_strategy() {
    local strategy="$1"
    local domain url
    local t12 t13 quic
    local all_ok=true

    LAST_DETAIL=""

    for domain in "${DOMAINS[@]}"; do
        url=$(normalize_url "$domain")

        if check_tls13 "$url"; then
            t13="OK"
        else
            t13="FAIL"
            all_ok=false
        fi

        if [[ "$FAIL_FAST" == true && "$all_ok" == false ]]; then
            LAST_DETAIL+="    $(printf '%-28s' "$domain") TLS1.3:FAIL (остановлено)"
            return 1
        fi

        if check_tls12 "$url"; then
            t12="OK"
        else
            t12="FAIL"
            all_ok=false
        fi

        if [[ "$FAIL_FAST" == true && "$all_ok" == false ]]; then
            LAST_DETAIL+="    $(printf '%-28s' "$domain") TLS1.3:OK TLS1.2:FAIL (остановлено)"
            return 1
        fi

        if [[ "$CHECK_QUIC" == "yes" ]]; then
            if check_quic "$url"; then
                quic="OK"
            else
                quic="FAIL"
                all_ok=false
            fi
        else
            quic="-"
        fi

        LAST_DETAIL+="    $(printf '%-28s' "$domain") TLS1.3:${t13} TLS1.2:${t12}"
        [[ "$CHECK_QUIC" == "yes" ]] && LAST_DETAIL+=" QUIC:${quic}"
        LAST_DETAIL+=$'\n'

        if [[ "$FAIL_FAST" == true && "$all_ok" == false ]]; then
            return 1
        fi
    done

    [[ "$all_ok" == true ]]
}

# -----------------------------------------------------------------------------
# Предварительная проверка: домен уже доступен без обхода?
# -----------------------------------------------------------------------------
echo
echo -e "${BOLD}${CYAN}Auto Tune v${VERSION}${NC}"
echo "Домены: ${DOMAINS[*]}"
echo "Проверка: TLS 1.3 + TLS 1.2$([[ "$CHECK_QUIC" == "yes" ]] && echo ' + QUIC')"
echo "Стратегий к тесту: ${#SELECTED[@]}"
echo

# До первой проверки без обхода обязательно убираем все следы zapret:
# останавливаем сервис, завершаем nfqws/nfqws2 и чистим nftables + iptables.
if "$SERVICE_SCRIPT" service status 2>/dev/null | grep -qE 'активен|active|up \(pid\)'; then
    SERVICE_WAS_ACTIVE=true
    echo "Останавливаю установленный сервис на время теста..."
    if ! "$SERVICE_SCRIPT" service stop; then
        log_error "Не удалось остановить сервис. Тест отменён, чтобы не оставить систему без обхода."
        exit 1
    fi
fi

echo "Останавливаю nfqws/nfqws2 и очищаю правила nftables/iptables..."
if ! kill_bypass; then
    log_error "Не удалось остановить nfqws/nfqws2. Проверьте права root и повторите запуск."
    exit 1
fi
echo -e "${GREEN}✓${NC} nfqws/nfqws2 остановлены, правила nftables/iptables очищены."
echo "Проверяю доступность без zapret..."
echo

direct_ok=0
direct_total=0
for domain in "${DOMAINS[@]}"; do
    ((direct_total++))
    if check_without_bypass "$(normalize_url "$domain")"; then
        ((direct_ok++))
        echo -e "  ${YELLOW}без обхода доступен:${NC} $domain"
    fi
done

if [[ $direct_ok -eq $direct_total ]]; then
    echo
    echo -e "${YELLOW}Все домены уже доступны без обхода. Тест стратегий малоинформативен.${NC}"
    if [[ "$ASSUME_YES" != true && -t 0 ]]; then
        read -r -p "Продолжить? [y/N]: " continue_answer
        if [[ ! "${continue_answer:-N}" =~ ^[Yy]$ ]]; then
            restore_service
            exit 0
        fi
    fi
fi

# -----------------------------------------------------------------------------
# Основной цикл
# -----------------------------------------------------------------------------
echo
echo "Начинаю тестирование..."
echo

index=0
total=${#SELECTED[@]}
for strategy in "${SELECTED[@]}"; do
    ((index++))
    CURRENT_STRATEGY="$strategy"
    printf "  ${BOLD}[%2d/%d]${NC} %-52s " "$index" "$total" "$strategy"

    if ! start_test_strategy "$strategy"; then
        RESULT_DETAILS+=("[$strategy] FAIL: не запустилась")
        echo -e "${RED}FAIL${NC}"
        stop_test_strategy
        continue
    fi

    if test_strategy "$strategy"; then
        echo -e "${GREEN}OK${NC}"
        WORKING+=("$strategy")
        RESULT_DETAILS+=("[$strategy] OK"$'\n'"$LAST_DETAIL")
    else
        echo -e "${RED}FAIL${NC}"
        RESULT_DETAILS+=("[$strategy] FAIL"$'\n'"$LAST_DETAIL")
    fi
    echo -e "$LAST_DETAIL"

    stop_test_strategy
done

# -----------------------------------------------------------------------------
# Результаты
# -----------------------------------------------------------------------------
{
    echo "Auto Tune v$VERSION"
    echo "Дата: $(date '+%Y-%m-%d %H:%M:%S')"
    echo "Домены: ${DOMAINS[*]}"
    echo "QUIC: $CHECK_QUIC"
    echo "Режим: $MODE"
    echo
    if [[ ${#WORKING[@]} -gt 0 ]]; then
        echo "Рабочие стратегии (${#WORKING[@]}):"
        printf '  - %s\n' "${WORKING[@]}"
    else
        echo "Рабочих стратегий не найдено."
    fi
    echo
    echo "Детали:"
    printf '%s\n\n' "${RESULT_DETAILS[@]}"
} > "$RESULTS_FILE"

echo
echo -e "${BOLD}Результаты${NC}"
if [[ ${#WORKING[@]} -gt 0 ]]; then
    echo -e "${GREEN}Работают:${NC}"
    working_index=1
    for strategy in "${WORKING[@]}"; do
        printf "  [%d] %s\n" "$working_index" "$strategy"
        ((working_index++))
    done
else
    echo -e "${RED}Ни одна стратегия не прошла проверку.${NC}"
fi
echo
echo "Подробности сохранены в: $RESULTS_FILE"

# -----------------------------------------------------------------------------
# Применение результата
# -----------------------------------------------------------------------------
if [[ ${#WORKING[@]} -gt 0 ]]; then
    if [[ "$ASSUME_YES" == true || ! -t 0 ]]; then
        echo
        echo "Новая стратегия не применялась. Применить вручную:"
        echo "  ./service.sh config set \"${WORKING[0]}\""
        restore_service
        exit 0
    fi

    echo
    echo "  s<N> — применить стратегию и перезапустить сервис"
    echo "  <N>  — запустить стратегию в текущем терминале"
    echo "  Enter — выйти"
    read -r -p "> " choice

    if [[ -z "${choice:-}" ]]; then
        restore_service
        exit 0
    elif [[ "$choice" =~ ^[sS]([0-9]+)$ ]]; then
        number="${BASH_REMATCH[1]}"
        if (( number >= 1 && number <= ${#WORKING[@]} )); then
            chosen="${WORKING[number-1]}"
            echo
            echo "Применяю: $chosen"
            if "$SERVICE_SCRIPT" config set "$chosen"; then
                SERVICE_RESTORED=true
                echo -e "${GREEN}Готово. Сервис перезапущен с новой стратегией.${NC}"
            else
                log_error "Не удалось применить стратегию."
                restore_service
            fi
        else
            log_error "Нет стратегии с номером $number"
            restore_service
        fi
        exit 0
    elif [[ "$choice" =~ ^[0-9]+$ ]]; then
        number="$choice"
        if (( number >= 1 && number <= ${#WORKING[@]} )); then
            chosen="${WORKING[number-1]}"
            echo
            echo "Запускаю в текущем терминале: $chosen"
            echo "Для остановки нажмите Ctrl+C."
            "$SERVICE_SCRIPT" run -s "$chosen" -i any &
            FOREGROUND_PID=$!
            wait "$FOREGROUND_PID" 2>/dev/null || true
            FOREGROUND_PID=""
            restore_service
        else
            log_error "Нет стратегии с номером $number"
            restore_service
        fi
        exit 0
    else
        log_error "Неверный ввод"
        restore_service
        exit 1
    fi
fi

restore_service
exit 1

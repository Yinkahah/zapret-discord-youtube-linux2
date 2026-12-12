#!/usr/bin/env bash

# =============================================================================
# Поддержка zapret2 (nfqws2)
# =============================================================================
# Стратегии zapret2 описываются shell-файлами с расширением .nfqws2.
# Формат файла:
#
#   ZAPRET2_TCP_PORTS="80,443"          # порты для nftables/iptables
#   ZAPRET2_UDP_PORTS="443"
#   ZAPRET2_BLOBS=(
#       "quic_google:@bin/quic_initial_www_google_com.bin"
#   )
#   ZAPRET2_ARGS=(
#       --filter-udp=443 --filter-l7=quic --payload=quic_initial
#       --lua-desync=fake:blob=quic_google:repeats=11
#       --new
#       ...
#   )
#
# Пути к bin/ и lists/ указываются относительно каталога zapret-latest.
# =============================================================================

[[ -n "${_ZAPRET2_SH_LOADED:-}" ]] && return 0
_ZAPRET2_SH_LOADED=1

# -----------------------------------------------------------------------------
# Проверка установки zapret2
# -----------------------------------------------------------------------------
nfqws2_available() {
    [[ -x "$NFQWS2_PATH" ]] || return 1
    [[ -f "$ZAPRET2_DIR/lua/zapret-lib.lua" ]] || return 1
    [[ -f "$ZAPRET2_DIR/lua/zapret-antidpi.lua" ]] || return 1
    return 0
}

require_nfqws2() {
    if ! nfqws2_available; then
        handle_error "nfqws2 не установлен. Запустите: ./service.sh download-deps --default"
    fi
}

# -----------------------------------------------------------------------------
# Разбор стратегии .nfqws2
# -----------------------------------------------------------------------------
# Устанавливает глобальные переменные: tcp_ports, udp_ports,
# nfqws2_blobs[], nfqws2_params[]
parse_nfqws2_strategy() {
    local file="$1"

    if [[ ! -f "$file" ]]; then
        handle_error "Файл стратегии zapret2 не найден: $file"
    fi

    unset ZAPRET2_TCP_PORTS ZAPRET2_UDP_PORTS ZAPRET2_BLOBS ZAPRET2_ARGS
    # shellcheck disable=SC1090
    source "$file" || handle_error "Ошибка чтения стратегии zapret2: $file"

    tcp_ports="${ZAPRET2_TCP_PORTS:-}"
    udp_ports="${ZAPRET2_UDP_PORTS:-}"

    nfqws2_blobs=()
    if declare -p ZAPRET2_BLOBS >/dev/null 2>&1; then
        nfqws2_blobs=("${ZAPRET2_BLOBS[@]}")
    fi

    nfqws2_params=()
    if declare -p ZAPRET2_ARGS >/dev/null 2>&1; then
        nfqws2_params=("${ZAPRET2_ARGS[@]}")
    fi

    if [[ ${#nfqws2_params[@]} -eq 0 ]]; then
        handle_error "В стратегии zapret2 нет ZAPRET2_ARGS: $file"
    fi
    if [[ -z "$tcp_ports" && -z "$udp_ports" ]]; then
        handle_error "В стратегии zapret2 не заданы порты TCP/UDP: $file"
    fi

    debug_log "zapret2 strategy: $file"
    debug_log "TCP ports: $tcp_ports"
    debug_log "UDP ports: $udp_ports"
}

# -----------------------------------------------------------------------------
# Запуск nfqws2
# -----------------------------------------------------------------------------
# Требует: NFQWS2_PATH, ZAPRET2_DIR, REPO_DIR, BASE_DIR,
#          NFT_MARK, NFT_QUEUE_NUM, nfqws2_blobs[], nfqws2_params[]
start_nfqws2() {
    log "Запуск процесса nfqws2..."
    require_nfqws2
    stop_nfqws

    cd "$REPO_DIR" || handle_error "Не удалось перейти в директорию $REPO_DIR"

    local full_params=(
        "$NFQWS2_PATH"
        --daemon
        --qnum="$NFT_QUEUE_NUM"
        --fwmark="$NFT_MARK"
    )

    # nfqws2 по умолчанию сбрасывает root-права на UID 0x7FFFFFFF.
    # Запускаем от имени владельца проекта: у него есть доступ к lists/,
    # а nfqws2 сохраняет CAP_NET_ADMIN/CAP_NET_RAW после setuid.
    local runtime_user runtime_gid
    runtime_user=$(stat -c %U "$BASE_DIR" 2>/dev/null || true)
    runtime_gid=$(stat -c %g "$BASE_DIR" 2>/dev/null || echo 0)
    if [[ -n "$runtime_user" && "$runtime_user" != "root" ]]; then
        full_params+=(--user="$runtime_user")
    else
        full_params+=(--uid=0:"$runtime_gid")
    fi

    full_params+=(
        --lua-init=@"$ZAPRET2_DIR/lua/zapret-lib.lua"
        --lua-init=@"$ZAPRET2_DIR/lua/zapret-antidpi.lua"
    )

    local blob
    for blob in "${nfqws2_blobs[@]}"; do
        full_params+=(--blob="$blob")
    done

    # Элементы ZAPRET2_ARGS могут содержать несколько аргументов через пробел.
    local params
    local -a tokens
    for params in "${nfqws2_params[@]}"; do
        read -r -a tokens <<< "$params"
        full_params+=("${tokens[@]}")
    done

    if [[ "${nfqws2_debug:-false}" == "true" ]]; then
        full_params+=(--debug=@"$BASE_DIR/zapret2.log")
    fi

    debug_log "Запуск NFQWS2 с параметрами: ${full_params[*]}"
    elevate "${full_params[@]}" ||
        handle_error "Ошибка при запуске nfqws2"
}

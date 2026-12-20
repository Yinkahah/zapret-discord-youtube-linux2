#!/usr/bin/env bash

# =============================================================================
# CLI: Конвертация стратегий .bat (zapret1/zapret2) в .nfqws2
# =============================================================================

# Справка для convert
show_convert_usage() {
    echo "Usage: $(basename "$0") convert [options] [--] [.bat ...]"
    echo
    echo "Convert zapret1 (.bat/winws) and native zapret2 (.bat/winws2) Flowseal"
    echo "strategies to .nfqws2. Without arguments atomically regenerates"
    echo "generated-strategies/ from zapret-latest."
    echo
    echo "Options (passed to convert_zapret1_to_zapret2.py):"
    echo "    --all                        Convert all .bat from --input-dir"
    echo "    --input-dir DIR              Source .bat directory (default: zapret-latest)"
    echo "    --output-dir DIR             Output directory (default: generated-strategies)"
    echo "    -o, --output FILE            Output file for one source .bat"
    echo "    -f, --force                  Overwrite existing .nfqws2"
    echo "    --zapret-dir DIR             Directory with bin/, lists/, lua/ assets"
    echo "    --runtime-dir DIR            Runtime assets dir (default: zapret-latest)"
    echo "    --no-sync-assets             Do not copy missing Lua/blobs to --runtime-dir"
    echo "    --no-validate                Skip nfqws2 --dry-run validation"
    echo "    -q, --quiet                  Suppress warnings and details"
    echo "    -h, --help                   Show this help"
    echo
    echo "Examples:"
    echo "    $(basename "$0") convert"
    echo "    $(basename "$0") convert --all --input-dir /path/to/Flowseal-repo"
    echo "    $(basename "$0") convert -o custom-strategies/test.nfqws2 strategy.bat"
    echo
    echo "Full converter options: python3 $BASE_DIR/convert_zapret1_to_zapret2.py --help"
}

# Автоматическая генерация .nfqws2 из всех .bat репозитория Flowseal.
# Результат сначала собирается во временном каталоге и только после успешной
# конвертации заменяет generated-strategies. Так неудачное обновление не
# уничтожает предыдущий рабочий набор.
# Аргументы:
#   $1 - каталог с .bat (по умолчанию REPO_DIR)
generate_flowseal_strategies() {
    local input_dir="${1:-$REPO_DIR}"
    local output_dir="${GENERATED_STRATEGIES_DIR:-$BASE_DIR/generated-strategies}"
    local converter="$BASE_DIR/convert_zapret1_to_zapret2.py"
    local runtime_dir="${REPO_DIR:-$input_dir}"

    if [[ ! -f "$converter" ]]; then
        log "Ошибка: конвертер не найден: $converter"
        return 1
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        log "Ошибка: Python 3 не установлен — генерация стратегий пропущена"
        return 1
    fi
    if [[ ! -d "$input_dir" ]]; then
        log "Ошибка: каталог стратегий Flowseal не найден: $input_dir"
        return 1
    fi

    local parent_dir
    parent_dir=$(dirname "$output_dir")
    mkdir -p "$parent_dir" || return 1

    # В комментариях сгенерированных файлов сохраняем относительный путь
    # (zapret-latest/...), если каталог находится внутри репозитория.
    local input_arg="$input_dir"
    if [[ "$input_dir" == "$BASE_DIR/"* ]]; then
        input_arg="${input_dir#"$BASE_DIR"/}"
    fi

    local tmp_dir log_file rc=0
    tmp_dir=$(mktemp -d "${output_dir}.new.XXXXXX") || return 1
    chmod 755 "$tmp_dir" || {
        rm -rf "$tmp_dir"
        return 1
    }
    log_file=$(mktemp) || {
        rm -rf "$tmp_dir"
        return 1
    }

    (
        cd "$BASE_DIR" || exit 1
        python3 "$converter" --all \
            --input-dir "$input_arg" \
            --output-dir "$tmp_dir" \
            --runtime-dir "$runtime_dir"
    ) >"$log_file" 2>&1 || rc=$?

    if [[ $rc -ne 0 ]] || ! compgen -G "$tmp_dir/*.nfqws2" >/dev/null; then
        log "Ошибка: не удалось сгенерировать стратегии Flowseal (код $rc)"
        sed 's/^/    /' "$log_file" >&2
        rm -rf "$tmp_dir" "$log_file"
        return 1
    fi

    # Атомарная замена: старый набор остаётся на месте, пока новый не готов.
    local old_dir="${output_dir}.old.$$"
    if [[ -d "$output_dir" ]]; then
        rm -rf "$old_dir"
        mv "$output_dir" "$old_dir" || {
            rm -rf "$tmp_dir" "$log_file"
            return 1
        }
    fi
    if ! mv "$tmp_dir" "$output_dir"; then
        [[ -d "$old_dir" ]] && mv "$old_dir" "$output_dir"
        rm -rf "$tmp_dir" "$log_file"
        return 1
    fi
    rm -rf "$old_dir" "$log_file"

    local count
    count=$(find "$output_dir" -maxdepth 1 -type f -name "*.nfqws2" | wc -l)
    log "Сгенерировано стратегий Flowseal: $count ($output_dir)"
    return 0
}

# Обработчик команды convert
handle_convert_command() {
    local converter="$BASE_DIR/convert_zapret1_to_zapret2.py"

    if [[ ! -f "$converter" ]]; then
        handle_error "Конвертер не найден: $converter"
    fi

    case "${1:-}" in
        -h|--help)
            show_convert_usage
            return 0
            ;;
        "")
            # Без аргументов атомарно перегенерируем весь набор из
            # zapret-latest. Это безопасно: generated-strategies является
            # производным каталогом и исключён из git.
            generate_flowseal_strategies "$REPO_DIR"
            return $?
            ;;
    esac

    if ! command -v python3 >/dev/null 2>&1; then
        handle_error "Python 3 не установлен. Нужен python3 для работы конвертера."
    fi

    # Конвертер использует относительные пути от корня репозитория.
    (
        cd "$BASE_DIR" || exit 1
        python3 "$converter" "$@"
    )
}

# Интерактивная конвертация из главного меню
run_convert_interactive() {
    local input_dir output_dir overwrite_choice

    echo "=== Конвертация стратегий .bat -> .nfqws2 ==="
    echo
    read -r -p "Каталог с .bat [zapret-latest]: " input_dir
    input_dir="${input_dir:-zapret-latest}"

    read -r -p "Каталог для .nfqws2 [generated-strategies]: " output_dir
    output_dir="${output_dir:-generated-strategies}"

    read -r -p "Перезаписывать существующие .nfqws2? [y/N]: " overwrite_choice

    local convert_args=(--all --input-dir "$input_dir" --output-dir "$output_dir")
    if [[ "${overwrite_choice:-N}" =~ ^[Yy]$ ]]; then
        convert_args+=(--force)
    fi

    handle_convert_command "${convert_args[@]}" || return 1
    echo
    read -r -p "Нажмите Enter для продолжения..." _
}

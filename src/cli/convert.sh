#!/usr/bin/env bash

# =============================================================================
# CLI: Конвертация стратегий .bat (zapret1/zapret2) в .nfqws2
# =============================================================================

# Справка для convert
show_convert_usage() {
    echo "Usage: $(basename "$0") convert [options] [--] [.bat ...]"
    echo
    echo "Convert zapret1 (.bat/winws) and native zapret2 (.bat/winws2) Flowseal"
    echo "strategies to .nfqws2. Without arguments runs --all for zapret-latest."
    echo
    echo "Options (passed to convert_zapret1_to_zapret2.py):"
    echo "    --all                        Convert all .bat from --input-dir"
    echo "    --input-dir DIR              Source .bat directory (default: zapret-latest)"
    echo "    --output-dir DIR             Output directory (default: custom-strategies)"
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
            # Без аргументов конвертируем все .bat из zapret-latest.
            set -- --all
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

    read -r -p "Каталог для .nfqws2 [custom-strategies]: " output_dir
    output_dir="${output_dir:-custom-strategies}"

    read -r -p "Перезаписывать существующие .nfqws2? [y/N]: " overwrite_choice

    local convert_args=(--all --input-dir "$input_dir" --output-dir "$output_dir")
    if [[ "${overwrite_choice:-N}" =~ ^[Yy]$ ]]; then
        convert_args+=(--force)
    fi

    handle_convert_command "${convert_args[@]}" || return 1
    echo
    read -r -p "Нажмите Enter для продолжения..." _
}

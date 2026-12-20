#!/usr/bin/env bash

# =============================================================================
# CLI: Загрузка зависимостей
# =============================================================================

# Справка для download-deps
show_download_deps_usage() {
    echo "Usage: $(basename "$0") download-deps [options]"
    echo
    echo "Download/update zapret (nfqws), zapret2 (nfqws2) and strategies repositories."
    echo
    echo "Options:"
    echo "    -d, --default               Use recommended versions (non-interactive)"
    echo "    -z, --zapret-version VER    Zapret 1 version (e.g., v72.9)"
    echo "    -z2, --zapret2-version VER  Zapret 2 version (e.g., v1.0.8)"
    echo "    -s, --strat-version VER     Strategy version (commit hash or tag)"
    echo "    -h, --help                  Show this help"
    echo
    echo "Examples:"
    echo "    $(basename "$0") download-deps                      # Interactive mode"
    echo "    $(basename "$0") download-deps --default            # Use recommended versions"
    echo "    $(basename "$0") download-deps -z v72.9 -z2 v1.0.8 -s master"
}

# Подменю управления зависимостями
show_dependencies_menu() {
    clear
    echo ""
    echo "=== Управление зависимостями ==="
    echo "1. Скачать зависимости (интерактивный выбор версий)"
    echo "2. Скачать рекомендованные версии"
    echo "3. Показать список стратегий"
    echo "0. Назад"
    read -p "Выберите действие: " choice
    case $choice in
    1)
        handle_download_deps_command || show_error "Не удалось загрузить зависимости"
        read -p "Нажмите Enter для продолжения..."
        ;;
    2)
        handle_download_deps_command --default || show_error "Не удалось загрузить зависимости"
        read -p "Нажмите Enter для продолжения..."
        ;;
    3)
        show_strategies
        read -p "Нажмите Enter для продолжения..."
        show_dependencies_menu
        ;;
    0) return ;;
    *)
        show_error "Неверный выбор"
        show_dependencies_menu
        ;;
    esac
}

# Обработчик команды download-deps
handle_download_deps_command() {
    local zapret_version=""
    local zapret2_version=""
    local strat_version=""
    local interactive=true
    local use_defaults=false

    # Парсинг аргументов
    while [[ $# -gt 0 ]]; do
        case $1 in
            -z|--zapret-version)
                zapret_version="$2"
                interactive=false
                shift 2
                ;;
            -z2|--zapret2-version)
                zapret2_version="$2"
                interactive=false
                shift 2
                ;;
            -s|--strat-version)
                strat_version="$2"
                interactive=false
                shift 2
                ;;
            -d|--default)
                use_defaults=true
                interactive=false
                shift
                ;;
            -h|--help)
                show_download_deps_usage
                return 0
                ;;
            *)
                echo "Unknown option: $1"
                show_download_deps_usage
                return 1
                ;;
        esac
    done

    # Режим с флагом --default
    if [[ "$use_defaults" == true ]]; then
        echo "Загрузка зависимостей (рекомендованные версии)"
        echo ""
        zapret_version="$ZAPRET_RECOMMENDED_VERSION"
        zapret2_version="$ZAPRET2_RECOMMENDED_VERSION"
        strat_version="$MAIN_REPO_REV"
    # Интерактивный режим - спрашиваем версии
    elif [[ "$interactive" == true ]]; then
        echo "Загрузка зависимостей (nfqws + nfqws2 + стратегии)"
        echo ""

        # Выбор версии zapret
        select_zapret_version_interactive
        zapret_version="$selected_zapret_version"

        echo ""

        # Выбор версии zapret2
        select_zapret2_version_interactive
        zapret2_version="$selected_zapret2_version"

        echo ""

        # Выбор версии стратегий
        select_strategy_version_interactive
        strat_version="$selected_strat_version"
    fi

    # Если выбрана версия nfqws
    if [[ $zapret_version != "" ]]; then
        echo ""
        echo "Загрузка nfqws (version: $zapret_version)..."
        download_nfqws "$zapret_version"
    else
        echo ""
        echo "Пропуск загрузки nfqws"
    fi

    # Если выбрана версия nfqws2
    if [[ $zapret2_version != "" ]]; then
        echo ""
        echo "Загрузка nfqws2 (version: $zapret2_version)..."
        download_zapret2 "$zapret2_version"
    else
        echo ""
        echo "Пропуск загрузки nfqws2"
    fi

    # Если выбрана версия стратегий
    if [[ $strat_version != "" ]]; then
        echo ""
        echo "Загрузка стратегий (version: $strat_version)..."

        # Устанавливаем глобальный флаг интерактивности для setup_repository
        INTERACTIVE_MODE="$interactive"
        setup_repository "$strat_version"

        # Сразу конвертируем .bat из свежего репозитория Flowseal.
        # generated-strategies/ исключён из git и всегда является производным
        # каталогом, поэтому его можно безопасно перегенерировать.
        echo ""
        echo "Генерация .nfqws2 из стратегий Flowseal..."
        if declare -F generate_flowseal_strategies >/dev/null 2>&1; then
            if ! generate_flowseal_strategies "$REPO_DIR"; then
                echo "Предупреждение: стратегии Flowseal не сгенерированы, используются прежние."
            fi
        else
            echo "Предупреждение: генератор стратегий недоступен."
        fi

        echo ""
        echo "Зависимости успешно загружены."
    else
        echo ""
        echo "Пропуск загрузки стратегий"
    fi

    return 0
}

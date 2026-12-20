#!/usr/bin/env bash

set -e

# Константы путей
HOME_DIR_PATH="$(realpath "$(dirname "$0")")"
BASE_DIR="$HOME_DIR_PATH"
CONF_FILE="$HOME_DIR_PATH/conf.env"
CUSTOM_STRATEGIES_DIR="$HOME_DIR_PATH/custom-strategies"
# Стратегии, сгенерированные конвертером из .bat репозитория Flowseal.
# Каталог полностью управляется автоматикой и исключён из git.
GENERATED_STRATEGIES_DIR="$HOME_DIR_PATH/generated-strategies"
REPO_DIR="$HOME_DIR_PATH/zapret-latest"
NFQWS_PATH="$HOME_DIR_PATH/nfqws"
ZAPRET2_DIR="$HOME_DIR_PATH/zapret2-latest"
NFQWS2_PATH="$ZAPRET2_DIR/nfqws2"

# Подключаем библиотеки
source "$HOME_DIR_PATH/src/lib/elevate.sh"
source "$HOME_DIR_PATH/src/lib/constants.sh"
source "$HOME_DIR_PATH/src/lib/common.sh"
source "$HOME_DIR_PATH/src/lib/zapret2.sh"
source "$HOME_DIR_PATH/src/lib/download.sh"
source "$HOME_DIR_PATH/src/lib/desktop.sh"
source "$HOME_DIR_PATH/src/lib/permissions.sh"
source "$HOME_DIR_PATH/src/lib/ipswitch.sh"
source "$HOME_DIR_PATH/src/lib/firewall.sh"

# Подключаем CLI модули
source "$HOME_DIR_PATH/src/cli/menu.sh"
source "$HOME_DIR_PATH/src/cli/service.sh"
source "$HOME_DIR_PATH/src/cli/config.sh"
source "$HOME_DIR_PATH/src/cli/strategy.sh"
source "$HOME_DIR_PATH/src/cli/download.sh"
source "$HOME_DIR_PATH/src/cli/desktop.sh"
source "$HOME_DIR_PATH/src/cli/run.sh"
source "$HOME_DIR_PATH/src/cli/permissions.sh"
source "$HOME_DIR_PATH/src/cli/convert.sh"

check_dependencies

# Главный парсер команд
case "${1:-}" in
    service)
        shift
        handle_service_command "$@"
        ;;
    config)
        shift
        handle_config_command "$@"
        ;;
    strategy)
        shift
        handle_strategy_command "$@"
        ;;
    convert)
        shift
        handle_convert_command "$@"
        ;;
    download-deps)
        shift
        handle_download_deps_command "$@"
        ;;
    desktop)
        shift
        handle_desktop_command "$@"
        ;;
    run)
        shift
        run_zapret_command "$@"
        ;;
    daemon)
        run_daemon
        ;;
    kill)
        stop_zapret
        ;;
    setup-permissions)
        shift
        handle_permissions_command "$@"
        ;;
    -h|--help|help)
        show_usage
        ;;
    "")
        run_interactive
        ;;
    *)
        echo "Unknown command: $1"
        echo "Run '$(basename "$0") --help' for usage information."
        exit 1
        ;;
esac

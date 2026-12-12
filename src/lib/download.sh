#!/usr/bin/env bash

# =============================================================================
# Функции для скачивания зависимостей (nfqws, стратегии)
# =============================================================================

# Guard: проверяем что файл не был уже загружен
[[ -n "${_DOWNLOAD_SH_LOADED:-}" ]] && return 0
_DOWNLOAD_SH_LOADED=1

# Подключаем зависимости
source "$(dirname "${BASH_SOURCE[0]}")/constants.sh"
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

# -----------------------------------------------------------------------------
# Скачивание nfqws бинарника
# -----------------------------------------------------------------------------

# Определение платформы для скачивания бинарника
detect_platform_dir() {
    local os arch platform

    os=$(uname -s)
    arch=$(uname -m)

    case "$os" in
        Linux)
            case "$arch" in
                x86_64) platform="linux-x86_64" ;;
                i686|i386) platform="linux-x86" ;;
                armv7*|armv6*) platform="linux-arm" ;;
                aarch64) platform="linux-arm64" ;;
                mips64) platform="linux-mips64" ;;
                mips64el) platform="linux-mips64el" ;;
                mipsel) platform="linux-mipsel" ;;
                mips) platform="linux-mips" ;;
                ppc*) platform="linux-ppc" ;;
                *) handle_error "Неподдерживаемая архитектура Linux: $arch" ;;
            esac
            ;;
        Darwin)
            platform="mac64"
            ;;
        FreeBSD)
            platform="freebsd-x86_64"
            ;;
        MINGW*|MSYS*|CYGWIN*|Windows*)
            case "$arch" in
                x86_64) platform="windows-x86_64" ;;
                i686|i386) platform="windows-x86" ;;
                *) handle_error "Неподдерживаемая архитектура Windows: $arch" ;;
            esac
            ;;
        *)
            handle_error "Неподдерживаемая ОС: $os"
            ;;
    esac

    echo "$platform"
}

# Получение последней версии zapret из GitHub
resolve_zapret_version() {
    local version="${1:-latest}"

    if [[ "$version" != "latest" ]]; then
        echo "$version"
        return
    fi

    local tag
    tag=$(curl -fsSL "https://api.github.com/repos/${ZAPRET_REPO}/releases/latest" \
        | grep -oP '"tag_name":\s*"\K(.*?)(?=")' || true)

    [[ -z "$tag" ]] && handle_error "Не удалось определить последний релиз zapret"
    echo "$tag"
}

# Скачивание релиза zapret
download_zapret_release() {
    local tag="$1"
    local archive="zapret-${tag}.tar.gz"
    local url="https://github.com/${ZAPRET_REPO}/releases/download/${tag}/${archive}"
    local tmp="/tmp/${archive}"
    
    elevate rm -rf "$tmp"

    log "Скачивание zapret: $url" >&2
    curl -fL "$url" -o "$tmp" || handle_error "Ошибка при скачивании zapret"
    echo "$tmp"
}

# Извлечение бинарника nfqws из архива
extract_nfqws_binary() {
    local archive="$1"
    local platform_dir="$2"
    local out_dir="$3"
    local binary_name="nfqws"
    local tmpdir
    tmpdir=$(mktemp -d)

    log "Извлечение архива zapret..." >&2
    tar -xzf "$archive" -C "$tmpdir" || handle_error "Ошибка при извлечении архива"

    local bin_path
    bin_path=$(find "$tmpdir" -type f -path "*binaries/${platform_dir}/${binary_name}" | head -n1 || true)

    [[ -z "$bin_path" ]] && handle_error "Бинарник ${binary_name} не найден для платформы ${platform_dir}"

    # Атомарная замена: не ломает уже запущенный процесс и работает при ETXTBSY.
    local dst="${out_dir}/${binary_name}"
    cp "$bin_path" "${dst}.new"
    chmod +x "${dst}.new"
    mv -f "${dst}.new" "$dst"

    log "Бинарник сохранён: ${dst}" >&2
    rm -rf "$tmpdir" "$archive"
}

# Главная функция скачивания nfqws
# Требует: BASE_DIR или NFQWS_PATH
download_nfqws() {
    local version="${1:-latest}"
    local out_dir="${BASE_DIR:-$(dirname "$NFQWS_PATH")}"
    

    log "Скачивание nfqws (версия: $version)..." >&2

    local platform tag archive

    platform=$(detect_platform_dir)
    log "Определена платформа: $platform" >&2

    tag=$(resolve_zapret_version "$version")
    log "Используется версия релиза: $tag" >&2

    archive=$(download_zapret_release "$tag")
    extract_nfqws_binary "$archive" "$platform" "$out_dir"

    # Проверяем что файл создан
    if [[ ! -f "$out_dir/nfqws" ]]; then
        show_error "Бинарник nfqws не был создан"
        return 0
    fi

    log "Бинарник nfqws успешно загружен" >&2
}

# -----------------------------------------------------------------------------
# Скачивание nfqws2 (zapret2)
# -----------------------------------------------------------------------------

resolve_zapret2_version() {
    local version="${1:-latest}"

    if [[ "$version" != "latest" ]]; then
        echo "$version"
        return
    fi

    local tag
    tag=$(curl -fsSL "https://api.github.com/repos/${ZAPRET2_REPO}/releases/latest" \
        | grep -oP '"tag_name":\s*"\K(.*?)(?=")' || true)

    [[ -z "$tag" ]] && handle_error "Не удалось определить последний релиз zapret2"
    echo "$tag"
}

download_zapret2_release() {
    local tag="$1"
    local archive="zapret2-${tag}.tar.gz"
    local url="https://github.com/${ZAPRET2_REPO}/releases/download/${tag}/${archive}"
    local tmp="/tmp/${archive}"

    elevate rm -rf "$tmp"

    log "Скачивание zapret2: $url" >&2
    curl -fL "$url" -o "$tmp" || handle_error "Ошибка при скачивании zapret2"
    echo "$tmp"
}

extract_zapret2() {
    local archive="$1"
    local platform_dir="$2"
    local out_dir="$3"
    local tmpdir
    tmpdir=$(mktemp -d)

    log "Извлечение архива zapret2..." >&2
    tar -xzf "$archive" -C "$tmpdir" || handle_error "Ошибка при извлечении архива zapret2"

    local bin_path
    bin_path=$(find "$tmpdir" -type f -path "*binaries/${platform_dir}/nfqws2" | head -n1 || true)
    [[ -z "$bin_path" ]] && handle_error "Бинарник nfqws2 не найден для платформы ${platform_dir}"

    mkdir -p "$out_dir/lua" "$out_dir/bin"
    # Атомарная замена: не ломает уже запущенный процесс и работает при ETXTBSY.
    cp "$bin_path" "${out_dir}/nfqws2.new"
    chmod +x "${out_dir}/nfqws2.new"
    mv -f "${out_dir}/nfqws2.new" "${out_dir}/nfqws2"

    local lua_src
    lua_src=$(find "$tmpdir" -type d -path "*/lua" | head -n1 || true)
    [[ -z "$lua_src" ]] && handle_error "Lua-библиотеки zapret2 не найдены в архиве"
    cp "$lua_src"/*.lua "${out_dir}/lua/"

    # Стандартные фейки zapret2 — могут пригодиться для будущих стратегий
    local fake_src
    fake_src=$(find "$tmpdir" -type d -path "*/files/fake" | head -n1 || true)
    if [[ -n "$fake_src" ]]; then
        cp "$fake_src"/* "${out_dir}/bin/" 2>/dev/null || true
    fi

    log "nfqws2 сохранён: ${out_dir}/nfqws2" >&2
    log "Lua-библиотеки: ${out_dir}/lua/" >&2
    rm -rf "$tmpdir" "$archive"
}

download_zapret2() {
    local version="${1:-latest}"
    local out_dir="${ZAPRET2_DIR:-${BASE_DIR}/zapret2-latest}"

    log "Скачивание nfqws2 (версия: $version)..." >&2

    local platform tag archive
    platform=$(detect_platform_dir)
    log "Определена платформа: $platform" >&2

    tag=$(resolve_zapret2_version "$version")
    log "Используется версия релиза zapret2: $tag" >&2

    mkdir -p "$out_dir"
    archive=$(download_zapret2_release "$tag")
    extract_zapret2 "$archive" "$platform" "$out_dir"

    if [[ ! -x "$out_dir/nfqws2" ]]; then
        show_error "Бинарник nfqws2 не был создан"
        return 0
    fi

    log "nfqws2 успешно загружен" >&2
}

# -----------------------------------------------------------------------------
# Получение списка версий из GitHub
# -----------------------------------------------------------------------------

# Получение списка git тегов из удалённого репозитория
get_git_tags() {
    local repo_url="$1"

    # Получаем список тегов через git ls-remote, сортируем от новых к старым
    git ls-remote --tags --sort=-v:refname "$repo_url" 2>/dev/null | \
        grep -v '\^{}' | \
        awk '{print $2}' | \
        sed 's|refs/tags/||' || echo ""
}

# -----------------------------------------------------------------------------
# Интерактивный выбор версий
# -----------------------------------------------------------------------------

# Интерактивный выбор версии zapret (nfqws)
# Записывает результат в переменную $selected_zapret_version
select_zapret_version_interactive() {
    clear
    echo "Выберите версию zapret (nfqws):"
    echo ""
    echo "1) $ZAPRET_RECOMMENDED_VERSION (Рекомендованная, протестированная)"
    echo "2) latest (Последняя доступная версия)"
    echo "3) Ввести версию вручную"
    echo "4) Выбрать из доступных версий"
    echo "5) Пропустить"
    echo ""

    read -p "Ваш выбор [1-5]: " choice

    case $choice in
        1)
            selected_zapret_version="$ZAPRET_RECOMMENDED_VERSION"
            ;;
        2)
            selected_zapret_version="latest"
            ;;
        3)
            read -p "Введите версию (тег): " selected_zapret_version
            if [[ -z "$selected_zapret_version" ]]; then
                show_error "Версия не может быть пустой!"
                select_zapret_version_interactive
            fi
            ;;
        4)
            echo "Загрузка списка версий..."
            local tags
            tags=$(get_git_tags "https://github.com/${ZAPRET_REPO}")

            if [[ -z "$tags" ]]; then
                show_error "Теги не найдены в репозитории"
                return 0
            fi

            # Преобразуем в массив
            local tag_array=()
            while IFS= read -r line; do
                tag_array+=("$line")
            done <<< "$tags"

            if [[ ${#tag_array[@]} -eq 0 ]]; then
                show_error "Теги не найдены в репозитории"
                return 0
            fi

            # Формируем финальный список с рекомендованной версией первой
            local final_array=()

            # Добавляем рекомендованную версию первой с меткой
            final_array+=("$ZAPRET_RECOMMENDED_VERSION (рекомендованная)")

            # Добавляем остальные версии, пропуская рекомендованную если встретим
            for tag in "${tag_array[@]}"; do
                if [[ "$tag" != "$ZAPRET_RECOMMENDED_VERSION" ]]; then
                    final_array+=("$tag")
                fi
            done

            echo ""
            echo "Доступные версии (рекомендованная первая, остальные от новых к старым):"
            select tag in "${final_array[@]}"; do
                if [[ -n "$tag" ]]; then
                    # Убираем метку "(рекомендованная)" если есть
                    selected_zapret_version="${tag% (рекомендованная)}"
                    echo "Выбрана версия: $selected_zapret_version"
                    break
                fi
                show_error "Неверный выбор. Попробуйте еще раз."
            done
            ;;
        5)
            echo -e "Пропуск загрузки nfqws\n"
            return 0
            ;;
        *)
            show_error "Такого варианта нет"
            select_zapret_version_interactive
            ;;
    esac
}

# Интерактивный выбор версии zapret2 (nfqws2)
# Записывает результат в переменную $selected_zapret2_version
select_zapret2_version_interactive() {
    clear
    echo "Выберите версию zapret2 (nfqws2):"
    echo ""
    echo "1) $ZAPRET2_RECOMMENDED_VERSION (Рекомендованная)"
    echo "2) latest (Последняя доступная версия)"
    echo "3) Ввести версию вручную"
    echo "4) Пропустить"
    echo ""

    read -p "Ваш выбор [1-4]: " choice

    case $choice in
        1)
            selected_zapret2_version="$ZAPRET2_RECOMMENDED_VERSION"
            ;;
        2)
            selected_zapret2_version="latest"
            ;;
        3)
            read -p "Введите версию (тег): " selected_zapret2_version
            if [[ -z "$selected_zapret2_version" ]]; then
                show_error "Версия не может быть пустой!"
                select_zapret2_version_interactive
            fi
            ;;
        4)
            echo -e "Пропуск загрузки nfqws2\n"
            selected_zapret2_version=""
            return 0
            ;;
        *)
            show_error "Такого варианта нет"
            select_zapret2_version_interactive
            ;;
    esac
}

# Интерактивный выбор версии стратегий
# Записывает результат в переменную $selected_strat_version
select_strategy_version_interactive() {
    clear
    echo "Выберите версию стратегий:"
    echo ""
    echo "1) $MAIN_REPO_REV (Рекомендованная, протестированная)"
    echo "2) Ввести хеш/тег вручную"
    echo "3) Выбрать из доступных тегов"
    echo ""

    read -p "Ваш выбор [1-3]: " choice

    case $choice in
        1)
            selected_strat_version="$MAIN_REPO_REV"
            ;;
        2)
            read -p "Введите хеш коммита или тег: " selected_strat_version
            if [[ -z "$selected_strat_version" ]]; then
                show_error "Версия не может быть пустой!"
                select_strategy_version_interactive
            fi
            ;;
            
        3)
            echo "Загрузка списка тегов..."
            local tags
            tags=$(get_git_tags "$REPO_URL")

            if [[ -z "$tags" ]]; then
                show_error "Теги не найдены в репозитории"
                select_strategy_version_interactive
            fi

            # Преобразуем в массив
            local tag_array=()
            while IFS= read -r line; do
                tag_array+=("$line")
            done <<< "$tags"

            if [[ ${#tag_array[@]} -eq 0 ]]; then
                show_error "Теги не найдены в репозитории"
                select_strategy_version_interactive
            fi

            echo ""
            echo "Доступные теги (от новых к старым):"
            select tag in "${tag_array[@]}"; do
                if [[ -n "$tag" ]]; then
                    selected_strat_version="$tag"
                    echo "Выбран тег: $tag"
                    break
                fi
                show_error "Неверный выбор. Попробуйте еще раз."
            done
            ;;
        *)
            show_error "Такого варианта нет"
            select_strategy_version_interactive
            ;;
    esac
}

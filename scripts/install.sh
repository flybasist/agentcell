#!/usr/bin/env bash
# Установка и обновление agentcell одной командой: с нуля, с любой прошлой версии
# (v0.1.0, v0.2.x) и повторно для обновления Claude Code.
#
# Что делает по шагам:
#   1. проверяет окружение (macOS, Colima, Docker CLI и то, что им может мешать);
#   2. только macOS: если в конфиге ещё нет папок проектов, спрашивает их и создаёт конфиг;
#   3. только macOS: создаёт, запускает или перенастраивает собственную VM Colima
#      (профиль agentcell);
#   4. собирает Docker-образ (внутри Claude Code и то, что нужно установленным плагинам);
#   5. ставит или убирает выбранные плагины (~/.config/agentcell/plugins/<имя>/), копирует
#      команду agentcell в BIN_DIR и записывает, что и куда поставлено
#      (~/.config/agentcell/install-record, его читает scripts/uninstall.sh);
#   6. только macOS: находит образ agentcell от v0.1.0 в других docker-контекстах и
#      предлагает его удалить.
# Токен входа и хранилища проектов при обновлении не трогаются.
#
# Использование:
#   ./scripts/install.sh                        установить или обновить
#   ./scripts/install.sh --with kind            то же и поставить плагин kind (флаг можно повторять)
#   ./scripts/install.sh --without kind         убрать плагин kind вместе с его настройками
#   ./scripts/install.sh --check                только проверить окружение, ничего не меняя
#   ./scripts/install.sh --project-dir ~/src    папка проектов без вопросов (можно повторять;
#                                               действует, только если в конфиге ещё нет папок)
#   ./scripts/install.sh --vm-memory 4          память VM в ГиБ без вопросов (то же условие)
# Список плагинов и правила: docs/PLUGINS.md.
#
# Настройки через переменные окружения:
#   CLAUDE_CODE_VERSION  закрепить версию Claude Code (по умолчанию latest)
#   KUBECTL_VERSION      другая версия kubectl, если он нужен плагину (по умолчанию — из Dockerfile)
#   BIN_DIR              куда положить команду agentcell (по умолчанию — туда же, куда в прошлый
#                        раз по записи установщика, а при первой установке ~/bin)
#   AGENTCELL_IMAGE      имя Docker-образа (по умолчанию agentcell)
#   AGENTCELL_STATE      папка хранилища (по умолчанию ~/.config/agentcell/state). Её читает сам
#                        agentcell при каждом запуске; установщик лишь записывает её в
#                        install-record, поэтому задавайте её постоянно (в ~/.zshrc), а не
#                        только на время установки.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LAUNCHER_SRC="$ROOT_DIR/scripts/agentcell"
IMAGE="${AGENTCELL_IMAGE:-agentcell}"
CONFIG_DIR="$HOME/.config/agentcell"
CONFIG_FILE="$CONFIG_DIR/config"
STATE_DIR="${AGENTCELL_STATE:-$CONFIG_DIR/state}"
RECORD_FILE="$CONFIG_DIR/install-record"   # что и куда поставлено (читает uninstall.sh)

# Куда ставить команду: BIN_DIR из окружения; иначе туда же, куда в прошлый раз (иначе при
# обновлении новая команда легла бы в ~/bin, а старая осталась бы на прежнем месте); иначе ~/bin.
PREVIOUS_LAUNCHER="$(awk -F= '$1 == "LAUNCHER" { sub(/^[^=]*=/, ""); print; exit }' "$RECORD_FILE" 2>/dev/null || true)"
if [ -z "${BIN_DIR:-}" ] && [ -n "$PREVIOUS_LAUNCHER" ]; then
    BIN_DIR="$(dirname "$PREVIOUS_LAUNCHER")"
fi
BIN_DIR="${BIN_DIR:-$HOME/bin}"
PLUGINS_DIR="$CONFIG_DIR/plugins"   # куда ставятся плагины (там же их настройки)
PLUGINS_SRC="$ROOT_DIR/plugins"     # плагины в репозитории

# Должно совпадать с VM_PROFILE и DOCKER_CONTEXT_NAME в scripts/agentcell.
VM_PROFILE="agentcell"
DOCKER_CONTEXT_NAME="colima-agentcell"

# Значения по умолчанию для нового конфига (те же, что в scripts/agentcell).
DEFAULT_VM_MEMORY=6
TESTED_COLIMA_MINOR=10   # проверено на Colima 0.10; более старые версии — предупреждение

PLATFORM=linux
if [ "$(uname -s)" = "Darwin" ]; then
    PLATFORM=macos
fi

die() {
    echo "ERROR: $1" >&2
    shift
    local line
    for line in "$@"; do
        echo "       $line" >&2
    done
    exit 1
}

info() {
    echo "INFO: $1"
}

warn() {
    echo "WARN: $1"
}

# Есть ли у скрипта собеседник: вопросы задаём, только если ввод идёт с клавиатуры.
# Куда идёт вывод, не важно: с `./scripts/install.sh | tee install.log` вопросы тоже работают
# (подсказка read -p печатается в stderr, то есть в терминал).
has_terminal() {
    [ -t 0 ]
}

# Вопрос «да/нет», по умолчанию «нет». Без терминала ответ всегда «нет».
ask_yes_no() {
    local answer=""
    has_terminal || return 1
    read -r -p "$1 [y/N] " answer || true
    case "$answer" in
        y|Y|yes|YES) return 0 ;;
    esac
    return 1
}

# Значение поля из манифеста плагина (КЛЮЧ=значение). Нет файла или поля — пустая строка.
# Копия функции из scripts/agentcell: скрипты самодостаточны, поэтому держим их в синхроне.
manifest_get() {
    awk -F= -v k="$2" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "$1" 2>/dev/null || true
}

# Имя плагина: только a-z и 0-9 (по нему называются функции плагина).
check_plugin_name() {
    case "$1" in
        ''|*[!a-z0-9]*) die "Bad plugin name '$1': use only a-z and 0-9." ;;
    esac
}

# Имена установленных плагинов через пробел.
installed_plugins() {
    local dir out=""
    for dir in "$PLUGINS_DIR"/*/; do
        if [ -f "${dir}plugin.sh" ]; then
            out="$out $(basename "$dir")"
        fi
    done
    echo "$out"
}

# Манифест плагина: из репозитория, а если там его нет — из установленной копии.
plugin_manifest() {
    if [ -f "$PLUGINS_SRC/$1/plugin.conf" ]; then
        echo "$PLUGINS_SRC/$1/plugin.conf"
    else
        echo "$PLUGINS_DIR/$1/plugin.conf"
    fi
}

# Значение ключа из основного конфига (для проверок памяти). Нет — пустая строка.
config_get() {
    [ -f "$CONFIG_FILE" ] || return 0
    awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "$CONFIG_FILE" 2>/dev/null || true
}

usage() {
    cat <<'EOF'
Usage: ./scripts/install.sh [options]

  (no options)          install or update agentcell
  --with <plugin>       also install a plugin (can be repeated), e.g. --with kind
  --without <plugin>    remove a plugin and its settings
  --check               only check the environment, change nothing
  --project-dir <dir>   project folder for a new config, no questions (can be repeated)
  --vm-memory <GiB>     VM memory for a new config, no questions

Environment: CLAUDE_CODE_VERSION, KUBECTL_VERSION, BIN_DIR, AGENTCELL_IMAGE, AGENTCELL_STATE.
Details: docs/QUICKSTART.md
EOF
}

# --- Проверка окружения ----------------------------------------------------------------
# Сначала собираем все проблемы, потом сообщаем разом, чтобы не чинить их по одной.
# ERROR — установка невозможна; WARN — можно продолжать, но стоит знать.

PROBLEMS=0
CREDS_STORE=""   # хранилище паролей docker из ~/.docker/config.json (заполняет check_environment)

problem() {
    echo "ERROR: $1" >&2
    shift
    local line
    for line in "$@"; do
        echo "       $line" >&2
    done
    PROBLEMS=$((PROBLEMS + 1))
}

check_environment() {
    local version major minor memory total_gib free_gib others

    if [ "$(id -u)" -eq 0 ]; then
        problem "Do not run this script as root or with sudo." \
            "agentcell lives in your home folder; files created by root would break it."
    fi

    if [ "$PLATFORM" != "macos" ]; then
        if ! docker info >/dev/null 2>&1; then
            problem "Docker is not available." \
                "Install it (sudo apt install docker.io), add your user to the 'docker' group and log in again."
        fi
        return 0
    fi

    version="$(sw_vers -productVersion 2>/dev/null || echo 0)"
    if [ "${version%%.*}" -lt 13 ]; then
        problem "macOS 13 or newer is required (this Mac: $version): the agentcell VM uses virtiofs."
    fi
    if [ "$(uname -m)" != "arm64" ]; then
        warn "This Mac is not Apple Silicon. agentcell is tested only on Apple Silicon."
    fi

    if ! command -v colima >/dev/null 2>&1; then
        problem "Colima is not installed." "Install it: brew install colima docker"
    else
        version="$( { colima version </dev/null 2>/dev/null || true; } | sed -n 's/^colima version v\{0,1\}//p')"
        major="${version%%.*}"
        minor="$(echo "$version" | cut -d. -f2)"
        case "$major.$minor" in
            *[!0-9.]*|.|*.|.*)
                warn "Could not read the Colima version ('$version'). agentcell is tested with Colima 0.$TESTED_COLIMA_MINOR."
                ;;
            *)
                if [ "$major" -eq 0 ] && [ "$minor" -lt "$TESTED_COLIMA_MINOR" ]; then
                    warn "Colima $version is older than the tested 0.$TESTED_COLIMA_MINOR. Update it: brew upgrade colima"
                fi
                ;;
        esac
    fi

    # Обёртка podman (пакет podman-docker) называется docker, но не понимает --context,
    # на котором держится вся работа с VM agentcell.
    if ! command -v docker >/dev/null 2>&1; then
        problem "Docker CLI is not installed." "Install it: brew install docker"
    else
        version="$(docker --version 2>/dev/null || true)"
        case "$version" in
            "Docker version"*) ;;
            *)
                problem "The 'docker' command is not Docker CLI: $(command -v docker) says '$version'." \
                    "agentcell needs Docker CLI: brew install docker" \
                    "If podman provides 'docker', put /opt/homebrew/bin first in PATH."
                ;;
        esac
    fi

    # Хранилище паролей Docker. После удаления Docker Desktop в ~/.docker/config.json часто
    # остаётся "credsStore": "desktop" без самой программы, и docker не может скачать образы.
    CREDS_STORE="$( { sed -n 's/.*"credsStore"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
        "$HOME/.docker/config.json" 2>/dev/null || true; } | head -n 1)"
    if [ -n "$CREDS_STORE" ] && ! command -v "docker-credential-$CREDS_STORE" >/dev/null 2>&1; then
        problem "~/.docker/config.json uses \"credsStore\": \"$CREDS_STORE\", but docker-credential-$CREDS_STORE is not installed." \
            "Docker will fail to download images. This line is often left over from Docker Desktop:" \
            "remove it from ~/.docker/config.json, or install the helper (for osxkeychain: brew install docker-credential-helper)."
    fi

    if [ -n "${DOCKER_HOST:-}" ]; then
        warn "DOCKER_HOST is set ($DOCKER_HOST). agentcell ignores it, but 'kind create cluster' would"
        echo "      use it instead of the agentcell VM. Unset it before creating kind clusters."
    fi

    # Ресурсы: VM по умолчанию берёт 6 ГиБ памяти; диск растёт по мере заполнения.
    memory="${CLI_VM_MEMORY:-$(config_get VM_MEMORY)}"
    memory="${memory:-$DEFAULT_VM_MEMORY}"
    total_gib=$(( $(sysctl -n hw.memsize) / 1024 / 1024 / 1024 ))
    case "$memory" in
        ''|*[!0-9]*) ;;
        *)
            if [ $((memory * 2)) -gt "$total_gib" ]; then
                warn "The agentcell VM will take $memory GiB of $total_gib GiB memory. Lower VM_MEMORY if the Mac gets slow."
            fi
            ;;
    esac
    free_gib="$(df -g "$HOME" | awk 'NR == 2 { print $4 }')"
    if [ "${free_gib:-0}" -lt 20 ]; then
        warn "Only ${free_gib:-0} GB free on the disk. The VM and the image need about 10-20 GB."
    fi

    # Другие VM и Docker на этом Маке agentcell не мешают (у него своя VM и свой
    # docker-контекст), но занимают память. Сообщаем для сведения.
    others="$( { colima list </dev/null 2>/dev/null || true; } | awk -v p="$VM_PROFILE" 'NR > 1 && $1 != p && $2 == "Running" { printf "Colima profile %s, ", $1 }')"
    if command -v podman >/dev/null 2>&1 \
        && podman machine list --format '{{.Running}}' </dev/null 2>/dev/null | grep -q true; then
        others="${others}podman machine, "
    fi
    if pgrep -q -f 'Docker.app/Contents/MacOS' 2>/dev/null; then
        others="${others}Docker Desktop, "
    fi
    if [ -n "$others" ]; then
        info "Also running on this Mac: ${others%, }. They do not conflict with agentcell, but use memory."
    fi
}

# --- Конфиг (только macOS) ---------------------------------------------------------------

# Что открыть в белом списке, если его включили при установке: реестры пакетов и GitHub. Имя
# открывает и свои поддомены (api.github.com, raw.githubusercontent.com).
WHITELIST_NAMES="registry.npmjs.org pypi.org files.pythonhosted.org github.com githubusercontent.com proxy.golang.org sum.golang.org"

# Пишет конфиг. Аргументы: память VM (ГиБ), режим сети (blacklist или whitelist), затем папки
# проектов.
write_config() {
    local memory="$1" net_mode="$2" dir name
    shift 2
    mkdir -p "$CONFIG_DIR"
    {
        cat <<'EOF'
# Конфиг agentcell. Формат: КЛЮЧ=значение, без пробелов вокруг "=" и без кавычек. Строки
# с # — комментарии. После изменения папок или ресурсов VM выполните: agentcell --vm-apply
# Сетевые настройки применяются сами при следующем запуске.

# Папки, в которых лежат ваши проекты. Только их (и хранилище agentcell) видит VM
# agentcell, и только внутри них можно запускать agentcell. По строке на папку.
# Нельзя: домашнюю папку и /, а также ~/.ssh, ~/.kube, ~/.aws, ~/.gnupg, ~/.docker,
# ~/.config, ~/Library и папки, которые их содержат (см. ALLOW_WIDE_DIR ниже).
EOF
        for dir in "$@"; do
            echo "PROJECT_DIR=$dir"
        done
        cat <<EOF

# Ресурсы VM: процессоры, память (ГиБ), диск (ГиБ, можно только увеличивать).
VM_CPU=4
VM_MEMORY=$memory
VM_DISK=60

# --- Сеть контейнеров (описание: docs/SECURITY.md) ------------------------------------------

# Сервисы, которые слушают localhost вашего Мака (локальные базы, dev-серверы, а также
# kubectl proxy, port-forward и ssh-туннели): none — закрыты, all — открыты все,
# или список портов через запятую, например 5432,8080.
HOST_ACCESS=none

# blacklist — открыто всё, кроме адресов из NET_DENY.
# whitelist — закрыто всё, кроме адресов Claude (встроены в agentcell), DNS и NET_ALLOW.
#             npm install, git clone и скачивание образов подами не работают без NET_ALLOW.
NET_MODE=$net_mode

# Куда контейнерам нельзя никогда (в обоих режимах): адреса и подсети IPv4 и IPv6 или
# DNS-имена (вместе с поддоменами), по строке на значение или через запятую. Запрет имени
# защищает только от случайностей: по IP-адресу или другому имени сервис остаётся доступен.
#NET_DENY=192.0.2.10
#NET_DENY=198.51.100.0/24
#NET_DENY=2001:db8::/32
#NET_DENY=prod.example.com

# Только для whitelist: что открыть дополнительно. Имя открывает свои адреса IPv4.
#NET_ALLOW=10.20.0.0/16
#NET_ALLOW=registry.npmjs.org
EOF
        if [ "$net_mode" = "whitelist" ]; then
            for name in $WHITELIST_NAMES; do
                echo "NET_ALLOW=$name"
            done
        fi
        cat <<'EOF'

# Только для whitelist: на какие DNS-имена отвечать контейнерам. strict — только на имена
# Claude, Docker Hub и NET_ALLOW (иначе данные можно вынести в самом DNS-запросе), open — на
# все. По умолчанию strict.
#NET_DNS=open

# --- АВАРИЙНЫЙ РЕЖИМ. НЕ ВКЛЮЧАЙТЕ ДЛЯ ОБЫЧНОЙ РАБОТЫ ----------------------------------------

# True разрешает домашнюю папку, / и папки с ключами и ОТКЛЮЧАЕТ ЗАЩИТУ. Агент сможет прочитать
# ваши ключи и kubeconfig, попасть с ними в ПРОД и изменить настройки самого agentcell.
# Сначала прочитайте раздел «Аварийный режим» в docs/SECURITY.md. После работы верните False.
ALLOW_WIDE_DIR=False
EOF
    } > "$CONFIG_FILE"
}

# Есть ли в конфиге хотя бы одна папка проектов. Конфиг без неё (например, незаполненный
# шаблон от v0.2.0–v0.2.1) считаем отсутствующим и создаём заново.
config_has_project_dir() {
    [ -f "$CONFIG_FILE" ] && grep -qE '^[[:space:]]*PROJECT_DIR=' "$CONFIG_FILE"
}

# Успех, если файл — команда agentcell v0.1.0: скрипт agentcell (строка с IMAGE есть во всех
# версиях), но без собственной VM (VM_PROFILE появился в v0.2.0).
is_v010_launcher() {
    [ -f "$1" ] \
        && grep -qF 'IMAGE="${AGENTCELL_IMAGE:-agentcell}"' "$1" \
        && ! grep -qF 'VM_PROFILE=' "$1"
}

# Успех, если установленная команда — agentcell старше v0.3.0 (в ней нет настройки HOST_ACCESS).
is_before_030_launcher() {
    [ -f "$1" ] \
        && grep -qF 'IMAGE="${AGENTCELL_IMAGE:-agentcell}"' "$1" \
        && ! grep -q '^HOST_ACCESS=' "$1"
}

# Что меняется в поведении при обновлении с v0.1.0 и v0.2.x. Новая установка ведёт себя так же.
print_changes_030() {
    echo ""
    warn "Behaviour changed in v0.3.0 (details: docs/QUICKSTART.md, section about updating):"
    if [ "$PLATFORM" = "macos" ]; then
        echo "      - Containers can no longer reach services on your Mac (localhost)."
        echo "        To allow them, set HOST_ACCESS=all or HOST_ACCESS=<ports> in $CONFIG_FILE"
        echo "      - BLOCK_HOST_ACCESS is not used any more (the installer comments it out)."
        echo "      - The kind plugin: AGENTCELL_KIND_ADMIN=1 needs ALLOW_ADMIN=True in its config."
    else
        echo "      - AGENTCELL_ALLOW_ANY_DIR is ignored: run agentcell from a project folder."
    fi
    echo "      - Folders that contain your keys (~/.ssh, ~/.kube, ...) are refused."
}

# Успех, если установленная команда — agentcell v0.3.x (HOST_ACCESS уже есть, DNS-имён ещё нет),
# а в конфиге есть NET_DENY: для такой установки меняется поведение IPv6.
is_03x_with_deny() {
    [ -f "$1" ] \
        && grep -q '^HOST_ACCESS=' "$1" \
        && ! grep -q '^CLAUDE_NAMES=' "$1" \
        && [ -f "$CONFIG_FILE" ] \
        && grep -qE '^[[:space:]]*NET_DENY=' "$CONFIG_FILE"
}

# Что меняется в поведении при обновлении с v0.3.x на v0.4.0, если задан NET_DENY.
print_changes_040() {
    echo ""
    warn "Behaviour changed in v0.4.0 (details: docs/QUICKSTART.md, section about updating):"
    echo "      - With NET_DENY in blacklist mode, IPv6 is no longer closed completely: only the"
    echo "        listed IPv6 addresses (and the NAT64, 6to4 and Teredo prefixes) are blocked."
    echo "        Add your IPv6 addresses to NET_DENY in $CONFIG_FILE"
}

# Успех, если установленная команда — agentcell старше v0.5.0 (без хранилищ проектов).
is_before_050_launcher() {
    [ -f "$1" ] \
        && grep -qF 'IMAGE="${AGENTCELL_IMAGE:-agentcell}"' "$1" \
        && ! grep -q '^PROJECTS_DIR=' "$1"
}

# Что меняется в поведении при обновлении на v0.5.0.
print_changes_050() {
    echo ""
    warn "Behaviour changed in v0.5.0 (details: docs/QUICKSTART.md, section about updating):"
    echo "      - Every project now has its own settings, memory and sessions."
    echo "        Sign in once for all projects: agentcell --login"
    echo "      - Old sessions and settings are kept in $STATE_DIR, but agentcell does not use them."
    if [ "$PLATFORM" = "macos" ] && grep -qE '^[[:space:]]*NET_MODE=whitelist' "$CONFIG_FILE" 2>/dev/null; then
        echo "      - NET_MODE=whitelist: containers can look up only the names of Claude and NET_ALLOW."
        echo "        To allow all DNS names as before, set NET_DNS=open in $CONFIG_FILE"
    fi
}

# Предупреждает о данных от версий до v0.5.0 (всё в папке хранилищ, кроме projects). Сами не
# удаляем: они нужны для возврата на прежнюю версию, и решать должен пользователь.
warn_old_data() {
    local size
    [ -d "$STATE_DIR" ] || return 0
    size="$(find "$STATE_DIR/" -mindepth 1 -maxdepth 1 ! -name projects ! -name .DS_Store \
        -exec du -sk {} + 2>/dev/null | awk '{ sum += $1 } END { if (NR) printf "%d", sum / 1024 + 1 }' || true)"
    [ -n "$size" ] || return 0
    echo ""
    warn "Data from versions before v0.5.0 is still in $STATE_DIR (about $size MB)."
    echo "      It holds old sessions and settings, maybe also an old Claude login."
    echo "      agentcell does not use it and does not delete it. When you no longer need it"
    echo "      (it is needed only to go back to an older version): agentcell --old-data-rm"
}

# Настройка BLOCK_HOST_ACCESS из v0.2.x больше не действует: комментируем её, чтобы
# agentcell не предупреждал о ней при каждом запуске. Остальные строки не меняются.
retire_block_host_access() {
    local tmp
    [ -f "$CONFIG_FILE" ] && grep -qE '^[[:space:]]*BLOCK_HOST_ACCESS=' "$CONFIG_FILE" || return 0
    tmp="$(mktemp)"
    awk '/^[[:space:]]*BLOCK_HOST_ACCESS=/ {
            print "# Не действует с v0.3.0, вместо неё HOST_ACCESS (docs/SECURITY.md)."
            print "#" $0
            next
        }
        { print }' "$CONFIG_FILE" > "$tmp"
    # cat, а не mv: у конфига остаются прежние права, а ссылка остаётся ссылкой.
    cat "$tmp" > "$CONFIG_FILE"
    rm -f "$tmp"
    info "Commented out BLOCK_HOST_ACCESS in $CONFIG_FILE (not used since v0.3.0)"
}

# Проверяет конфиг той же логикой, что и запуск agentcell. При ошибке печатает её.
config_is_valid() {
    "$LAUNCHER_SRC" --check-config >/dev/null
}

# Папок проектов в конфиге нет: создаём конфиг из флагов или вопросами в терминале.
create_config() {
    local dirs=() dir memory net_mode=blacklist

    if [ "${#CLI_PROJECT_DIRS[@]}" -gt 0 ]; then
        write_config "${CLI_VM_MEMORY:-$DEFAULT_VM_MEMORY}" "$net_mode" "${CLI_PROJECT_DIRS[@]}"
        config_is_valid || { rm -f "$CONFIG_FILE"; die "Fix --project-dir and run the script again."; }
        info "Created the config: $CONFIG_FILE"
        return
    fi

    if ! has_terminal; then
        die "No project folders yet, and there is no terminal to ask for them. Nothing was changed." \
            "Run the script in a terminal, or pass the folders: ./scripts/install.sh --project-dir <folder>"
    fi

    echo
    echo "Which folders hold your projects? The agentcell VM sees only these folders,"
    echo "and agentcell runs only inside them. One folder per line (~ works), empty line to finish."
    while true; do
        dirs=()
        while read -r -p "Project folder: " dir && [ -n "$dir" ]; do
            dirs+=("$dir")
        done
        [ "${#dirs[@]}" -gt 0 ] || die "No folders given. Nothing was changed."
        memory="${CLI_VM_MEMORY:-}"
        if [ -z "$memory" ]; then
            read -r -p "VM memory in GiB [$DEFAULT_VM_MEMORY]: " memory || true
        fi
        echo
        echo "By default the agent can reach the whole network, except services on this Mac (localhost)."
        echo "You can close it and leave open only Claude, GitHub and the npm, PyPI and Go registries."
        echo "Other sites and private servers will not work until you add them to NET_ALLOW."
        net_mode=blacklist
        if ask_yes_no "Close the network except Claude, GitHub and package registries?"; then
            net_mode=whitelist
        fi
        write_config "${memory:-$DEFAULT_VM_MEMORY}" "$net_mode" "${dirs[@]}"
        if config_is_valid; then
            info "Created the config: $CONFIG_FILE (change it later and run: agentcell --vm-apply)"
            return
        fi
        rm -f "$CONFIG_FILE"
        echo "Let's try again."
    done
}

# --- Образ от v0.1.0 в других docker-контекстах (только macOS) ----------------------
# v0.1.0 собирал образ в вашем текущем Docker (обычно Colima default). Ищем его только в
# контекстах с локальным сокетом, которые сейчас работают, и только наш: точка входа claude.
# Тот же поиск есть в scripts/uninstall.sh (find_image_contexts): держите их в синхроне.

remove_old_images() {
    local ctx host sock entry not_running=""
    for ctx in $(docker context ls --format '{{.Name}}' 2>/dev/null); do
        [ "$ctx" != "$DOCKER_CONTEXT_NAME" ] || continue
        host="$(docker context inspect "$ctx" --format '{{.Endpoints.docker.Host}}' 2>/dev/null || true)"
        case "$host" in
            unix://*) sock="${host#unix://}" ;;
            *) continue ;;
        esac
        if [ ! -S "$sock" ]; then
            not_running="$not_running $ctx"
            continue
        fi
        entry="$(docker --context "$ctx" image inspect "$IMAGE" --format '{{json .Config.Entrypoint}}' 2>/dev/null || true)"
        [ "$entry" = '["claude"]' ] || continue
        info "Found the old agentcell image (from v0.1.0) in Docker context '$ctx'. It is not used any more."
        if ask_yes_no "Remove it from '$ctx'?"; then
            docker --context "$ctx" rmi "$IMAGE" >/dev/null && info "Removed the old image from '$ctx'"
        else
            echo "      To remove it later: docker --context $ctx rmi $IMAGE"
        fi
    done
    if [ -n "$not_running" ]; then
        info "Docker contexts not running, not checked for the old image:$not_running"
    fi
}

# --- Разбор аргументов ---------------------------------------------------------------

WITH=""      # плагины, которые нужно поставить, через пробел
WITHOUT=""   # плагины, которые нужно убрать, через пробел
CHECK_ONLY=0
CLI_PROJECT_DIRS=()
CLI_VM_MEMORY=""
while [ $# -gt 0 ]; do
    case "$1" in
        --with)
            [ $# -ge 2 ] || die "--with needs a plugin name."
            WITH="$WITH $2"
            shift 2
            ;;
        --without)
            [ $# -ge 2 ] || die "--without needs a plugin name."
            WITHOUT="$WITHOUT $2"
            shift 2
            ;;
        --project-dir)
            [ $# -ge 2 ] || die "--project-dir needs a folder."
            CLI_PROJECT_DIRS+=("$2")
            shift 2
            ;;
        --vm-memory)
            [ $# -ge 2 ] || die "--vm-memory needs a number of GiB."
            CLI_VM_MEMORY="$2"
            shift 2
            ;;
        --check)
            CHECK_ONLY=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die "Unknown argument: $1" "Run ./scripts/install.sh --help"
            ;;
    esac
done

case "$CLI_VM_MEMORY" in
    ''|[1-9]|[1-9][0-9]) ;;
    *) die "--vm-memory must be a whole number of GiB, got '$CLI_VM_MEMORY'." ;;
esac

# --- Плагины: проверка до любых изменений ----------------------------------------------

for name in $WITH; do
    check_plugin_name "$name"
    [ -f "$PLUGINS_SRC/$name/plugin.sh" ] \
        || die "Unknown plugin '$name'." "Available plugins: $(ls "$PLUGINS_SRC" | tr '\n' ' ')"
    bash -n "$PLUGINS_SRC/$name/plugin.sh" || die "Plugin '$name' has a syntax error in plugin.sh."
    platforms="$(manifest_get "$PLUGINS_SRC/$name/plugin.conf" PLATFORMS)"
    if [ -n "$platforms" ]; then
        case " $platforms " in
            *" $PLATFORM "*) ;;
            *) die "Plugin '$name' supports only: $platforms. This system is: $PLATFORM." ;;
        esac
    fi
done
for name in $WITHOUT; do
    check_plugin_name "$name"
done

# Итоговый набор: установленные плагины без убираемых плюс новые.
FINAL=""
for name in $(installed_plugins); do
    case " $WITHOUT " in
        *" $name "*) continue ;;
    esac
    FINAL="$FINAL $name"
done
for name in $WITH; do
    case " $FINAL " in
        *" $name "*) ;;
        *) FINAL="$FINAL $name" ;;
    esac
done

# Несовместимые плагины вместе не ставятся (поле CONFLICTS манифеста).
for name in $FINAL; do
    for other in $(manifest_get "$(plugin_manifest "$name")" CONFLICTS); do
        case " $FINAL " in
            *" $other "*)
                die "Plugins '$name' and '$other' cannot be used together." \
                    "Choose one: ./scripts/install.sh --without $other"
                ;;
        esac
    done
done

# --- Окружение ----------------------------------------------------------------------------

check_environment
# Существующий конфиг проверяем сразу, чтобы установка не упала на середине.
if [ "$PROBLEMS" -eq 0 ] && [ "$PLATFORM" = "macos" ] && config_has_project_dir && ! config_is_valid; then
    problem "The config has an error (see above): $CONFIG_FILE"
fi
case " $FINAL " in
    *" kind "*)
        if [ "$PLATFORM" = "macos" ] && ! command -v kind >/dev/null 2>&1; then
            warn "kind is not installed. The kind plugin needs it to create clusters: brew install kind"
        fi
        ;;
esac
if [ "$PROBLEMS" -gt 0 ]; then
    die "Fix the problems above and run this script again. Nothing was changed."
fi
if [ "$CHECK_ONLY" = "1" ]; then
    info "The environment is ready for agentcell. Nothing was changed."
    exit 0
fi

# Что за установка перед нами: впервые или обновление (и с какой версии).
UPGRADE_FROM_010=0
UPGRADE_FROM_OLD=0
UPGRADE_FROM_03X_DENY=0
UPGRADE_FROM_BEFORE_050=0
# Прежняя команда могла стоять в другой папке (другой BIN_DIR): берём её из записи установщика
# или из PATH. Иначе обновление выглядело бы как первая установка.
INSTALLED="$BIN_DIR/agentcell"
if [ ! -f "$INSTALLED" ] && [ -f "$RECORD_FILE" ]; then
    INSTALLED="$(manifest_get "$RECORD_FILE" LAUNCHER)"
fi
if [ ! -f "$INSTALLED" ]; then
    INSTALLED="$(command -v agentcell 2>/dev/null || true)"
fi
if is_before_050_launcher "$INSTALLED"; then
    UPGRADE_FROM_BEFORE_050=1
fi
if is_before_030_launcher "$INSTALLED"; then
    UPGRADE_FROM_OLD=1
fi
if [ "$PLATFORM" = "macos" ] && is_03x_with_deny "$INSTALLED"; then
    UPGRADE_FROM_03X_DENY=1
fi
if [ "$PLATFORM" = "macos" ] && is_v010_launcher "$INSTALLED"; then
    UPGRADE_FROM_010=1
    info "Found agentcell v0.1.0: upgrading. Your config is kept."
elif [ -f "$INSTALLED" ]; then
    info "Updating agentcell. Your config and project data are kept."
fi

# --- Конфиг (только macOS) ------------------------------------------------------------------
# До изменения плагинов: если пользователь передумает на вопросах, ничего не будет изменено.

if [ "$PLATFORM" = "macos" ]; then
    if ! config_has_project_dir; then
        if [ -f "$CONFIG_FILE" ]; then
            info "The config has no project folders yet: $CONFIG_FILE"
        fi
        create_config
    elif [ "${#CLI_PROJECT_DIRS[@]}" -gt 0 ] || [ -n "$CLI_VM_MEMORY" ]; then
        warn "--project-dir and --vm-memory are used only when the config has no project folders yet."
        echo "      Edit $CONFIG_FILE instead and run: agentcell --vm-apply"
    fi
fi

# --- VM ------------------------------------------------------------------------------------

if [ "$PLATFORM" = "macos" ]; then
    DOCKER_CMD=(docker --context "$DOCKER_CONTEXT_NAME")
else
    DOCKER_CMD=(docker)
fi

# До v0.5.0 контейнер видел всю папку хранилища. Пока такая сессия работает, её агент видел бы
# и новые хранилища проектов, поэтому сначала её надо завершить. Проверка идёт до --vm-apply:
# он уже меняет сетевые правила. Если VM не работает, сессий нет.
if [ "$UPGRADE_FROM_BEFORE_050" = "1" ]; then
    vm_state=Running
    if [ "$PLATFORM" = "macos" ]; then
        vm_list="$(colima list </dev/null 2>/dev/null)" \
            || die "agentcell is NOT updated: could not ask Colima about the VM."
        vm_state="$(awk '$1 == "agentcell" { print $2 }' <<<"$vm_list")"
    fi
    if [ "$vm_state" = "Running" ]; then
        # По образу и по домашней папке агента: после пересборки образа старые сессии по его
        # имени уже не находятся.
        for filter in "ancestor=$IMAGE" "volume=/home/agent"; do
            running="$("${DOCKER_CMD[@]}" ps -q --filter "$filter")" \
                || die "agentcell is NOT updated: could not ask Docker about running sessions."
            [ -z "$running" ] || die "agentcell is NOT updated: agentcell sessions are running." \
                "Finish them and run ./scripts/install.sh again."
        done
    fi
fi

if [ "$PLATFORM" = "macos" ]; then
    # VM создаёт и проверяет сам скрипт запуска из репозитория: логика VM живёт в одном месте.
    # Это первый шаг, который может не получиться из-за работающих сессий, поэтому он идёт
    # раньше замены плагинов и команды: при неудаче остаётся прежняя установка целиком.
    "$LAUNCHER_SRC" --vm-apply \
        || die "agentcell is NOT updated." \
            "Fix the problem above (for example, finish running agentcell sessions)" \
            "and run ./scripts/install.sh again."
fi

# Папки projects у версий до v0.5.0 не было. Если она есть, её создал агент или она осталась
# после возврата на старую версию, когда агент мог в неё писать: доверять ей нельзя.
if [ "$UPGRADE_FROM_BEFORE_050" = "1" ] && { [ -e "$STATE_DIR/projects" ] || [ -L "$STATE_DIR/projects" ]; }; then
    aside="$STATE_DIR/projects.before-0.5.$(date +%Y%m%d%H%M%S)"
    mv "$STATE_DIR/projects" "$aside"
    warn "Moved $STATE_DIR/projects to $aside: an older version was installed, so the agent could change it."
fi

# --- Образ ------------------------------------------------------------------------------------

# Базовый образ (FROM в Dockerfile) скачиваем отдельно, до сборки, и с повторами. Сборка
# ждёт ответа реестра недолго и падает с DeadlineExceeded, если в это время macOS спрашивает
# пароль для docker-credential-osxkeychain (доступ docker к связке ключей) или сеть медленная;
# docker pull в таких случаях просто ждёт. Заодно так базовый образ всегда свежий.
BASE_IMAGE="$(awk '$1 == "FROM" { print $2; exit }' "$ROOT_DIR/Dockerfile")"
if [ "$PLATFORM" = "macos" ] && [ "$CREDS_STORE" = "osxkeychain" ]; then
    info "macOS may ask for your password so that docker-credential-osxkeychain can read the keychain."
    echo "      This is Docker, not agentcell. Choose 'Always Allow' so it does not ask again."
fi
info "Downloading the base image $BASE_IMAGE..."
attempt=1
until "${DOCKER_CMD[@]}" pull "$BASE_IMAGE"; do
    if [ "$attempt" -ge 3 ]; then
        die "Could not download $BASE_IMAGE after 3 attempts." \
            "Check the network and run this script again."
    fi
    warn "Download failed, retrying in 10 seconds (attempt $attempt of 3)..."
    attempt=$((attempt + 1))
    sleep 10
done

# --no-cache нужен, чтобы повторный запуск действительно обновлял Claude Code: иначе Docker
# возьмёт из кэша старый слой с npm install. --pull не нужен: базовый образ скачан выше.
# Dockerfile подаётся через stdin, чтобы docker не отправлял в сборку всю папку проекта.
BUILD_ARGS=(build --no-cache
    --build-arg "CLAUDE_CODE_VERSION=${CLAUDE_CODE_VERSION:-latest}")
# macOS: сборка идёт прямо в сети VM, мимо правил для контейнеров. Правила уже стоят
# (--vm-apply выше), и при NET_MODE=whitelist пакеты иначе не скачались бы. Агент в сборке не
# участвует. На Linux правил нет, поэтому там сеть сборки обычная.
if [ "$PLATFORM" = "macos" ]; then
    BUILD_ARGS+=(--network host)
fi
if [ -n "${KUBECTL_VERSION:-}" ]; then
    BUILD_ARGS+=(--build-arg "KUBECTL_VERSION=$KUBECTL_VERSION")
fi
# Что нужно образу для установленных плагинов (поле IMAGE_ARGS манифеста: КЛЮЧ=значение).
for name in $FINAL; do
    for arg in $(manifest_get "$(plugin_manifest "$name")" IMAGE_ARGS); do
        BUILD_ARGS+=(--build-arg "$arg")
    done
done

info "Plugins in the image: ${FINAL:-none}"
info "Building image '$IMAGE' (fresh install, no cache)..."
"${DOCKER_CMD[@]}" "${BUILD_ARGS[@]}" -t "$IMAGE" - < "$ROOT_DIR/Dockerfile"

# --- Плагины: установка и удаление -------------------------------------------------------
# После сборки образа и вместе с командой agentcell: плагины и команда должны быть одной версии.

for name in $WITHOUT; do
    if [ -d "$PLUGINS_DIR/$name" ]; then
        rm -rf "${PLUGINS_DIR:?}/$name"
        echo "OK: Plugin '$name' removed (its settings are removed too)"
    else
        warn "Plugin '$name' is not installed, nothing to remove"
    fi
done

for name in $FINAL; do
    if [ -f "$PLUGINS_SRC/$name/plugin.sh" ]; then
        mkdir -p "$PLUGINS_DIR/$name"
        install -m 644 "$PLUGINS_SRC/$name/plugin.sh" "$PLUGINS_DIR/$name/plugin.sh"
        install -m 644 "$PLUGINS_SRC/$name/plugin.conf" "$PLUGINS_DIR/$name/plugin.conf"
        # Настройки пользователя не перезаписываем: берём пример только при первой установке.
        if [ ! -f "$PLUGINS_DIR/$name/config" ] && [ -f "$PLUGINS_SRC/$name/config.example" ]; then
            install -m 644 "$PLUGINS_SRC/$name/config.example" "$PLUGINS_DIR/$name/config"
        fi
        echo "OK: Plugin '$name' installed: $(manifest_get "$PLUGINS_SRC/$name/plugin.conf" SUMMARY)"
    else
        warn "Plugin '$name' is not in this repository, left as it is"
    fi
done

# --- Команда agentcell ----------------------------------------------------------------------

mkdir -p "$BIN_DIR" "$CONFIG_DIR"
install -m 755 "$LAUNCHER_SRC" "$BIN_DIR/agentcell"
echo "OK: Launcher installed to $BIN_DIR/agentcell"
if [ "$PLATFORM" = "macos" ]; then
    retire_block_host_access
fi

# Запись для scripts/uninstall.sh: куда поставлены команда и хранилище (их можно
# переопределить переменными, и без записи удаление искало бы только пути по умолчанию).
cat > "$RECORD_FILE" <<EOF
# Что поставил scripts/install.sh. Читает scripts/uninstall.sh. Не редактируйте.
LAUNCHER=$BIN_DIR/agentcell
STATE=$STATE_DIR
IMAGE=$IMAGE
EOF

# Старый образ бывает только после v0.1.0: при других установках не ищем.
if [ "$PLATFORM" = "macos" ] && [ "$UPGRADE_FROM_010" = "1" ]; then
    remove_old_images
fi

if [ -f "$INSTALLED" ] && [ "$INSTALLED" != "$BIN_DIR/agentcell" ]; then
    warn "The previous agentcell command is still there: $INSTALLED"
    echo "      Delete it so that it is not started by mistake."
fi

case ":$PATH:" in
    *":$BIN_DIR:"*)
        # Другая команда agentcell раньше в PATH (например, старая копия в другой папке)
        # перехватила бы запуск.
        found="$(command -v agentcell 2>/dev/null || true)"
        if [ -n "$found" ] && [ "$found" != "$BIN_DIR/agentcell" ] && [ "$found" != "$INSTALLED" ]; then
            warn "Another agentcell comes first in PATH: $found"
            echo "      Remove it, or put $BIN_DIR before its folder in PATH."
        fi
        ;;
    *)
        warn "$BIN_DIR is not in PATH. Add it:"
        echo "      echo 'export PATH=\"$BIN_DIR:\$PATH\"' >> ~/.zshrc   (bash: ~/.bashrc)"
        ;;
esac

if [ "$UPGRADE_FROM_OLD" = "1" ]; then
    print_changes_030
fi
if [ "$UPGRADE_FROM_03X_DENY" = "1" ]; then
    print_changes_040
fi
if [ "$UPGRADE_FROM_BEFORE_050" = "1" ]; then
    print_changes_050
fi
warn_old_data

echo ""
if [ ! -s "$CONFIG_DIR/claude-token" ]; then
    echo "Sign in to Claude once for all projects: agentcell --login"
fi
echo "Done. cd into a project folder and run: agentcell"
for name in $FINAL; do
    echo "      plugin $name: see docs/plugins/$name.md"
done

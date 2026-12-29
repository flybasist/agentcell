#!/usr/bin/env bash
# Удаление agentcell любой версии.
#
# Удаляется только то, что поставил сам agentcell и что можно опознать наверняка:
#   - macOS: VM Colima с профилем agentcell (вместе с образом, кластерами kind внутри и диском
#     данных) и её docker-контекст colima-agentcell;
#   - команда agentcell — только если файл действительно скрипт agentcell;
#   - папка ~/.config/agentcell (конфиг, плагины, служебные файлы, хранилище);
#   - образ agentcell в docker-контекстах вне VM (на macOS — от v0.1.0, на Linux — текущий),
#     только если это наш образ (точка входа claude).
# Не трогается никогда: ваши папки проектов, пакеты Homebrew, строка PATH в ~/.zshrc,
# ~/.kube, другие профили
# Colima, кластеры kind вне VM agentcell, папка репозитория, хранилище вне ~/.config/agentcell
# (AGENTCELL_STATE). О них и о том, что не удалось проверить, скрипт только напоминает.
#
# Перед удалением скрипт показывает точный список и ждёт подтверждения.
#
# Использование:
#   ./scripts/uninstall.sh                  удалить всё, включая вход в аккаунт
#   ./scripts/uninstall.sh --keep-state     удалить всё, кроме хранилищ проектов и токена входа
#                                           (для переустановки: входить заново не придётся)
#   ./scripts/uninstall.sh --plugin kind    убрать только плагин kind (agentcell остаётся)
#   ./scripts/uninstall.sh --yes            не спрашивать подтверждения (для скриптов)
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_DIR="$HOME/.config/agentcell"
RECORD_FILE="$CONFIG_DIR/install-record"   # что и куда поставил scripts/install.sh
TOKEN_FILE="$CONFIG_DIR/claude-token"      # токен входа (agentcell --login)

# Должно совпадать с VM_PROFILE и DOCKER_CONTEXT_NAME в scripts/agentcell.
VM_PROFILE="agentcell"
DOCKER_CONTEXT_NAME="colima-agentcell"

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

usage() {
    cat <<'EOF'
Usage: ./scripts/uninstall.sh [options]

  (no options)        remove agentcell completely, including your Claude login
  --keep-state        keep the state folder and your Claude login for a reinstall, remove the rest
  --plugin <name>     remove only this plugin, keep agentcell (e.g. --plugin kind)
  --yes               do not ask for confirmation

Details: docs/UNINSTALL.md
EOF
}

# Значение из записи установщика. Записи нет (v0.1.0–v0.2.1) — пустая строка.
record_get() {
    [ -f "$RECORD_FILE" ] || return 0
    awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "$RECORD_FILE" 2>/dev/null || true
}

# Успех, если файл — скрипт agentcell (любой версии). Обе строки есть в каждой версии.
is_agentcell_launcher() {
    [ -f "$1" ] \
        && grep -qF 'IMAGE="${AGENTCELL_IMAGE:-agentcell}"' "$1" \
        && grep -qF 'CELL_WORKDIR=' "$1"
}

# Статус профиля Colima (Running, Stopped) или пустая строка, если профиля нет.
profile_state() {
    { colima list </dev/null 2>/dev/null || true; } | awk -v p="$1" '$1 == p { print $2 }'
}

if [ "$PLATFORM" = "macos" ]; then
    SESSIONS_HINT="Stop the VM, then no session can run: colima stop --profile $VM_PROFILE. Then run this script again."
else
    SESSIONS_HINT="Start Docker and run this script again."
fi

# Отказывает, если работают сессии agentcell или это не удалось узнать: иначе удалили бы VM вместе
# с работающей сессией. Ищем по образу и по домашней папке агента: после пересборки образа старые
# сессии по его имени уже не находятся. Аргументы — команда docker с нужным контекстом.
refuse_if_sessions_running() {
    local filter running
    for filter in "ancestor=$IMAGE" "volume=/home/agent"; do
        running="$("$@" ps -q --filter "$filter")" \
            || die "Could not ask Docker about running sessions. Nothing was deleted." \
                "$SESSIONS_HINT"
        [ -z "$running" ] || die "agentcell sessions are running. Finish them and run this script again."
    done
}

# Проверка сессий для текущей системы. Если VM не работает или Docker не установлен, сессий нет.
check_sessions() {
    local vm_list
    if [ "$PLATFORM" = "macos" ]; then
        command -v colima >/dev/null 2>&1 || return 0
        # Ошибку Colima нельзя принять за «VM нет»: VM осталась бы на диске без упоминания.
        vm_list="$(colima list </dev/null 2>/dev/null)" \
            || die "Could not ask Colima about the agentcell VM. Nothing was deleted." \
                "See what is wrong: colima list"
        [ "$(awk -v p="$VM_PROFILE" '$1 == p { print $2 }' <<<"$vm_list")" = "Running" ] || return 0
        refuse_if_sessions_running docker --context "$DOCKER_CONTEXT_NAME"
    elif command -v docker >/dev/null 2>&1; then
        refuse_if_sessions_running docker
    fi
}

# Подтверждение. С --yes не спрашиваем; если ввод не с клавиатуры и нет --yes — отказ.
confirm() {
    local answer=""
    [ "$ASSUME_YES" = "1" ] && return 0
    [ -t 0 ] || die "No terminal to ask for confirmation. Run with --yes to delete without asking."
    read -r -p "$1 [y/N] " answer || true
    case "$answer" in
        y|Y|yes|YES) return 0 ;;
    esac
    return 1
}

# Удаляет kubeconfig агента от плагина kind (они ведут в кластеры, которые больше не нужны).
# Они лежат в хранилище каждого проекта, а до v0.5.0 лежали в общем ($1). Если .kube — ссылка
# (агент мог её подменить), не идём по ней: иначе удалили бы файлы где-то на хосте.
remove_agent_kubeconfigs() {
    local dir
    [ ! -L "$1/projects" ] || return 0
    for dir in "$1" "$1"/projects/*; do
        [ ! -L "$dir" ] || [ "$dir" = "$1" ] || continue
        [ -d "$dir/.kube" ] && [ ! -L "$dir/.kube" ] || continue
        rm -f "$dir"/.kube/agentcell-*.config
    done
}

# Ищет наш образ в docker-контекстах с локальным сокетом. Печатает строки «found <контекст>»
# (образ есть, точка входа claude) и «skipped <контекст>» (контекст не работает, проверить
# нельзя). Контекст VM agentcell пропускаем: образ в ней удаляется вместе с VM.
# Тот же поиск есть в scripts/install.sh (remove_old_images): держите их в синхроне.
find_image_contexts() {
    local ctx host sock entry
    command -v docker >/dev/null 2>&1 || return 0
    for ctx in $(docker context ls --format '{{.Name}}' 2>/dev/null || true); do
        [ "$ctx" != "$DOCKER_CONTEXT_NAME" ] || continue
        host="$(docker context inspect "$ctx" --format '{{.Endpoints.docker.Host}}' 2>/dev/null || true)"
        case "$host" in
            unix://*) sock="${host#unix://}" ;;
            *) continue ;;
        esac
        if [ ! -S "$sock" ]; then
            echo "skipped $ctx"
            continue
        fi
        entry="$(docker --context "$ctx" image inspect "$IMAGE" --format '{{json .Config.Entrypoint}}' 2>/dev/null || true)"
        if [ "$entry" = '["claude"]' ]; then
            echo "found $ctx"
        fi
    done
}

# --- Разбор аргументов ---------------------------------------------------------------

MODE=full
PLUGIN=""
ASSUME_YES=0
while [ $# -gt 0 ]; do
    case "$1" in
        --keep-state) MODE=keep-state; shift ;;
        --plugin)
            [ $# -ge 2 ] || die "--plugin needs a plugin name."
            MODE=plugin
            PLUGIN="$2"
            shift 2
            ;;
        --yes) ASSUME_YES=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "Unknown argument: $1" "Run ./scripts/uninstall.sh --help" ;;
    esac
done

if [ "$(id -u)" -eq 0 ]; then
    die "Do not run this script as root or with sudo: agentcell lives in your home folder."
fi

IMAGE="$(record_get IMAGE)"
IMAGE="${IMAGE:-${AGENTCELL_IMAGE:-agentcell}}"
STATE_DIR="$(record_get STATE)"
STATE_DIR="${STATE_DIR:-${AGENTCELL_STATE:-$CONFIG_DIR/state}}"

# --- Только плагин ---------------------------------------------------------------------

if [ "$MODE" = "plugin" ]; then
    case "$PLUGIN" in
        ''|*[!a-z0-9]*) die "Bad plugin name '$PLUGIN'." ;;
    esac
    [ -d "$CONFIG_DIR/plugins/$PLUGIN" ] || { info "Plugin '$PLUGIN' is not installed. Nothing to do."; exit 0; }

    echo "Will remove plugin '$PLUGIN':"
    echo "  - its files and settings: $CONFIG_DIR/plugins/$PLUGIN"
    echo "  - the image is rebuilt without the plugin's tools (./scripts/install.sh --without $PLUGIN)"
    if [ "$PLUGIN" = "kind" ]; then
        echo "  - the agent's kubeconfig files: agentcell-*.config in $STATE_DIR"
        if [ "$PLATFORM" = "macos" ] && [ "$(profile_state "$VM_PROFILE")" = "Running" ]; then
            clusters="$( { docker --context "$DOCKER_CONTEXT_NAME" ps -a --filter label=io.x-k8s.kind.cluster \
                --format '{{.Label "io.x-k8s.kind.cluster"}}' 2>/dev/null || true; } | sort -u | tr '\n' ' ')"
            if [ -n "$clusters" ]; then
                echo "Kept: your kind clusters in the agentcell VM (${clusters% }): you created them. To delete one:"
                echo "  DOCKER_CONTEXT=$DOCKER_CONTEXT_NAME kind delete cluster --name <cluster>"
            fi
        fi
    fi
    confirm "Remove plugin '$PLUGIN'?" || { info "Nothing was changed."; exit 0; }

    "$ROOT_DIR/scripts/install.sh" --without "$PLUGIN"
    if [ "$PLUGIN" = "kind" ]; then
        remove_agent_kubeconfigs "$STATE_DIR"
    fi
    info "Plugin '$PLUGIN' is removed."
    exit 0
fi

# --- Что найдено ----------------------------------------------------------------------

DELETE_VM=0
DELETE_CONTEXT=0
LEFTOVER_VM_DIRS=""   # папки VM без команды colima: удалить сами их не можем
LAUNCHERS=()
NOT_OURS=()
IMAGE_CONTEXTS=""
SKIPPED_CONTEXTS=""
STATE_OUTSIDE=""      # хранилище вне ~/.config/agentcell: не удаляем

# Идёт первой: заодно убеждается, что Colima отвечает и поиску VM ниже можно верить.
check_sessions

if [ "$PLATFORM" = "macos" ]; then
    if command -v colima >/dev/null 2>&1; then
        vm_state="$(profile_state "$VM_PROFILE")"
        if [ -n "$vm_state" ]; then
            DELETE_VM=1
        elif command -v docker >/dev/null 2>&1 && docker context inspect "$DOCKER_CONTEXT_NAME" >/dev/null 2>&1; then
            DELETE_CONTEXT=1   # профиль удалили руками, а контекст остался
        fi
    elif [ -d "$HOME/.colima/$VM_PROFILE" ]; then
        LEFTOVER_VM_DIRS="$HOME/.colima/$VM_PROFILE"
    fi
fi

# Команда agentcell: из записи установщика, из BIN_DIR, первая в PATH и место по умолчанию.
for file in "$(record_get LAUNCHER)" "${BIN_DIR:+$BIN_DIR/agentcell}" \
    "$(command -v agentcell 2>/dev/null || true)" "$HOME/bin/agentcell"; do
    [ -n "$file" ] && [ -e "$file" ] || continue
    case " ${LAUNCHERS[*]:-} ${NOT_OURS[*]:-} " in
        *" $file "*) continue ;;
    esac
    if is_agentcell_launcher "$file"; then
        LAUNCHERS+=("$file")
    else
        NOT_OURS+=("$file")
    fi
done

while read -r kind ctx; do
    case "$kind" in
        found) IMAGE_CONTEXTS="$IMAGE_CONTEXTS $ctx" ;;
        skipped) SKIPPED_CONTEXTS="$SKIPPED_CONTEXTS $ctx" ;;
    esac
done < <(find_image_contexts)

case "$STATE_DIR" in
    "$CONFIG_DIR"/*) ;;
    *)
        if [ -d "$STATE_DIR" ]; then
            STATE_OUTSIDE="$STATE_DIR"
        fi
        ;;
esac

# --- Список и подтверждение -------------------------------------------------------------

if [ "$PLATFORM" = "macos" ]; then
    IMAGE_TEXT="old agentcell image (from v0.1.0)"
else
    IMAGE_TEXT="agentcell image"
fi

FOUND=0
echo "Will delete:"
if [ "$DELETE_VM" = "1" ]; then
    echo "  - Colima VM '$VM_PROFILE' with everything inside: the agentcell image, kind clusters, the data disk"
    FOUND=1
fi
if [ "$DELETE_CONTEXT" = "1" ]; then
    echo "  - leftover docker context '$DOCKER_CONTEXT_NAME'"
    FOUND=1
fi
for file in "${LAUNCHERS[@]:-}"; do
    [ -n "$file" ] || continue
    echo "  - command: $file"
    FOUND=1
done
if [ -d "$CONFIG_DIR" ]; then
    if [ "$MODE" = "full" ]; then
        echo "  - $CONFIG_DIR: config, plugins, service files, your Claude login and the data of all projects (sessions, settings)"
    else
        echo "  - $CONFIG_DIR except the state folder and your Claude login: config (project folders), plugins and their settings, service files"
    fi
    FOUND=1
fi
for ctx in $IMAGE_CONTEXTS; do
    echo "  - $IMAGE_TEXT in docker context '$ctx'"
    FOUND=1
done
if [ "$FOUND" = "0" ]; then
    echo "  nothing: no agentcell installation was found."
fi

echo
echo "Kept (not installed by agentcell, or not certain):"
echo "  - your project folders and everything in them"
if [ "$PLATFORM" = "macos" ]; then
    echo "  - Homebrew packages (colima, docker, kind), the PATH line in ~/.zshrc, ~/.kube,"
    echo "    other Colima profiles, kind clusters outside the agentcell VM, this repository"
else
    echo "  - the docker package, the PATH line in ~/.bashrc or ~/.zshrc, this repository"
    # Базовый образ скачивает install.sh, но им могут пользоваться и другие проекты.
    # На macOS он лежит в VM agentcell и удаляется вместе с ней.
    base_image="$(awk '$1 == "FROM" { print $2; exit }' "$ROOT_DIR/Dockerfile" 2>/dev/null || true)"
    if [ -n "$base_image" ]; then
        echo "  - the base image $base_image (other projects may use it). If not: docker rmi $base_image"
    fi
fi
for file in "${NOT_OURS[@]:-}"; do
    [ -n "$file" ] || continue
    echo "  - $file: it is not an agentcell script"
done
if [ -n "$STATE_OUTSIDE" ]; then
    if [ "$MODE" = "full" ]; then
        echo "  - state folder outside $CONFIG_DIR: $STATE_OUTSIDE (delete it yourself if you do not need it)"
    else
        echo "  - state folder: $STATE_OUTSIDE"
    fi
fi
for ctx in $SKIPPED_CONTEXTS; do
    echo "  - docker context '$ctx' is not running, not checked for an agentcell image."
    echo "    Later, when it runs: docker --context $ctx rmi $IMAGE"
done
if [ -n "$LEFTOVER_VM_DIRS" ]; then
    echo "  - files of the agentcell VM ($LEFTOVER_VM_DIRS and the VM disk under ~/.colima/_lima),"
    echo "    colima is not installed to delete them: brew install colima, then run this script again"
fi
echo

[ "$FOUND" = "1" ] || exit 0
confirm "Delete the items listed above?" || { info "Nothing was changed."; exit 0; }
# Пока вопрос ждал ответа, сессию могли запустить в другом окне.
check_sessions
HAD_TOKEN=0
[ ! -s "$TOKEN_FILE" ] || HAD_TOKEN=1

# --- Удаление ------------------------------------------------------------------------------

if [ "$DELETE_VM" = "1" ]; then
    info "Deleting the agentcell VM..."
    # --data (удалить и диск данных) появился в Colima 0.9; на более старой пробуем без него.
    colima delete --profile "$VM_PROFILE" --data --force </dev/null >/dev/null 2>&1 \
        || colima delete --profile "$VM_PROFILE" --force </dev/null >/dev/null 2>&1 \
        || die "Failed to delete the Colima profile '$VM_PROFILE'. Try: colima delete --profile $VM_PROFILE"
    # Обычно Colima удаляет контекст сама; если нет — убираем.
    if docker context inspect "$DOCKER_CONTEXT_NAME" >/dev/null 2>&1; then
        DELETE_CONTEXT=1
    fi
fi
if [ "$DELETE_CONTEXT" = "1" ]; then
    docker context rm "$DOCKER_CONTEXT_NAME" >/dev/null 2>&1 \
        || warn "Could not remove docker context '$DOCKER_CONTEXT_NAME' (is it the current one?). Run: docker context use default && docker context rm $DOCKER_CONTEXT_NAME"
fi

for file in "${LAUNCHERS[@]:-}"; do
    [ -n "$file" ] || continue
    rm -f "$file"
done

if [ -d "$CONFIG_DIR" ]; then
    if [ "$MODE" = "full" ]; then
        # Папки без права записи (так хранит модули Go) иначе не удалить.
        chmod -R u+rwX "$CONFIG_DIR" 2>/dev/null || true
        rm -rf "${CONFIG_DIR:?}"
    else
        # Всё, кроме токена входа и хранилища: пропускаем папку, которая им является или его
        # содержит.
        for entry in "$CONFIG_DIR"/* "$CONFIG_DIR"/.[!.]*; do
            [ -e "$entry" ] || [ -L "$entry" ] || continue
            [ "$entry" != "$TOKEN_FILE" ] || continue
            case "$STATE_DIR/" in
                "$entry"/*) continue ;;
            esac
            rm -rf "$entry"
        done
    fi
fi
if [ "$MODE" != "full" ] || [ -n "$STATE_OUTSIDE" ]; then
    remove_agent_kubeconfigs "$STATE_DIR"
fi

for ctx in $IMAGE_CONTEXTS; do
    if docker --context "$ctx" rmi "$IMAGE" >/dev/null 2>&1; then
        info "Removed the agentcell image from '$ctx'"
    else
        warn "Could not remove the agentcell image from '$ctx'. Run: docker --context $ctx rmi $IMAGE"
    fi
done

echo
if [ "$MODE" = "keep-state" ]; then
    info "agentcell is removed, your login and project data are kept. To install again: ./scripts/install.sh"
else
    info "agentcell is removed."
    if [ "$HAD_TOKEN" = "1" ]; then
        echo "      Your Claude token is deleted from this computer but stays valid until it expires."
        echo "      To revoke it: https://claude.ai/settings/claude-code"
    fi
fi

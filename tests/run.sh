#!/usr/bin/env bash
# Тесты agentcell без Docker и VM: проверяют синтаксис скриптов и отдельные функции.
# Ничего не меняют на компьютере: всё происходит во временной папке.
# Запуск: ./tests/run.sh
# Поведение контейнера и сети в VM эти тесты не проверяют: это делается руками на macOS.
#
# Переменные вроде NET_MODE читают функции из scripts/agentcell; shellcheck этого не видит.
# shellcheck disable=SC2034
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
TMP_DIR="$(cd "$TMP_DIR" && pwd -P)"   # на macOS временная папка лежит за ссылкой
trap 'rm -rf "$TMP_DIR"' EXIT

PASSED=0
FAILED=0

# Сравнивает ожидаемое и полученное. Аргументы: название, ожидаемое, полученное.
check() {
    if [ "$2" = "$3" ]; then
        PASSED=$((PASSED + 1))
    else
        FAILED=$((FAILED + 1))
        printf 'FAIL: %s\n  expected: %s\n  got:      %s\n' "$1" "$2" "$3"
    fi
}

# Печатает yes, если команда успешна, иначе no.
yes_no() {
    if "$@" >/dev/null 2>&1; then echo yes; else echo no; fi
}

# --- Синтаксис -------------------------------------------------------------------------

for file in "$ROOT_DIR"/scripts/* "$ROOT_DIR"/plugins/*/plugin.sh "$ROOT_DIR"/tests/run.sh; do
    check "syntax of ${file#"$ROOT_DIR"/}" yes "$(yes_no bash -n "$file")"
done

# Программа shellcheck есть не везде, поэтому без неё тесты просто короче.
#   SC2088 — тильда в кавычках: мы сравниваем с ней текст из конфига, раскрывать её не нужно.
#   SC2337 — grep -q в конвейере: ответ colima version короткий, гонки там не бывает.
if command -v shellcheck >/dev/null 2>&1; then
    check "shellcheck" yes "$(yes_no shellcheck -S warning -s bash -e SC2088,SC2337 \
        "$ROOT_DIR"/scripts/* "$ROOT_DIR"/plugins/*/plugin.sh "$ROOT_DIR"/tests/run.sh)"
else
    echo "SKIP: shellcheck is not installed"
fi

# --- Подготовка ------------------------------------------------------------------------
# Из scripts/agentcell берётся только часть с функциями: всё ниже заголовка «Проверки перед
# запуском» уже выполняет команду.

HOME="$TMP_DIR/home"
mkdir -p "$HOME/.config/agentcell" "$TMP_DIR/src"
unset AGENTCELL_STATE AGENTCELL_IMAGE CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY
sed '/^# --- Проверки перед запуском/,$d' "$ROOT_DIR/scripts/agentcell" > "$TMP_DIR/functions.sh"
# shellcheck disable=SC1091
. "$TMP_DIR/functions.sh"
HOME_DIR="$HOME"
STATE_REAL="$STATE_DIR"
mkdir -p "$STATE_DIR"

# Проверяет конфиг из одной-двух строк так, как это делает запуск на macOS. Печатает вывод
# load_config; в конце — «ok», если конфиг принят.
try_config() {
    (
        OS=Darwin
        { echo "PROJECT_DIR=$TMP_DIR/src"; printf '%s\n' "$@"; } > "$CONFIG_FILE"
        load_config
        echo ok
    ) 2>&1 || true
}

# --- Хранилища проектов ------------------------------------------------------------------

id="$(project_id "$TMP_DIR/src")"
check "project id is accepted" yes "$(yes_no is_project_id "$id")"
check "project id is stable" "$id" "$(project_id "$TMP_DIR/src")"
check "same name, other path" no "$(yes_no [ "$id" = "$(project_id "$TMP_DIR/other/src")" ])"
check "id of a name with spaces and dots" yes "$(yes_no is_project_id "$(project_id "/tmp/.my app..")")"
check "id does not depend on the language" "$(LC_ALL=C project_id "/tmp/проект")" \
    "$(LC_ALL=en_US.UTF-8 project_id "/tmp/проект")"
check "id of a cyrillic name" yes "$(yes_no is_project_id "$(project_id "/tmp/проект")")"
for bad in "" ".." "../../etc" "name" "a/b-0123456789ab" "a-0123456789ab/.." "a-0123456789AB"; do
    check "bad project id '$bad'" no "$(yes_no is_project_id "$bad")"
done

CURRENT_DIR="$TMP_DIR/src"
prepare_project_state 2>/dev/null
check "state folder" "$STATE_DIR/projects/$id" "$PROJECT_STATE"
check "path file" "$CURRENT_DIR" "$(cat "$PROJECT_STATE.path")"
check "no login: welcome screen is not skipped" no "$(yes_no [ -e "$PROJECT_STATE/.claude.json" ])"
check "--projects" "$id  $CURRENT_DIR" "$(cmd_projects)"

# --- Вход --------------------------------------------------------------------------------

# Печатает аргументы docker, которые добавил бы запуск, и токен, который он передал бы.
login_args() {
    (
        DOCKER_ARGS=(run)
        add_login_args
        echo "${DOCKER_ARGS[*]} ${CLAUDE_CODE_OAUTH_TOKEN:-}"
    )
}
check "no token" "run " "$(login_args)"
echo "shared-token" > "$TOKEN_FILE"
check "shared token" "run -e CLAUDE_CODE_OAUTH_TOKEN shared-token" "$(login_args)"
check "token from the environment wins" "run -e CLAUDE_CODE_OAUTH_TOKEN mine" "$(CLAUDE_CODE_OAUTH_TOKEN=mine login_args)"
mkdir -p "$PROJECT_STATE/.claude"
echo '{"mcpOAuth":{}}' > "$PROJECT_STATE/.claude/.credentials.json"
check "a login to an MCP server is not a Claude login" "run -e CLAUDE_CODE_OAUTH_TOKEN shared-token" "$(login_args)"
echo '{"claudeAiOauth":{}}' > "$PROJECT_STATE/.claude/.credentials.json"
check "own login of the project wins" "run " "$(login_args)"
rm "$PROJECT_STATE/.claude/.credentials.json"
check "API key: the token is not passed" "run -e ANTHROPIC_API_KEY " "$(ANTHROPIC_API_KEY=key login_args)"

prepare_project_state
check "shared login: welcome screen is skipped" '{"hasCompletedOnboarding": true}' "$(cat "$PROJECT_STATE/.claude.json")"
echo '{"numStartups": 1}' > "$PROJECT_STATE/.claude.json"
prepare_project_state
check "login after the first run" '{"hasCompletedOnboarding": true}' "$(cat "$PROJECT_STATE/.claude.json")"
# Агент мог подложить ссылку вместо файла или папки: идти по ней нельзя.
rm "$PROJECT_STATE/.claude.json"
ln -s "$TMP_DIR/outside" "$PROJECT_STATE/.claude.json"
prepare_project_state
check "a planted link is not followed" no "$(yes_no [ -e "$TMP_DIR/outside" ])"
mv "$STATE_DIR/projects" "$TMP_DIR/elsewhere"
ln -s "$TMP_DIR/elsewhere" "$STATE_DIR/projects"
check "a planted link to a folder is refused" no "$(yes_no eval '(prepare_project_state)')"
rm "$STATE_DIR/projects"
mv "$TMP_DIR/elsewhere" "$STATE_DIR/projects"

# На диске, где регистр букв не важен (обычно macOS), у папки всё равно одно хранилище.
if [ -d "$TMP_DIR/SRC" ]; then
    check "letter case in the path" "$TMP_DIR/src" "$(real_dir "$TMP_DIR/SRC")"
fi
check "a folder with agentcell data is too wide" yes "$(yes_no [ -n "$(wide_reason "$STATE_DIR/projects")" ])"

# --- Конфиг ------------------------------------------------------------------------------

check "minimal config" ok "$(try_config)"
check "whitelist" ok "$(try_config NET_MODE=whitelist NET_ALLOW=github.com,10.0.0.0/8)"
check "bad NET_MODE" yes "$(yes_no grep -q 'NET_MODE must be' <<<"$(try_config NET_MODE=closed)")"
check "bad NET_DNS" yes "$(yes_no grep -q 'NET_DNS must be' <<<"$(try_config NET_DNS=off)")"
check "unknown setting" yes "$(yes_no grep -q 'Unknown setting' <<<"$(try_config NO_SUCH_KEY=1)")"
check "bad address" yes "$(yes_no grep -q 'bad IPv4' <<<"$(try_config NET_DENY=10.0.0.300)")"
check "Claude cannot be denied" yes "$(yes_no grep -q 'would block Claude' <<<"$(try_config NET_DENY=anthropic.com)")"
only_addresses="NET_ALLOW has only addresses"
check "warning: only addresses" yes \
    "$(yes_no grep -q "$only_addresses" <<<"$(try_config NET_MODE=whitelist NET_ALLOW=10.0.0.5)")"
check "no warning when NET_DNS is set" no \
    "$(yes_no grep -q "$only_addresses" <<<"$(try_config NET_MODE=whitelist NET_ALLOW=10.0.0.5 NET_DNS=strict)")"
check "no warning when names are listed" no \
    "$(yes_no grep -q "$only_addresses" <<<"$(try_config NET_MODE=whitelist NET_ALLOW=10.0.0.5,db.example.com)")"

# --- DNS ---------------------------------------------------------------------------------

# Печатает настройки отдельного DNS-сервера. Аргументы: разрешённые имена, запрещённые имена.
dns_for() {
    (
        NET_MODE=whitelist
        NET_ALLOW_NAMES="$1"
        NET_DENY_NAMES="$2"
        strict_dns_conf 192.0.2.1
    )
}
has_line() {
    yes_no grep -qxF -- "$2" <<<"$1"
}
conf="$(dns_for "github.com" "gist.github.com")"
check "strict DNS: everything else is unknown" yes "$(has_line "$conf" 'address=/#/')"
check "strict DNS: Claude" yes "$(has_line "$conf" 'server=/anthropic.com/192.0.2.1')"
check "strict DNS: allowed name" yes "$(has_line "$conf" 'server=/github.com/192.0.2.1')"
check "strict DNS: denied subdomain" yes "$(has_line "$conf" 'local=/gist.github.com/')"
conf="$(dns_for "api.github.com" "github.com")"
conf_hub="$(dns_for "" "docker.io")"
check "strict DNS: deny wins over Docker Hub" no "$(has_line "$conf_hub" 'server=/docker.io/192.0.2.1')"
check "strict DNS: deny wins over allow" no "$(has_line "$conf" 'server=/api.github.com/192.0.2.1')"

# Скрипты, которые выполняет sh в VM, — для всех режимов сети.
for mode in "blacklist strict" "whitelist strict" "whitelist open"; do
    for names in "" "example.com"; do
        script="$(
            read -r NET_MODE NET_DNS <<<"$mode"
            NET_ALLOW_NAMES="$names"
            NET_DENY_NAMES="$names"
            net_vm_script
        )"
        check "VM script: $mode, names '$names'" yes "$(yes_no sh -n <<<"$script")"
    done
done

# --- Файлы проекта -------------------------------------------------------------------------

mkdir -p "$CURRENT_DIR/.vscode"
before="$(watched_snapshot)"
check "no changes, no report" "" "$(watched_report "$before" 2>&1)"
echo "{}" > "$CURRENT_DIR/.vscode/tasks.json"
echo "[tools]" > "$CURRENT_DIR/mise.toml"
report="$(watched_report "$before" 2>&1)"
check "report: editor tasks" yes "$(yes_no grep -qF .vscode/tasks.json <<<"$report")"
check "report: mise" yes "$(yes_no grep -qF mise.toml <<<"$report")"

# Настоящего доступа здесь нет: значения выдуманы.
kubeconfig() {
    printf 'apiVersion: v1\nkind: Config\nusers:\n- name: me\n  user:\n    token: %s\n' "$1"
}
mkdir -p "$CURRENT_DIR/deploy" "$CURRENT_DIR/node_modules"
kubeconfig '{{ .Values.token }}' > "$CURRENT_DIR/deploy/template.yaml"
kubeconfig 'example-example-example-example' > "$CURRENT_DIR/node_modules/skipped.yaml"
check "no real kubeconfig" "" "$(warn_kubeconfigs 2>&1)"
kubeconfig 'example-example-example-example' > "$CURRENT_DIR/deploy/my cluster.yaml"
printf 'kind: Config\nusers:\n- name: me\n  user:\n    password: example\n' > "$CURRENT_DIR/deploy/password.yaml"
check "kubeconfig with a password is found" yes "$(yes_no grep -qF 'deploy/password.yaml' <<<"$(warn_kubeconfigs 2>&1)")"
check "kubeconfig is found" yes "$(yes_no grep -qF 'deploy/my cluster.yaml' <<<"$(warn_kubeconfigs 2>&1)")"

# --- Аварийный режим ---------------------------------------------------------------------

refused="$(try_config "PROJECT_DIR=$HOME")"
check "home folder is refused" yes "$(yes_no grep -q 'is too wide' <<<"$refused")"
check "refusal does not advertise the bypass" no "$(yes_no grep -q ALLOW_WIDE_DIR <<<"$refused")"
check "a parent of the home folder is refused" yes \
    "$(yes_no grep -q 'is too wide' <<<"$(try_config "PROJECT_DIR=$TMP_DIR")")"
check "home folder in emergency mode" ok "$(try_config "PROJECT_DIR=$HOME" ALLOW_WIDE_DIR=True)"
# Папка проекта без git — обычный случай: ни отказа, ни предупреждения.
check "a plain folder is not wide" "" "$(check_wide_dir Folder "$TMP_DIR/src" 2>&1; emergency_confirm 2>&1)"
# Печатает yes, если запуск из домашней папки в аварийном режиме прошёл дальше подтверждения.
start_in_home() { (ALLOW_WIDE_DIR=1; check_wide_dir Folder "$HOME"; emergency_confirm; echo started) 2>&1; }
check "emergency mode shows the warning" yes "$(yes_no grep -q 'EMERGENCY MODE' <<<"$(start_in_home <<<"$EMERGENCY_PHRASE")")"
check "emergency mode needs a terminal" no "$(yes_no grep -qx started <<<"$(start_in_home <<<"$EMERGENCY_PHRASE")")"

# --- Итог ----------------------------------------------------------------------------------

echo "Passed: $PASSED, failed: $FAILED"
[ "$FAILED" -eq 0 ]

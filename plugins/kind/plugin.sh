# Плагин kind для agentcell: агент получает доступ к одному локальному kind-кластеру,
# который работает в VM agentcell. Только macOS. Описание: docs/plugins/kind.md,
# общие правила плагинов: docs/PLUGINS.md.
#
# Этот файл не запускают сам: его загружает scripts/agentcell (source). Поэтому здесь можно
# пользоваться функциями и переменными ядра (die, info, warn, dkr, PROJECT_STATE и т.д.).
#
# Плагин включается переменной окружения; без неё он ничего не делает:
#   AGENTCELL_KIND_CLUSTER=<имя>   подключить агента к кластеру с этим именем
#   AGENTCELL_KIND_ADMIN=1         дать агенту cluster-admin (опасно, нужен ALLOW_ADMIN=True)
# Настройки лежат в ~/.config/agentcell/plugins/kind/config (см. config.example).

KIND_NAMESPACE="agent"   # namespace, в котором агент — администратор
KIND_SA="agentcell"      # ServiceAccount агента
KIND_TOKEN_TTL=8h        # срок токена агента (настройка плагина)
ALLOW_ADMIN=False        # True разрешает AGENTCELL_KIND_ADMIN=1 (настройка плагина)

# --- Точки входа плагина (вызывает ядро) -------------------------------------------

# Проверка перед запуском контейнера. Ничего не меняет в кластере.
kind_check() {
    if [ -z "${AGENTCELL_KIND_CLUSTER:-}" ]; then
        if [ "${AGENTCELL_KIND_ADMIN:-0}" = "1" ]; then
            warn "AGENTCELL_KIND_ADMIN is ignored without AGENTCELL_KIND_CLUSTER."
        fi
        return 0
    fi
    KIND_CLUSTER="$AGENTCELL_KIND_CLUSTER"
    KIND_NODE="$KIND_CLUSTER-control-plane"
    KIND_KUBECONFIG_NAME="agentcell-$KIND_CLUSTER.config"
    plugin_read_config kind KIND_TOKEN_TTL ALLOW_ADMIN
    kind_check_ttl "$KIND_TOKEN_TTL"
    if [ "${AGENTCELL_KIND_ADMIN:-0}" = "1" ]; then
        kind_check_admin_allowed
    fi
    kind_check_image
    kind_check_cluster
}

# Подготовка: права агента в кластере, токен, kubeconfig, сеть и переменная для контейнера.
kind_prepare() {
    [ -n "${AGENTCELL_KIND_CLUSTER:-}" ] || return 0
    kind_wait_ready
    kind_apply_rbac
    kind_apply_admin_mode
    kind_write_kubeconfig
    # Контейнер — в сети нод кластера; kubectl внутри берёт kubeconfig этого кластера.
    plugin_add_network "$KIND_NETWORK"
    plugin_add_env "KUBECONFIG=$CELL_HOME/.kube/$KIND_KUBECONFIG_NAME"
}

# Строки для agentcell --vm-status.
kind_status() {
    plugin_read_config kind KIND_TOKEN_TTL ALLOW_ADMIN
    echo "Plugin kind: installed (agent token lifetime: $KIND_TOKEN_TTL, admin mode allowed: $ALLOW_ADMIN)"
    echo "  use: AGENTCELL_KIND_CLUSTER=<cluster> agentcell"
    if [ "$(profile_state "$VM_PROFILE")" = "Running" ]; then
        echo "  kind nodes:"
        dkr ps --filter "label=io.x-k8s.kind.cluster" \
            --format '    {{.Label "io.x-k8s.kind.cluster"}}  {{.Names}}  {{.Status}}'
    fi
}

# --- Проверки -----------------------------------------------------------------------

# Срок токена: число и буква h (часы) или m (минуты), например 8h или 90m.
kind_check_ttl() {
    local number=""
    case "$1" in
        *h|*m) number="${1%?}" ;;
    esac
    case "$number" in
        ''|*[!0-9]*) die "KIND_TOKEN_TTL must look like 8h or 90m, got '$1' in $PLUGINS_DIR/kind/config" ;;
    esac
}

# Образ должен быть собран с kubectl: install.sh --with kind ставит метку agentcell.kubectl=1.
kind_check_image() {
    local has
    has="$(dkr image inspect -f '{{index .Config.Labels "agentcell.kubectl"}}' "$IMAGE" 2>/dev/null || true)"
    [ "$has" = "1" ] || die "The image '$IMAGE' was built without kubectl, which the kind plugin needs." \
        "Rebuild it: ./scripts/install.sh --with kind"
}

# cluster-admin позволяет выбраться из кластера в VM, а там снять сетевые правила
# (подробно: docs/SECURITY.md). Поэтому одной переменной мало: нужно разрешение в настройках
# плагина, которые агенту не видны, а при белом или чёрном списке режим запрещён совсем.
kind_check_admin_allowed() {
    local file="$PLUGINS_DIR/kind/config"
    [ "$(parse_bool ALLOW_ADMIN "$ALLOW_ADMIN" "$file")" = "1" ] \
        || die "AGENTCELL_KIND_ADMIN=1 is not allowed: set ALLOW_ADMIN=True in $file" \
            "Read docs/SECURITY.md first: a cluster admin can escape into the VM and reach your Mac."
    if net_restricted; then
        die "AGENTCELL_KIND_ADMIN=1 is not allowed with NET_MODE=whitelist or NET_DENY:" \
            "a cluster admin could remove the network rules."
    fi
}

# --- Работа с кластером ------------------------------------------------------------
# Всё делается через docker exec в ноду кластера: в образе ноды kind есть kubectl и
# admin.conf. Права администратора кластера остаются у скрипта на хосте, агенту
# достаётся только токен ServiceAccount.

kind_node_kubectl() {
    dkr exec "$KIND_NODE" kubectl --kubeconfig=/etc/kubernetes/admin.conf "$@"
}

# То же, но манифест подаётся через stdin (kubectl apply -f -).
kind_node_kubectl_stdin() {
    dkr exec -i "$KIND_NODE" kubectl --kubeconfig=/etc/kubernetes/admin.conf "$@"
}

# Кластер существует, запущен, и это именно нода kind с этим именем.
# Если что-то не так, сообщение говорит, какой из случаев произошёл: кластера нет в VM,
# нода есть, но остановлена, или у кластера есть ноды, но нет ноды с ожидаемым именем.
kind_check_cluster() {
    local state label networks

    case "$KIND_CLUSTER" in
        ''|*[!a-z0-9-]*)
            die "AGENTCELL_KIND_CLUSTER may contain only a-z, 0-9 and '-', got '$KIND_CLUSTER'"
            ;;
    esac

    # Состояние контейнера ноды: running, exited, created и т.д. Пусто — контейнера нет.
    state="$(dkr inspect -f '{{.State.Status}}' "$KIND_NODE" 2>/dev/null || true)"

    # Контейнера нет: функция сама выясняет причину и завершает работу.
    if [ -z "$state" ]; then
        kind_explain_missing_node
    fi

    if [ "$state" != "running" ]; then
        die "kind cluster '$KIND_CLUSTER' is in the agentcell VM, but its node is not running (state: $state)." \
            "Start it:" \
            "  docker --context $DOCKER_CONTEXT_NAME start $KIND_NODE"
    fi

    label="$(dkr inspect -f '{{index .Config.Labels "io.x-k8s.kind.cluster"}}' "$KIND_NODE")"
    [ "$label" = "$KIND_CLUSTER" ] || die "Container '$KIND_NODE' is not a node of kind cluster '$KIND_CLUSTER'."

    # Сеть берём у ноды, а не по имени: обычно это kind, но так скрипт не зависит от неё.
    networks="$(dkr inspect -f '{{range $name, $net := .NetworkSettings.Networks}}{{$name}} {{end}}' "$KIND_NODE")"
    KIND_NETWORK="${networks%% *}"
    [ -n "$KIND_NETWORK" ] || die "Could not find the docker network of '$KIND_NODE'."
}

# Контейнера ноды нет. Выясняем, почему, и завершаем работу с понятным сообщением.
# Ноды kind помечены меткой io.x-k8s.kind.cluster=<имя кластера>, по ней и ищем.
kind_explain_missing_node() {
    local cluster_nodes all_clusters

    # У кластера есть ноды, но ни одна не называется <кластер>-control-plane.
    cluster_nodes="$(dkr ps -a --filter "label=io.x-k8s.kind.cluster=$KIND_CLUSTER" \
        --format '{{.Names}}' 2>/dev/null | tr '\n' ' ')"
    cluster_nodes="${cluster_nodes% }"   # убираем пробел в конце списка
    if [ -n "$cluster_nodes" ]; then
        die "kind cluster '$KIND_CLUSTER' has nodes in the agentcell VM ($cluster_nodes), but none is named '$KIND_NODE'." \
            "The plugin works only with the node that kind names '<cluster>-control-plane'."
    fi

    # Кластера в VM нет совсем. Показываем, какие кластеры там есть.
    all_clusters="$(dkr ps -a --filter "label=io.x-k8s.kind.cluster" \
        --format '{{.Label "io.x-k8s.kind.cluster"}}' 2>/dev/null | sort -u | tr '\n' ' ')"
    all_clusters="${all_clusters% }"
    if [ -z "$all_clusters" ]; then
        all_clusters="none"
    fi
    die "kind cluster '$KIND_CLUSTER' is not in the agentcell VM. Clusters in the VM: $all_clusters" \
        "Create it:" \
        "  DOCKER_CONTEXT=$DOCKER_CONTEXT_NAME kind create cluster --name $KIND_CLUSTER --kubeconfig $CONFIG_DIR/kind-$KIND_CLUSTER.kubeconfig" \
        "If you created it and it is not listed, it went to another Docker. Check that DOCKER_HOST" \
        "is not set (it overrides DOCKER_CONTEXT): unset DOCKER_HOST, then create it again."
}

# Ждём, пока кластер будет готов принимать права. Сразу после `kind create cluster` или
# после старта VM контейнер ноды уже работает, но API может ещё не отвечать, а встроенная
# роль admin сначала пустая: Kubernetes наполняет её правилами чуть позже (агрегированная
# роль). Пока правил нет, привязка к admin ничего не разрешает. Поэтому ждём, пока в роли
# admin появятся правила. Ждём до 90 секунд.
kind_wait_ready() {
    local attempt rules
    for attempt in $(seq 1 45); do
        rules="$(kind_node_kubectl get clusterrole admin -o 'jsonpath={.rules[*].resources[*]}' 2>/dev/null || true)"
        if [ -n "$rules" ]; then
            return 0
        fi
        if [ "$attempt" -eq 1 ]; then
            info "Waiting for kind cluster '$KIND_CLUSTER' to become ready (up to 90 seconds)..."
        fi
        sleep 2
    done
    die "kind cluster '$KIND_CLUSTER' did not become ready in 90 seconds." \
        "Check it: docker --context $DOCKER_CONTEXT_NAME logs $KIND_NODE" \
        "Then run agentcell again."
}

# Namespace агента, его ServiceAccount и права. Повторное применение ничего не ломает.
# PSA baseline запрещает привилегированные поды, hostPath, hostPID и hostNetwork —
# всё, через что под может выбраться в ноду, а из неё в VM.
kind_apply_rbac() {
    info "Preparing agent access to kind cluster '$KIND_CLUSTER'..."
    kind_node_kubectl_stdin apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Namespace
metadata:
  name: $KIND_NAMESPACE
  labels:
    pod-security.kubernetes.io/enforce: baseline
    pod-security.kubernetes.io/warn: restricted
    pod-security.kubernetes.io/audit: restricted
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: $KIND_SA
  namespace: $KIND_NAMESPACE
---
# Администратор своего namespace (встроенная роль admin).
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: agentcell-admin
  namespace: $KIND_NAMESPACE
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: admin
subjects:
- kind: ServiceAccount
  name: $KIND_SA
  namespace: $KIND_NAMESPACE
---
# Чтение общих сведений о кластере, чтобы агенту было проще в нём ориентироваться.
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: agentcell-cluster-view
rules:
- apiGroups: [""]
  resources: ["nodes", "namespaces"]
  verbs: ["get", "list", "watch"]
- apiGroups: ["storage.k8s.io"]
  resources: ["storageclasses"]
  verbs: ["get", "list", "watch"]
- apiGroups: ["apiextensions.k8s.io"]
  resources: ["customresourcedefinitions"]
  verbs: ["get", "list", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: agentcell-cluster-view
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: agentcell-cluster-view
subjects:
- kind: ServiceAccount
  name: $KIND_SA
  namespace: $KIND_NAMESPACE
EOF
}

# cluster-admin даётся по AGENTCELL_KIND_ADMIN=1 и остаётся после выхода из сессии. Следующий
# запуск без переменной убирает привязку: права пропадают сразу, даже если токен не истёк.
# Привязка общая для кластера: обычный запуск, начатый при работающей сессии с
# AGENTCELL_KIND_ADMIN=1, снимет права и у неё.
kind_apply_admin_mode() {
    if [ "${AGENTCELL_KIND_ADMIN:-0}" = "1" ]; then
        kind_node_kubectl_stdin apply -f - >/dev/null <<EOF
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: agentcell-cluster-admin
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: cluster-admin
subjects:
- kind: ServiceAccount
  name: $KIND_SA
  namespace: $KIND_NAMESPACE
EOF
        warn "The agent has cluster-admin in kind cluster '$KIND_CLUSTER' until the next run without AGENTCELL_KIND_ADMIN."
        warn "A privileged pod can escape into the agentcell VM and reach every PROJECT_DIR and the state folder."
        warn "Network rules (HOST_ACCESS too) are NOT guaranteed now: stop kubectl proxy, port-forward and tunnels on your Mac."
    else
        kind_node_kubectl delete clusterrolebinding agentcell-cluster-admin --ignore-not-found >/dev/null
    fi
}

# Пишет kubeconfig агента: адрес ноды внутри docker-сети, сертификат CA кластера и
# токен ServiceAccount. Сертификат администратора кластера сюда не попадает.
# Отдельный файл на кластер, чтобы параллельные сессии с разными кластерами не
# перезаписывали друг друга.
kind_write_kubeconfig() {
    local token ca_data kube_dir kube_file tmp
    token="$(kind_node_kubectl create token "$KIND_SA" -n "$KIND_NAMESPACE" --duration="$KIND_TOKEN_TTL")"
    # base64 без переносов строк одинаково на macOS и Linux.
    ca_data="$(dkr exec "$KIND_NODE" cat /etc/kubernetes/pki/ca.crt | base64 | tr -d '\n')"

    # Хранилище проекта доступно агенту на запись, а пишем мы в него с вашими правами. Если агент
    # подменил папку или файл ссылкой на ваш файл (например, ~/.kube/config), писать по ней
    # нельзя.
    kube_dir="$PROJECT_STATE/.kube"
    kube_file="$kube_dir/$KIND_KUBECONFIG_NAME"
    [ ! -L "$kube_dir" ] || die "'$kube_dir' is a symbolic link, refusing to write there." \
        "Something in the project's state folder replaced it. Remove it: rm '$kube_dir'"
    [ ! -d "$kube_file" ] || die "'$kube_file' is a folder, expected a file. Remove it."
    mkdir -p "$kube_dir"
    chmod 700 "$kube_dir"
    # mktemp создаёт новый файл с правами 600, а mv заменяет саму ссылку, не идя по ней.
    tmp="$(mktemp "$kube_dir/.kubeconfig.XXXXXX")"
    cat > "$tmp" <<EOF
apiVersion: v1
kind: Config
clusters:
- name: kind-$KIND_CLUSTER
  cluster:
    server: https://$KIND_NODE:6443
    certificate-authority-data: $ca_data
users:
- name: $KIND_SA
  user:
    token: $token
contexts:
- name: kind-$KIND_CLUSTER
  context:
    cluster: kind-$KIND_CLUSTER
    user: $KIND_SA
    namespace: $KIND_NAMESPACE
current-context: kind-$KIND_CLUSTER
EOF
    mv -f "$tmp" "$kube_file"
}

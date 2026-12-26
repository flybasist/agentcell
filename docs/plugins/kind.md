# Плагин kind

Даёт агенту доступ к одному локальному [kind](https://kind.sigs.k8s.io/)-кластеру (Kubernetes
в Docker), который работает в VM agentcell. Агент администратор только своего namespace и
не видит других ваших кластеров. Общие правила плагинов: [PLUGINS.md](../PLUGINS.md).

Только macOS: на Linux нет VM, а ноды kind там были бы привилегированными контейнерами
прямо на вашем компьютере. Без плагина agentcell работает как обычно: kind и kubectl ему не
нужны.

## Быстрый старт

**После обновления с версии без kind плагин сам не появится: выполните все шаги ниже. Если kind
уже был установлен, ничего делать не нужно: плагин, его настройки и kubectl в образе остались.**

Только macOS, agentcell уже установлен и настроен ([QUICKSTART.md](../QUICKSTART.md)). По
шагам, от нуля до работающего агента:

**1. Поставьте kind на Мак** (нужен только для создания кластера; kubectl на Маке не нужен):

```bash
brew install kind
```

**2. Поставьте плагин** из папки репозитория. Команда пересоберёт образ с kubectl:

```bash
./scripts/install.sh --with kind
```

Увидите `OK: Plugin 'kind' installed: ...`.

**3. Проверьте, что VM запущена.** Установщик на шаге 2 её уже запустил; если с тех пор VM
останавливали (`agentcell --vm-stop`, перезагрузка Мака), запустите её. kind сам VM не
поднимает и при остановленной VM падает с непонятной ошибкой. Эта команда запускает
остановленную VM, ничего не меняя в ней:

```bash
agentcell --vm-apply
```

**4. Создайте кластер** в VM agentcell (один раз; переживает остановку VM). Ключ
`--kubeconfig` обязателен: без него kind допишет кластер в ваш `~/.kube/config` и переключит
там текущий контекст.

```bash
DOCKER_CONTEXT=colima-agentcell kind create cluster --name lab \
  --kubeconfig ~/.config/agentcell/kind-lab.kubeconfig
```

**5. Запустите агента с кластером** из папки проекта:

```bash
cd ~/src/my-project
AGENTCELL_KIND_CLUSTER=lab agentcell
```

Что увидите: агент запускается как обычно; внутри контейнера `kubectl` уже настроен на
namespace `agent`, где агент администратор. Смотреть ноды, namespaces, storageclasses и CRD он
тоже может. Привилегированные поды запрещены.

Что-то не получилось: [«Частые проблемы»](#частые-проблемы) ниже.

## Установка и удаление

```bash
./scripts/install.sh --with kind     # ставит плагин и пересобирает образ с kubectl
./scripts/install.sh --without kind  # убирает плагин; образ без kubectl пересоберётся
./scripts/uninstall.sh --plugin kind # то же и удаляет kubeconfig агента; кластеры не трогает
```

Образ получает kubectl (версия закреплена, `v1.37.2`, файл сверяется с контрольной суммой)
и метку `agentcell.kubectl=1`; плагин проверяет её при запуске. Версия `kubectl` должна быть
не дальше одной минорной версии от Kubernetes в ноде. Если ваш кластер старше или новее:

```bash
KUBECTL_VERSION=v1.xx.y ./scripts/install.sh --with kind
```

Чем `uninstall.sh --plugin kind` отличается от `install.sh --without kind`:
[FAQ.md](../FAQ.md#чем-uninstallsh---plugin-kind-отличается-от-installsh---without-kind).

## Дополнительно

**Права на весь кластер** (CRD, операторы). Режим по умолчанию запрещён: сначала прочитайте
раздел «cluster-admin» ниже, затем задайте `ALLOW_ADMIN=True` в
`~/.config/agentcell/plugins/kind/config` и запустите:

```bash
AGENTCELL_KIND_CLUSTER=lab AGENTCELL_KIND_ADMIN=1 agentcell
```

**Полезное:**

```bash
# свой образ — в кластер (у агента нет доступа к docker, это делаете вы)
DOCKER_CONTEXT=colima-agentcell kind load docker-image my-image:dev --name lab
# посмотреть кластер с Мака (нужен kubectl на Маке)
kubectl --kubeconfig ~/.config/agentcell/kind-lab.kubeconfig get nodes
# удалить кластер
DOCKER_CONTEXT=colima-agentcell kind delete cluster --name lab \
  --kubeconfig ~/.config/agentcell/kind-lab.kubeconfig
```

## Переменные и настройки

| Переменная | Что делает |
|---|---|
| `AGENTCELL_KIND_CLUSTER=<имя>` | включает плагин в этой сессии и называет кластер |
| `AGENTCELL_KIND_ADMIN=1` | даёт агенту cluster-admin (опасно); нужен ещё `ALLOW_ADMIN=True` |

Настройки лежат в `~/.config/agentcell/plugins/kind/config`:

| Ключ | Что делает | По умолчанию |
|---|---|---|
| `KIND_TOKEN_TTL` | срок токена агента: число и буква `h` или `m` (`8h`, `90m`) | `8h` |
| `ALLOW_ADMIN` | `True` разрешает `AGENTCELL_KIND_ADMIN=1`; любое другое значение — запрещено | `False` |

Файл настроек, созданный до v0.3.0, установщик не перезаписывает: строку `ALLOW_ADMIN`
допишите сами, если она нужна.

Токен истёк (`kubectl` отвечает `Unauthorized`) или кластер пересоздан: перезапустите
`agentcell`. Изменённые настройки вступают в силу при следующем запуске, VM
перезапускать не нужно.

## Как это работает

Без `AGENTCELL_KIND_CLUSTER` плагин ничего не делает: не обращается ни к docker, ни к
кластеру, не пишет kubeconfig и ничего не добавляет контейнеру. С переменной, на каждом
запуске:

1. `kind_check` проверяет имя кластера (только `a-z`, `0-9`, `-`), срок токена, что образ
   собран с kubectl, что нода `lab-control-plane` запущена и помечена как нода кластера
   `lab`. Сеть берёт у этой ноды (обычно `kind`).
2. `kind_prepare` сначала ждёт готовности кластера (до 90 секунд): сразу после
   `kind create cluster` и после старта VM встроенная роль `admin` ещё пустая, и права на
   неё не сработали бы. Затем через `docker exec` в ноду (там есть kubectl и `admin.conf`)
   применяет манифест:
   - namespace `agent` с Pod Security `enforce=baseline`, `warn/audit=restricted`;
   - ServiceAccount `agent/agentcell`;
   - RoleBinding на встроенную роль `admin` в namespace `agent`;
   - ClusterRole `agentcell-cluster-view`: только чтение nodes, namespaces,
     storageclasses и CRD.
3. При `AGENTCELL_KIND_ADMIN=1` добавляет ClusterRoleBinding `agentcell-cluster-admin` и
   печатает предупреждение; без неё удаляет эту привязку (права пропадают сразу).
4. Выпускает токен ServiceAccount на `KIND_TOKEN_TTL` и пишет kubeconfig
   `~/.config/agentcell/state/projects/<проект>/.kube/agentcell-lab.config` (права 600): адрес
   `https://lab-control-plane:6443`, сертификат CA кластера, токен. Сертификат
   администратора кластера туда не попадает.
5. Подключает контейнер к сети ноды (`plugin_add_network`) и передаёт
   `KUBECONFIG=/home/agent/.kube/agentcell-lab.config` (`plugin_add_env`).

Отдельный файл на кластер и переменная `KUBECONFIG` нужны, чтобы параллельные сессии с
разными кластерами не перезаписывали друг другу доступ. В сессии без плагина переменной
нет и контейнер не в сети кластера, но старые файлы остаются в хранилище проекта; их токены
действуют не дольше `KIND_TOKEN_TTL`. Если папка `.kube` в хранилище подменена ссылкой, плагин
откажется писать.

Права администратора кластера остаются у плагина на хосте: он работает с кластером через
`docker exec` в ноду. Агенту достаётся только токен ServiceAccount, kubectl на Маке не
нужен, и случайная команда не затронет другие кластеры из вашего `~/.kube`.

## Безопасность

- **Другие кластеры.** Агент не получает доступа к вашим другим кластерам Kubernetes:
  `~/.kube` в VM нет, а токен выдан только для выбранного кластера. Другие kind-кластеры в
  той же VM находятся в общей docker-сети `kind`: агент может обращаться к ним по сети
  (проверено: `/version` отвечает), но данных они анонимно не отдают (403), а токен агента к
  ним не подходит.
- **Права в своём namespace.** Namespace агент изменить не может, значит, и метку Pod
  Security снять не может. Привилегированные поды, `hostPath` и `hostNetwork` отклоняются.
- **cluster-admin.** Ноды kind — привилегированные контейнеры. Агент с правами cluster-admin
  может создать под с доступом к ноде и из неё выйти в VM agentcell. Там он увидит все
  `PROJECT_DIR` и хранилища всех проектов и сможет удалить сетевые правила, а значит, достать до localhost
  Мака — в том числе до вашего `kubectl proxy` или туннеля в боевой кластер
  ([SECURITY.md](../SECURITY.md), случай 3).
  - Поэтому таких прав по умолчанию нет. Нужны **оба** разрешения: `ALLOW_ADMIN=True` в
    настройках плагина (агенту они не видны) и `AGENTCELL_KIND_ADMIN=1` при запуске.
  - При `NET_MODE=whitelist` или непустом `NET_DENY` режим запрещён всегда.
  - Права снимает не выход из сессии, а следующий запуск того же кластера без переменной (он
    снимает их и у параллельной сессии).
  - Перед включением остановите прокси и туннели на Маке и сделайте коммит во всех проектах
    из `PROJECT_DIR`; после работы верните `ALLOW_ADMIN=False`.
- **Сеть.** Поды кластера ходят в сеть через ту же VM, поэтому `HOST_ACCESS`, `NET_DENY` и
  `NET_MODE` (см. [SECURITY.md](../SECURITY.md)) действуют и на них, в том числе DNS-имена в
  списках и `NET_DNS`. После изменения имён поды ещё до 30 секунд могут получать старый ответ
  из кэша CoreDNS. В `whitelist` со `strict` docker в VM сам находит только разрешённые имена:
  [DNS в белом списке](../SECURITY.md#dns-в-белом-списке).

## Частые проблемы

| Сообщение или симптом | Что делать |
|---|---|
| `kind cluster '...' is not in the agentcell VM` | Кластера в VM нет; в сообщении список кластеров, которые там есть. Создайте его командой из сообщения. Если создавали, но его нет в списке, он ушёл в другой Docker: проверьте, что не задан `DOCKER_HOST` (он сильнее `DOCKER_CONTEXT`). |
| `... its node is not running (state: ...)` | Кластер в VM есть, но нода остановлена (например, `docker stop`). Запустите её командой из сообщения. После перезапуска VM ноды поднимаются сами. |
| `... has nodes in the agentcell VM (...), but none is named '...-control-plane'` | Плагин работает только с нодой, которую kind называет `<кластер>-control-plane`. |
| `The image ... was built without kubectl` | Пересоберите образ с плагином: `./scripts/install.sh --with kind`. |
| `KIND_TOKEN_TTL must look like 8h or 90m` | Исправьте значение в `~/.config/agentcell/plugins/kind/config`. |
| `Unknown setting` / `Bad line` в файле настроек | В `config` допустимы только ключи `KIND_TOKEN_TTL` и `ALLOW_ADMIN`, формат `КЛЮЧ=значение`. |
| `AGENTCELL_KIND_ADMIN=1 is not allowed: set ALLOW_ADMIN=True ...` | Режим запрещён по умолчанию. Прочитайте раздел «cluster-admin», затем разрешите в настройках плагина. |
| `AGENTCELL_KIND_ADMIN=1 is not allowed with NET_MODE=whitelist or NET_DENY` | Администратор мог бы снять правила: уберите переменную или ограничения. |
| `kubectl`: `Unauthorized` | Истёк токен или кластер пересоздан. Перезапустите `agentcell`. |
| `kind cluster '...' did not become ready in 90 seconds` | Кластер не поднялся: `docker --context colima-agentcell logs <кластер>-control-plane`, затем запустите `agentcell` снова. |
| `Plugin 'kind' supports only: macos` | Плагин работает только на macOS. |
| `AGENTCELL_KIND_ADMIN is ignored` | Админский режим работает только вместе с `AGENTCELL_KIND_CLUSTER`. |

# Вопросы и ответы

Здесь ответы на вопросы вроде «как мне сделать X»: сначала короткий ответ и команда, потом
ссылка на подробности. Установка по шагам: [QUICKSTART.md](QUICKSTART.md).

Группы вопросов:

- [Установка и обновление](#установка-и-обновление)
- [Сеть и доступы](#сеть-и-доступы)
- [Вход и ключ](#вход-и-ключ)
- [Плагин kind](#плагин-kind)
- [Безопасность](#безопасность)
- [Ошибки и что делать](#ошибки-и-что-делать) (сообщение → что делать)

Термины:

- **Хранилище** — папка проекта в `~/.config/agentcell/state/projects/` на вашем компьютере, у
  каждого проекта своя. Внутри контейнера это домашняя папка агента `/home/agent`. Там лежат
  настройки, память, сессии и кэш.
- **Токен входа** — файл `~/.config/agentcell/claude-token`, общий для всех проектов.
- **Конфиг** — файл `~/.config/agentcell/config` (на macOS): папки проектов, ресурсы VM,
  сетевые правила.
- **VM** — собственная виртуальная машина Colima `agentcell` (только macOS). Контейнеры
  работают внутри неё, а она видит только папки из конфига и хранилища.

## Установка и обновление

### Я обновился с прошлой версии. Что изменилось и что проверить?

Обновление делается той же командой, что и установка:

```bash
./scripts/install.sh
```

Если поведение изменилось, установщик в конце напечатает `Behaviour changed in v...`. Что это
значит для каждой версии:
[«Обновление с прошлой версии»](QUICKSTART.md#обновление-с-прошлой-версии).

После обновления на macOS проверьте `agentcell --vm-status` (запущена ли VM, применён ли
конфиг, какие плагины стоят), затем запустите `agentcell` в папке проекта.

### Обычный `./scripts/install.sh` трогает мои настройки, вход и плагины?

Нет. При обновлении:

| Что | Что происходит |
|---|---|
| Токен входа и хранилища проектов | не трогаются |
| Конфиг `~/.config/agentcell/config` | не меняется (одно исключение: устаревшую строку `BLOCK_HOST_ACCESS` установщик закомментирует) |
| Установленные плагины | остаются и обновляются до кода из репозитория |
| Настройки плагинов (`plugins/<имя>/config`) | не перезаписываются |
| Образ | пересобирается с нуля, с последней версией Claude Code |
| VM | не перезапускается, если папки и ресурсы VM в конфиге не менялись |

Плагин, которого не было, сам не появится: его надо поставить явно
(`./scripts/install.sh --with kind`). Подробности: [PLUGINS.md](PLUGINS.md). Версию Claude Code
можно закрепить: `CLAUDE_CODE_VERSION=x.y.z ./scripts/install.sh`.

### Как поменять память VM, папки проектов, сетевые правила? Когда это вступит в силу?

Откройте конфиг `~/.config/agentcell/config` в редакторе, измените строку и примените:

| Что меняете | Ключи | Как применить |
|---|---|---|
| Папки проектов | `PROJECT_DIR` (строк может быть несколько) | `agentcell --vm-apply` |
| Ресурсы VM | `VM_CPU`, `VM_MEMORY` (ГиБ), `VM_DISK` (ГиБ, только увеличивать) | `agentcell --vm-apply` |
| Сеть | `HOST_ACCESS`, `NET_MODE`, `NET_DENY`, `NET_ALLOW`, `NET_DNS` | ничего: при следующем запуске `agentcell` |

`--vm-apply` перезапускает VM. Если в ней работают сессии `agentcell`, команда откажется
(`agentcell sessions are running in the VM`): завершите их и повторите. Кластеры kind в VM на
это время остановятся, после запуска VM их ноды поднимаются сами. Пока вы не применили
изменения папок и ресурсов, `agentcell` не запустится (`The config was changed after the VM
was set up`).

Правила сети общие для всей VM: новый запуск `agentcell` меняет их и для уже идущих сессий.
Описание ключей: [QUICKSTART.md](QUICKSTART.md#конфиг),
[SECURITY.md](SECURITY.md#сеть-контейнеров-macos).

### Почему `agentcell` отказывается запускаться из домашней или другой папки?

Агент должен видеть только проект. Отказ бывает, если папка «слишком широкая» (домашняя, `/`,
папка с ключами из списка `.ssh`, `.kube`, `.aws`, `.gnupg`, `.docker`, `.config`, `.colima`,
`.lima`, `Library` или содержащая их) либо (macOS) лежит вне `PROJECT_DIR`. Перейдите в папку
проекта или допишите её в конфиг и выполните `agentcell --vm-apply`. Каждое сообщение разобрано
в таблице [«Запуск из папки»](#запуск-из-папки). Git в папке не обязателен.
Запрет снимает только [аварийный режим](SECURITY.md#аварийный-режим): для обычной работы он не нужен.

### Какие ограничения у `PROJECT_DIR`?

- Папки не должны пересекаться ни друг с другом, ни с папкой хранилищ (`state`). Colima сравнивает пути
  как строки, поэтому `~/src` и `~/src2` она уже считает пересекающимися
  (`Folders '...' overlap`): оставьте одну папку или переименуйте.
- Путь абсолютный, в нём нет `:` и `,`; `/` на macOS не поддерживается.
- Папки внутри `~/Library` (например, облачные диски) считаются «широкими», как и сама
  `~/Library`.
- Хранилище (`AGENTCELL_STATE`) проверяется так же: в нём не может быть домашней папки и
  ключей, а внутри `~/.config/agentcell` годится только подпапка `state`.

### Как переустановить с нуля или пересоздать VM?

Переустановка с сохранением входа и данных проектов:

```bash
./scripts/uninstall.sh --keep-state
./scripts/install.sh
```

Установщик заново спросит папки проектов, плагины поставьте снова. Если нужно пересоздать
только VM (ошибки `The agentcell VM sees a folder that is not in the config` или `the VM no
longer has this address`):

```bash
colima delete --profile agentcell
./scripts/install.sh
```

Конфиг, плагины, вход и данные проектов при этом сохранятся. Подробности:
[UNINSTALL.md](UNINSTALL.md#переустановка-с-нуля).

### После обновления macOS или brew `agentcell` перестал запускаться

Если в ошибке есть `DNS in the VM is set up for ..., but the VM no longer has this address`,
пересоздайте VM:

```bash
colima delete --profile agentcell
./scripts/install.sh
```

Конфиг, плагины, вход и данные проектов сохранятся. Кластеры kind внутри VM тоже могут сохраниться:
Colima 0.9 и новее держит данные Docker на отдельном диске, но не гарантирует, что вернёт их.
Установщик соберёт образ заново. Перезапуск VM (`agentcell --vm-stop`) здесь не помогает.

Почему так. Colima при создании VM записывает её адрес в настройки DNS внутри VM и потом их не
меняет. Адрес же VM выдаёт Lima при каждом запуске VM. Если обновление Lima (обычно через brew)
поменяло этот адрес, DNS-сервер VM (`dnsmasq`) не может запуститься на старом адресе, и в VM нет
DNS. agentcell без работающего DNS не запускается. Новая VM получает адрес заново, и
настройки снова совпадают. Сработать это может не сразу после обновления brew, а при следующем
запуске VM, например после перезагрузки Мака.

### Как остановить VM и освободить память?

```bash
agentcell --vm-stop
```

Если сессии `agentcell` ещё работают, команда откажется: завершите их. Остановленная VM
поднимается сама при следующем запуске `agentcell` (обычно до минуты). Кластеры kind в VM
останавливаются вместе с ней. На Linux VM нет, команда там не работает.

### Можно ли запускать несколько сессий одновременно?

Да, сколько угодно, в том числе в одной папке. Остановленная VM при одновременном запуске
поднимается один раз (вторая сессия напишет `Another agentcell is starting the VM, waiting
for it...` и подождёт). Ваша Colima `default`, Docker Desktop и другие проекты работают как
раньше: у agentcell своя VM и свой docker-контекст `colima-agentcell`.

### Установщик просит пароль macOS. Это нормально?

Да, это бывает при сборке образа. Это docker просит доступ к связке ключей, чтобы
`docker-credential-osxkeychain` мог прочитать данные входа в реестры; agentcell пароль не
видит. Выберите «Разрешать всегда».

### Что проверяет `./scripts/install.sh --check`?

Только проверку, ничего не меняется; все проблемы перечисляются разом:

- macOS 13+, установлены Colima и Docker CLI, `docker` — не обёртка podman;
- в `~/.docker/config.json` нет `credsStore` без установленной программы (след Docker Desktop);
- предупреждения: старая Colima, заданный `DOCKER_HOST`, мало памяти или диска.

### Команда `agentcell` не найдена

Папка `~/bin` не в `PATH`: команда для исправления напечатана установщиком и есть в
[QUICKSTART.md](QUICKSTART.md#установка-с-нуля).

## Сеть и доступы

### Агент не достучался до интернета, npm или git. Почему и что делать?

Если в конфиге `NET_MODE=whitelist`, закрыто всё, кроме Claude, DNS и того, что вы перечислили
в `NET_ALLOW` (а DNS по умолчанию отвечает только на эти имена и имена Claude). Тогда не работают `npm install`, `git clone`, WebFetch и скачивание образов
подами kind. Откройте нужное: [как разрешить адрес](#как-разрешить-адрес-или-имя).

Если режим обычный (`blacklist`), проверьте, не накрывает ли нужный адрес или имя
запись в `NET_DENY`: запрещённое имя не резолвится. И убедитесь, что есть интернет:
`agentcell --vm-apply` проверяет, отвечает ли `api.anthropic.com` из контейнера, и иначе
предупреждает (`A test container could not reach https://api.anthropic.com`).

### Как разрешить адрес или имя?

Только при `NET_MODE=whitelist`. В конфиге добавьте строки `NET_ALLOW`, по одной на значение
или через запятую:

```
NET_MODE=whitelist
NET_ALLOW=registry.npmjs.org, github.com
NET_ALLOW=10.20.0.0/16
```

Применять ничего не надо: правила встанут при следующем запуске `agentcell`. Допустимы адреса
и подсети IPv4 и IPv6 и DNS-имена с точкой, без `*.`, `https://` и порта. В `blacklist`
`NET_ALLOW` не действует (`NET_ALLOW is used only with NET_MODE=whitelist`).

### Почему нельзя разрешить домен целиком или широкую подсеть?

Можно, но открывается больше, чем кажется. Имя включает все свои поддомены (в том числе
ведущие на чужой сервис или CDN), поэтому пишите `api.example.com`, а не `example.com`;
звёздочку `*.` писать нельзя. Открывается адрес, а не имя: доступны и другие сервисы на нём.
Широкая подсеть открывает всё внутри себя. Подробности: [SECURITY.md](SECURITY.md#dns-имена).

### Чем `whitelist` отличается от `blacklist` и почему опасно переключаться?

`blacklist` (по умолчанию) открывает всё, кроме `NET_DENY`, и защищает от случайностей.
`whitelist` закрывает всё, кроме Claude, DNS и `NET_ALLOW`: это строгий барьер, но
`npm install`, `git clone` и образы в kind перестают работать, пока адреса не открыты.
Правила общие для всей VM: следующий запуск меняет их и для идущих сессий. Режим
администратора kind при `whitelist` и непустом `NET_DENY` запрещён. Образ при установке
собирается в сети VM и ограничений не чувствует. Подробно:
[SECURITY.md](SECURITY.md#сеть-контейнеров-macos).

### Почему имя не находится в `whitelist`?

С v0.5.0 при `NET_MODE=whitelist` DNS отвечает контейнерам только на имена Claude
(`anthropic.com`, `claude.ai`, `claude.com`), Docker Hub (`docker.io`, `docker.com`,
`r2.cloudflarestorage.com`), имена из `NET_ALLOW` и служебные имена VM
(`*.docker.internal`, `*.lima.internal`, `*.colima.internal`). На остальные ответ — «нет такого
имени». Добавьте имя в `NET_ALLOW` (не должно быть накрыто `NET_DENY`). Если сервис открыт у
вас по адресу, а программа обращается к нему по имени, тоже добавьте имя — или задайте:

```
NET_DNS=open
```

`open` отвечает на все имена, но тогда данные можно вынести в самом DNS-запросе:
[SECURITY.md](SECURITY.md#dns-в-белом-списке). Пока `NET_DNS` не записан в конфиг, а в
`NET_ALLOW` только адреса, при запуске печатается предупреждение
`NET_ALLOW has only addresses: containers cannot look up the names of these services.`

То же касается самого docker в VM: `docker pull` из других реестров (`ghcr.io`,
`registry.k8s.io`) требует добавить имя реестра в `NET_ALLOW` или задать `NET_DNS=open`.
Действует это и в отдельных сетях docker, и для подов kind.

### Сервис на моём Маке (база, dev-сервер) недоступен из контейнера

С v0.3.0 localhost Мака контейнерам закрыт (`HOST_ACCESS=none`). Откройте нужные порты:

```
HOST_ACCESS=5432,8080
```

`HOST_ACCESS=all` открывает все порты, не включайте его, если на Маке слушает туннель или
`kubectl proxy` в боевой контур. Применяется при следующем запуске. Другие адреса самого Мака
в локальной сети и VPN `HOST_ACCESS` не закрывает: в `blacklist` их надо перечислить в
`NET_DENY`.

### Можно ли запускать без вопросов о разрешениях или из cron?

Да. Контейнер ограничивает агента одной папкой, поэтому режим без запросов разрешений
относительно безопасен:

```bash
agentcell --dangerously-skip-permissions
agentcell --dangerously-skip-permissions -p "задача"   # из скрипта или cron
```

Точное имя флага проверьте в `agentcell --help`: он принадлежит Claude Code. Без терминала
(cron, пайпы) `agentcell` работает: терминал подключается, только если он есть. В `cron`
задайте полный `PATH`: на macOS `colima` и `docker` лежат в `/opt/homebrew/bin` или
`/usr/local/bin`. Прочитайте [SECURITY.md](SECURITY.md) до такого режима и сделайте коммит.

## Вход и ключ

### Как войти в Claude? Подписка или API-ключ?

Подписка: один раз выполните `agentcell --login`, вход будет общим для всех проектов. API-ключ:
экспортируйте `ANTHROPIC_API_KEY` (пока он задан, общий токен из файла не передаётся). Шаги: [QUICKSTART.md](QUICKSTART.md#вход-и-первый-запуск).
Ключ и токен передаются в контейнер по имени переменной и не попадают ни в образ, ни в
аргументы команды. Но сам агент их видит.

### Как устроен один вход на все проекты?

`agentcell --login` просит Claude Code выпустить токен подписки на год (`claude setup-token`,
в отдельном контейнере без проекта). Вы вставляете токен, и он сохраняется в
`~/.config/agentcell/claude-token`. При каждом запуске `agentcell` передаёт его в контейнер
переменной `CLAUDE_CODE_OAUTH_TOKEN`. Можно не пользоваться файлом и задать эту переменную
самому. Через год выполните `agentcell --login` ещё раз.

### Как включить Remote Control или коннекторы claude.ai?

С токеном они не работают. В проекте, где они нужны, выполните внутри сессии `/login`. Этот
вход останется в хранилище только этого проекта и будет важнее токена из файла. `/logout`
возвращает к общему входу. Если вы сами задали `CLAUDE_CODE_OAUTH_TOKEN` или
`ANTHROPIC_API_KEY`, уберите переменную.

### Где мои старые сессии и настройки?

До v0.5.0 все проекты делили одно хранилище `~/.config/agentcell/state`. Теперь у каждого
проекта своё, в подпапке `projects`. Старые файлы остаются на месте, но не используются, и
прежних сессий в проектах не видно. Установщик о них напоминает, но сам не удаляет: они нужны
для возврата на прежнюю версию, и решать вам. Когда поработаете на новой версии и убедитесь,
что они не нужны (там, среди прочего, может лежать старый вход):

```bash
agentcell --old-data-rm               # покажет список и размеры, удалит после подтверждения
```

Хранилища проектов (`projects`) и папки проектов эта команда не трогает.

Сессии «пропадают» и тогда, когда вы запустили `agentcell` из подпапки, переименовали или
перенесли папку проекта: для нового пути создаётся новое хранилище. Вернитесь в прежнюю папку
(`agentcell --projects` покажет, какие пути известны).

### Как продолжить прошлую сессию?

Из той же папки проекта:

```bash
agentcell --continue                  # последняя сессия проекта
agentcell --resume                    # выбрать из списка
agentcell --resume <номер сессии>     # конкретная сессия
```

Возвращается переписка; файлы остаются такими, как сейчас. По умолчанию Claude Code удаляет
сессии, которыми не пользовались 30 дней (настройка `cleanupPeriodDays`). Делает он это, только
когда запущен в этом же проекте: данные заброшенного проекта сами не исчезнут, их удаляет
`agentcell --project-rm`.

### Как удалить данные одного проекта?

```bash
agentcell --projects                  # имя, размер, последний запуск, папка проекта
agentcell --project-rm <имя>          # удалит после подтверждения
```

Удаляются настройки, память и сессии агента. Папка проекта остаётся. Пока сессия этого проекта
работает, команда откажется.

### Не получается войти или нужно сменить аккаунт

Выполните `agentcell --login` ещё раз: новый токен заменит старый. Чтобы выйти совсем, удалите
файл `~/.config/agentcell/claude-token`. Если в каком-то проекте вы входили командой `/login`,
там выполните `/logout`.

### Как настроить git (имя и почту) для агента?

Зайдите в контейнер из папки проекта и задайте настройки. Они сохранятся в хранилище этого
проекта, в другом проекте их нужно задать отдельно:

```bash
agentcell --shell
git config --global user.name "Ваше имя"
git config --global user.email "you@example.com"
```

Не кладите в хранилище боевые доступы: агент читает всё, что там лежит
([SECURITY.md](SECURITY.md#2-ключ-лежит-в-проекте-или-в-хранилище-а-сеть-до-прода-открыта)).

## Плагин kind

### После обновления нет kind. Как включить?

Если kind был установлен раньше, он остался и обновился. Если нет, сам он не появится
(только macOS). Поставьте плагин, создайте кластер и запустите агента с переменной:

```bash
brew install kind
./scripts/install.sh --with kind
agentcell --vm-apply
DOCKER_CONTEXT=colima-agentcell kind create cluster --name lab \
  --kubeconfig ~/.config/agentcell/kind-lab.kubeconfig
cd ~/путь/к/проекту && AGENTCELL_KIND_CLUSTER=lab agentcell
```

Подробно по шагам: [«Быстрый старт» плагина kind](plugins/kind.md#быстрый-старт).

### Чем `uninstall.sh --plugin kind` отличается от `install.sh --without kind`?

Оба удаляют плагин вместе с настройками. `install.sh --without kind` ещё пересобирает образ
без kubectl, без вопросов; kubeconfig агента остаются в хранилищах проектов (их токены со временем
истекают). `uninstall.sh --plugin kind` показывает список, спрашивает подтверждение, сам
вызывает `install.sh --without kind` (образ тоже пересобирается без kubectl) и дополнительно
удаляет kubeconfig агента (`state/projects/*/.kube/agentcell-*.config`). Ваши кластеры kind не
удаляются ни одной командой: как удалить кластер, написано в
[kind.md](plugins/kind.md#дополнительно).

### `kubectl` в контейнере отвечает `Unauthorized`

Токен истёк (срок задаёт `KIND_TOKEN_TTL`, по умолчанию 8 часов) или кластер пересоздан.
Перезапустите `agentcell`: токен выпускается на каждом запуске.

## Безопасность

### Может ли агент попасть в боевой кластер или на прод? А я сам с Мака?

Прямо — нет: `~/.kube`, SSH-ключей, других проектов и их хранилищ и сокета Docker агент не видит
(если вы не запустили его из корня папки со всеми проектами). Но есть
обходные пути, и каждый открывает сам человек или то, что лежит в проекте:

- туннель или прокси на вашем компьютере (`kubectl proxy`, `port-forward`, `ssh -L`);
- боевой ключ в проекте, в истории git или в хранилище, а сеть до прода открыта;
- режим администратора kind (запрещён по умолчанию);
- код, который агент оставил в `Makefile` или скрипте, а запустили вы;
- обход чёрного списка через разрешённого посредника.

Разбор каждого пути и что делать:
[SECURITY.md](SECURITY.md#как-агент-всё-же-может-дотянуться-до-продакшена).

Как закрыть сеть до прода (macOS), в конфиге:

```
NET_DENY=203.0.113.0/24
```

Это защита от случайностей. Строже: `NET_MODE=whitelist` и `NET_ALLOW=<нужные адреса>`, всё
остальное закрыто.

Про вас самих честно: правила agentcell ограничивают контейнер и поды kind, а не вас. Команда,
которую вы запускаете на Маке, действует с вашими ключами и в ваш текущий контекст `kubectl`.
Поэтому читайте `git diff`, прежде чем запускать то, что оставил агент.

### Что показывает список файлов после сессии и что с ним делать?

Перед сессией и после неё `agentcell` сравнивает файлы проекта, которые потом выполняет ваш
компьютер уже вне контейнера: настройки и хуки git, `.envrc`, настройки редакторов (VS Code,
JetBrains, Zed, Cursor) и Claude Code, devcontainer, `.mcp.json`, настройки пакетных менеджеров
и подобные (список `WATCHED_PATHS` в `scripts/agentcell`). Если что-то изменилось, напечатает:

```
WARN: Files that can run code on your computer changed during this session:
```

и список файлов. Откройте их (`git diff`) **до** того, как запускать на своём компьютере git,
make или редактор в этой папке. Это подсказка, а не защита: `Makefile`, `package.json` и обычный
код в список не входят, а если процесс `agentcell` убит (`kill -9`, закрытое окно терминала),
проверки не будет.

### Что значит предупреждение о kubeconfig?

```
WARN: This project has kubeconfig files with credentials, and the agent can read them:
```

Внутри проекта лежит файл доступа к кластеру с настоящим токеном или ключом, и агент может им
воспользоваться. Если он открывает настоящий кластер, перенесите его из папки проекта. Если это
учебный кластер, предупреждение можно игнорировать.

Отсутствие предупреждения ничего не гарантирует. Поиск идёт не глубже 4 уровней, только по
похожим именам (`*.yaml`, `*.yml`, `*.conf`, `*.config`, `config`, `*kubeconfig*`), пропускает
`node_modules`, `.git` и `vendor` и не находит файлы в JSON и входы через внешние программы.

### Как проверить, что VM не видит мою домашнюю папку? (macOS)

```bash
colima ssh --profile agentcell -- grep /Users /proc/mounts
```

Должны быть только папки `PROJECT_DIR` и папка хранилищ. Команда `ls /Users/$USER` внутри VM тоже
уместна, но после удаления папки из конфига там может остаться пустой каталог с её именем: он
не смонтирован и ничего не содержит.

## Ошибки и что делать

Сообщения печатаются по-английски, как есть. Если сообщения нет в таблицах, прочитайте
строки под ним: там обычно готовая команда.

### Установка

| Сообщение или симптом | Что делать |
|---|---|
| `Do not run this script as root or with sudo` | Запустите скрипт от своего пользователя, без `sudo`. |
| `Docker is not available` (Linux) | `sudo systemctl start docker` и проверьте, что вы в группе `docker`. |
| `Colima is not installed` / `Docker CLI is not installed` | `brew install colima docker`. |
| `The 'docker' command is not Docker CLI` | `docker` в `PATH` — обёртка podman. Установите `brew install docker` и сделайте так, чтобы `/opt/homebrew/bin` шёл в `PATH` раньше обёртки. |
| `... uses "credsStore": "...", but docker-credential-... is not installed` | Уберите строку `credsStore` из `~/.docker/config.json` (обычно осталась от Docker Desktop) или поставьте нужную программу. |
| `No project folders yet, and there is no terminal to ask for them` | Запустите установщик в терминале или передайте папку: `./scripts/install.sh --project-dir <папка>`. |
| `Could not download ... after 3 attempts` | Проверьте сеть и повторите `./scripts/install.sh`. |
| `DeadlineExceeded` при сборке образа | Так падала сборка в v0.2.0–v0.2.1, пока macOS ждала ответа в окне доступа docker к связке ключей. Установщик v0.2.2 сначала скачивает базовый образ отдельно и с повторами; если ошибка всё же есть, повторите `./scripts/install.sh`. |
| Сборка образа падает при скачивании пакетов, а в конфиге `NET_MODE=whitelist` | Так было в v0.3.0. Обновите репозиторий и повторите `./scripts/install.sh`. |
| `agentcell is NOT updated` | Причина напечатана выше (обычно работающие сессии). Устраните и повторите `./scripts/install.sh`. |
| `Data from versions before v0.5.0 is still in ...` | Напоминание, не ошибка: [старые данные](#где-мои-старые-сессии-и-настройки). |
| `The previous agentcell command is still there: ...` | Раньше команда стояла в другой папке. Удалите старый файл. |
| `uninstall.sh`: `Could not ask Colima about the agentcell VM.` или `Could not ask Docker about running sessions.` | Скрипт не смог проверить, есть ли VM и работают ли сессии, и ничего не удалил. Выполните команду из сообщения и повторите. |
| `agentcell is NOT updated: agentcell sessions are running.` | Обновление с версии до v0.5.0: завершите все сессии и повторите. |
| `agentcell is NOT updated: could not ask Docker about running sessions.` | Проверьте, что Docker отвечает, и повторите. |
| `Moved .../projects to ...: an older version was installed, so the agent could change it.` | Предупреждение: при обновлении с версии до v0.5.0 папка `projects` уже была. Её создал агент, или она осталась после возврата на старую версию, при которой агент мог в неё писать. Папка сохранена как `projects.before-0.5.<время>`; переносите оттуда только то, чему доверяете. |
| `Another agentcell comes first in PATH` / `... is not in PATH` | Удалите старую копию команды или поставьте папку установки в `PATH` раньше неё; подсказка напечатана ниже. |
| `Plugin '...' supports only: ...` | Плагин не поддерживает вашу систему (например, kind только на macOS). |
| `Plugins '...' and '...' cannot be used together` | Два установленных плагина конфликтуют. Уберите один: `./scripts/install.sh --without <имя>`. |
| `Unknown plugin '...'` | Такого плагина нет в `plugins/`. |

### Конфиг и VM

| Сообщение или симптом | Что делать |
|---|---|
| `Config not found` / `No PROJECT_DIR` | Запустите `./scripts/install.sh` в терминале: он спросит папки проектов (или передайте `--project-dir <папка>`). |
| `The agentcell VM does not exist` | Запустите `./scripts/install.sh`. |
| `Image 'agentcell' not found` | Выполните `./scripts/install.sh`. |
| `The config was changed after the VM was set up` | `agentcell --vm-apply`. |
| `agentcell sessions are running in the VM` | Завершите сессии agentcell и повторите команду. |
| `Folders '...' overlap` | Папки из `PROJECT_DIR` (или хранилище) пересекаются, в том числе как начало пути: `~/src` и `~/src2`. Оставьте одну папку или переименуйте. |
| `The agentcell VM sees a folder that is not in the config` | VM настроена не тем способом. Пересоздайте её: `colima delete --profile agentcell`, затем `./scripts/install.sh` (конфиг, плагины, вход и данные проектов сохранятся). |
| `Failed to start the agentcell VM` | Прочитайте вывод `colima` выше. Попробуйте `agentcell --vm-stop` и запустите снова. |
| `Could not check the agentcell VM mounts` | Выполните `agentcell --vm-stop` и запустите снова. |
| `Another agentcell is starting the VM, waiting for it...` | Это нормально: два запуска одновременно, второй ждёт, пока первый поднимет VM. |
| `Waited 5 minutes for another agentcell` | Замок `~/.config/agentcell/vm.lock` остался от аварийно завершённого запуска. Если других запусков нет, удалите его: `rm -rf ~/.config/agentcell/vm.lock`. |
| `Unknown setting '...'` / `Bad line in ...` | В конфиге допустимы только перечисленные ключи, формат `КЛЮЧ=значение`, без пробелов вокруг `=` и без кавычек. |
| `PROJECT_DIR must be an absolute path` / `PROJECT_DIR does not exist` | Укажите существующую папку полным путём (`/Users/...`). |
| `BLOCK_HOST_ACCESS is ignored since v0.3.0` | Удалите строку из конфига (установщик обычно сам её закомментирует): теперь доступ к Маку задаёт `HOST_ACCESS`. |
| `AGENTCELL_ALLOW_ANY_DIR is ignored since v0.3.0` | Переменная не действует. Запускайте `agentcell` из папки проекта. |
| `AGENTCELL_STATE ... must not ...` | Хранилища видны агенту: выберите для них отдельную папку или уберите переменную. |
| `... works only on macOS` | Команды `--vm-*` есть только на macOS: на Linux VM нет. |

### Вход и хранилища проектов

| Сообщение или симптом | Что делать |
|---|---|
| `This project has no Claude login yet: sign in here, or run 'agentcell --login' once for all projects.` | Подсказка, не ошибка: общего входа нет. Выполните `agentcell --login` или войдите в самой сессии. |
| `--login needs a terminal.` | Запустите `agentcell --login` в обычном терминале, не из скрипта или пайпа. |
| `Claude did not issue a token. Nothing was changed.` | Прочитайте вывод выше, проверьте интернет и повторите. |
| `This does not look like a token (sk-ant-oat...). Nothing was changed.` | Скопируйте токен целиком и повторите `agentcell --login`. |
| `Expected a project name from 'agentcell --projects', got '...'` | `--project-rm` принимает имя хранилища из `agentcell --projects`, а не путь. |
| `There is no project '...'. See: agentcell --projects` | Такого хранилища нет. |
| `An agentcell session is still using this data. Finish it and repeat the command.` | Завершите сессию этого проекта, а для `--old-data-rm` — все сессии agentcell. |
| `There is no old data in ...` | Данных от версий до v0.5.0 нет, удалять нечего. |
| `Could not ask Colima whether the VM is running. Nothing was deleted.` | Проверьте, что `colima list` работает, и повторите команду. |
| `Could not ask Docker about running sessions. Nothing was deleted.` | Проверьте, что Docker отвечает (на macOS — `agentcell --vm-status`), и повторите. |
| `'...' is a symbolic link, refusing to use it.` | agentcell не создаёт ссылок в папке хранилищ. Удалите ссылку командой из сообщения. |
| `No terminal to ask for confirmation.` | `--project-rm` и `--old-data-rm` спрашивают подтверждение: запустите в терминале. |
| `This project has kubeconfig files with credentials, and the agent can read them` | Предупреждение: [что значит](#что-значит-предупреждение-о-kubeconfig). |

### Запуск из папки

| Сообщение или симптом | Что делать |
|---|---|
| `... is too wide: ...` | Это домашняя папка, `/` или папка с ключами. Перейдите в папку проекта или создайте отдельную, например `~/src/my-task`. |
| `EMERGENCY MODE: AGENTCELL DOES NOT PROTECT YOU` | В конфиге `ALLOW_WIDE_DIR=True`, и открыта домашняя папка или папка с ключами. Прочитайте [«Аварийный режим»](SECURITY.md#аварийный-режим) и выключите его. |
| `Not confirmed. Nothing was started.` | В аварийном режиме нужно ввести `I understand` целиком. Лучше выключите режим. |
| `Emergency mode needs a terminal to confirm it.` | В аварийном режиме нельзя запускать из cron и пайпа. |
| `... is too wide: it overlaps '...' (agentcell's own data)` | Папка пересекается с конфигом agentcell или хранилищами, где лежат токен входа и данные всех проектов. Перейдите в папку проекта. |
| `Folder '...' is not inside any PROJECT_DIR` | Допишите папку в конфиг и выполните `agentcell --vm-apply`. |
| `... is inside PROJECT_DIR ..., but the path is written differently` | `cd` в папку, набрав путь так же, как в конфиге (регистр букв, без `/System/Volumes/Data`). |
| `... is a PROJECT_DIR root without .git: the agent will see every folder inside it` | Предупреждение. Чтобы агент видел один проект, перейдите в папку этого проекта. |
| `... has a .ssh or .kube folder inside: the agent will see it` | Предупреждение. Это похоже на копию домашней папки: перейдите в папку проекта. |
| `Files that can run code on your computer changed` | Проверьте перечисленные файлы до того, как запускать git, make или редактор в этой папке. |

### Сеть

| Сообщение или симптом | Что делать |
|---|---|
| `Could not set the network rules in the agentcell VM` | Правила не встали, поэтому запуск отменён; причина и совет напечатаны ниже. Обычно помогает `agentcell --vm-stop` и новый запуск. Если в причине `Installing ipset`, проверьте интернет; если `DNS rules` — уберите имена из списков; если `DNS names need the dnsmasq` или `The DNS server for containers does not work in the VM` — уберите имена из списков, а в `whitelist` ещё задайте `NET_DNS=open`; если `NET_DNS=strict needs Docker to run as docker.service` — задайте `NET_DNS=open`. |
| `... but the VM no longer has this address` | Адрес VM сменился после обновления (macOS, brew, Colima или Lima), DNS в VM не работает. Пересоздайте VM: [после обновления macOS или brew](#после-обновления-macos-или-brew-agentcell-перестал-запускаться). |
| `NET_DENY=... would block Claude itself` | Запрет накрывает адреса или имя Claude. Сузьте или уберите его. |
| `... has a bad value` (или `bad IPv4`, `bad IPv6`, `not a URL`) | В `NET_DENY` и `NET_ALLOW` допустимы адреса и подсети IPv4 и IPv6 и DNS-имена с точкой: без `*.`, `https://` и порта. |
| `... is a name of the VM itself` | Имена `*.docker.internal`, `*.lima.internal`, `*.colima.internal` в списках не действуют: доступ к Маку задаётся `HOST_ACCESS`. |
| `A test container could not reach https://api.anthropic.com` | Предупреждение после `--vm-apply`: нет интернета или ограничения сети мешают Claude. |
| `NET_DNS must be strict or open, got '...'` | Исправьте значение в конфиге. |
| `NET_ALLOW has only addresses: containers cannot look up the names of these services.` | Предупреждение: добавьте имена в `NET_ALLOW` или запишите `NET_DNS=strict` (оставить так) либо `NET_DNS=open`. |
| `NET_ALLOW is used only with NET_MODE=whitelist` | Предупреждение: в `blacklist` `NET_ALLOW` не действует. |
| `Network settings are not supported on Linux yet` | Уберите сетевые ключи из конфига. |
| В контейнере не резолвится имя | Оно или его родительское имя есть в `NET_DENY`, либо это `whitelist` и имени нет в `NET_ALLOW` ([подробнее](#почему-имя-не-находится-в-whitelist)). После изменения списков поды kind видят новое через 30 секунд. |
| Из контейнера не открывается сервис на Маке | С v0.3.0 он закрыт по умолчанию: добавьте `HOST_ACCESS=<порт>` в конфиг. |

### Плагин kind

Ошибки плагина (`AGENTCELL_KIND_ADMIN=1 is not allowed`, `kind cluster '...' is not in the
agentcell VM` и другие) разобраны в разделе
[«Частые проблемы» плагина kind](plugins/kind.md#частые-проблемы).

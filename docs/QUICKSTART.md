# Быстрый старт

## 1. Требования

- macOS 13+ на Apple Silicon (Intel не проверялся) или Linux с Docker (проверено на
  Ubuntu 26.04 arm64). На Linux нет собственной VM, защита слабее: см. [SECURITY.md](SECURITY.md).
- macOS: Homebrew и `brew install colima docker` (для плагина kind ещё `brew install kind`).
  Запускать `colima start` не нужно: у agentcell своя VM, её создаст установка.
- Ubuntu/Debian: `sudo apt install docker.io` и ваш пользователь в группе `docker`
  (`sudo usermod -aG docker $USER`, затем выйти из системы и войти снова). Пакет
  `docker-buildx` по желанию: без него сборка идёт старым сборщиком с предупреждением
  `DEPRECATED`, но работает.
- Память под VM agentcell (по умолчанию 6 ГиБ) и 10–20 ГБ свободного диска.
- Аккаунт Claude с подпиской Pro/Max **или** API-ключ из Anthropic Console.

sudo не нужен ни на одном шаге; под root скрипты не запускаются.

## 2. Установка и обновление

Из папки репозитория:

```bash
./scripts/install.sh
```

Скрипт сначала проверяет окружение и, если что-то не так, перечисляет все проблемы разом,
ничего не меняя. Только проверка: `./scripts/install.sh --check`. Проверяется:

- macOS 13+, установлены Colima и Docker CLI;
- `docker` — это Docker CLI, а не обёртка podman (с ней не работает `--context`);
- в `~/.docker/config.json` нет `credsStore`, для которого не установлена программа (частый
  след удалённого Docker Desktop: из-за него docker не скачивает образы);
- предупреждения: старая Colima, заданный `DOCKER_HOST`, мало памяти или диска. Другие VM и
  Docker на Маке (Colima `default`, podman, Docker Desktop) agentcell не мешают: он лишь
  сообщит, что они тоже занимают память.

**Первая установка на macOS** спрашивает папки, где лежат ваши проекты, и память VM, затем
создаёт конфиг `~/.config/agentcell/config` (то же, если конфиг есть, но папок в нём нет). Только эти папки (и хранилище agentcell) видит VM,
и только внутри них можно запускать `agentcell`. Обычно хватает одной папки со всеми
проектами. Без вопросов: `./scripts/install.sh --project-dir ~/src --vm-memory 4` (флаг
`--project-dir` можно повторять). Дальше скрипт создаёт VM Colima `agentcell` (первый раз
несколько минут), собирает в ней образ и ставит команду `~/bin/agentcell`. Ваш текущий
docker-контекст не меняется. При первой сборке macOS может спросить пароль, чтобы
`docker-credential-osxkeychain` прочитал связку ключей: это docker, выберите «Разрешать всегда».

**Обновление с любой версии** — та же команда. Вход в аккаунт и настройки сохраняются.

- С v0.2.x: образ пересобирается с последним Claude Code (конкретная версия:
  `CLAUDE_CODE_VERSION=x.y.z ./scripts/install.sh`); VM не перезапускается, если конфиг не
  менялся.
- С v0.1.0: скрипт спросит папки проектов (раньше конфига не было) и предложит удалить
  старый образ из Colima `default`, если она запущена (иначе подскажет команду). Главное отличие v0.2: `agentcell` запускается только
  внутри папок из конфига, из других мест будет отказ с готовой строкой для конфига.

На Linux конфиг не нужен: скрипт собирает образ и ставит команду. Если `~/bin` не было, на
Ubuntu он попадёт в `PATH` при следующем входе в систему (до этого — полный путь
`~/bin/agentcell` или строка из подсказки установщика).

### Плагины (необязательно)

Плагины добавляют возможности, нужные не всем (сейчас один: [kind](plugins/kind.md), доступ
агента к локальному kind-кластеру, только macOS). Они ставятся при установке:

```bash
./scripts/install.sh --with kind     # поставить плагин и пересобрать образ
./scripts/install.sh --without kind  # убрать плагин
```

Установленный плагин остаётся в системе, повторная установка без `--with` его не удаляет, а
обновляет. Каждый плагин включается в сессии своими переменными. Правила и список:
[PLUGINS.md](PLUGINS.md).

### Если `~/bin` не в `PATH`

Скрипт напечатает команду, которую нужно выполнить. Для zsh (macOS):

```bash
echo 'export PATH="$HOME/bin:$PATH"' >> ~/.zshrc && source ~/.zshrc
```

Команду можно положить в другое место: `BIN_DIR=/путь ./scripts/install.sh`.

## 3. Первый запуск и вход

```bash
cd ~/путь/к/проекту
agentcell
```

**Вариант А — подписка (Pro/Max).** Claude Code предложит войти. Откройте выданную ссылку
в браузере на своём компьютере, подтвердите вход и вставьте полученный код в терминал.
Вход сохранится в хранилище и будет общим для всех проектов. Если хотите работать по
подписке, не экспортируйте `ANTHROPIC_API_KEY` на хосте.

**Вариант Б — API-ключ (оплата за токены).** Экспортируйте ключ перед запуском:

```bash
export ANTHROPIC_API_KEY=sk-ant-...
agentcell
```

## 4. Повседневное использование

```bash
agentcell                                           # интерактивная сессия в текущей папке
agentcell -p "прогони тесты и исправь падающие"     # одна задача без диалога
agentcell --shell                                   # bash внутри контейнера
```

Все остальные флаги уходят в `claude` как есть. Список флагов: `agentcell --help`.

`--shell` пригодится, чтобы один раз настроить `git config user.name` и `user.email`:
настройки сохранятся в хранилище.

### Параллельная работа

Можно открывать сколько угодно сессий `agentcell` одновременно, в том числе в одной папке, а
остановленная VM при одновременном запуске поднимается один раз. Обычный `docker compose` и
другие проекты в вашей Colima `default` работают как раньше и не мешают agentcell: у него своя
VM и свой docker-контекст (`colima-agentcell`), а ваш текущий контекст не меняется.

### VM agentcell (macOS)

VM стартует сама при первом запуске после перезагрузки Мака (обычно до минуты) и работает,
пока вы её не остановите.

```bash
agentcell --vm-status    # запущена ли VM, какие папки она видит, что в ней работает
agentcell --vm-stop      # остановить и освободить память
agentcell --vm-apply     # применить изменённый конфиг (VM перезапустится)
```

**Новая папка проектов.** Допишите строку `PROJECT_DIR=...` в конфиг и выполните
`agentcell --vm-apply`. Пока в VM работают сессии agentcell, команда откажется: завершите
их. То же — после изменения ресурсов VM (`VM_CPU`, `VM_MEMORY`, `VM_DISK`).

### Работа без подтверждений

Контейнер ограничивает агента одной папкой, поэтому режим без запросов разрешений
относительно безопасен. Он включается флагом Claude Code (точное имя проверьте в
`agentcell --help`):

```bash
agentcell --dangerously-skip-permissions
agentcell --dangerously-skip-permissions -p "задача"   # из скрипта или cron
```

Запуск без терминала (cron, пайпы) поддерживается: терминал подключается, только если он есть.
В `cron` задайте полный `PATH`: на macOS `colima` и `docker` лежат в `/opt/homebrew/bin` или
`/usr/local/bin`, и без этого скрипт их не найдёт.
Перед таким режимом прочитайте [SECURITY.md](SECURITY.md).

### Переменные окружения

| Переменная | Что делает | По умолчанию |
|---|---|---|
| `AGENTCELL_IMAGE` | имя Docker-образа | `agentcell` |
| `AGENTCELL_STATE` | папка хранилища на хосте | `~/.config/agentcell/state` |
| `AGENTCELL_ALLOW_ANY_DIR=1` | только Linux: разрешить запуск из `~` и `/` | выключено |
| `ANTHROPIC_API_KEY` | API-ключ, передаётся в контейнер | не задан |

### Конфиг (macOS)

`~/.config/agentcell/config`, формат `КЛЮЧ=значение` без кавычек:

| Ключ | Что делает | По умолчанию |
|---|---|---|
| `PROJECT_DIR` | папка проектов, видимая VM; можно несколько строк | нет, обязательно |
| `VM_CPU` | процессоров у VM | `4` |
| `VM_MEMORY` | память VM, ГиБ | `6` |
| `VM_DISK` | диск VM, ГиБ (только увеличивать) | `60` |
| `BLOCK_HOST_ACCESS` | `1` — закрыть контейнерам доступ к сервисам на localhost вашего Мака (см. [SECURITY.md](SECURITY.md)); после изменения `agentcell --vm-apply` | `0` |

Переменные плагинов (например, `AGENTCELL_KIND_CLUSTER`) и их настройки описаны в документах
плагинов. Папки `PROJECT_DIR` не должны пересекаться ни друг с другом, ни с хранилищем. Colima сравнивает
пути как обычные строки, поэтому `~/src` и `~/src2` она уже считает пересекающимися:
перечислите внешнюю папку или переименуйте одну из них.

## 5. Плагины

Плагин ставится при установке (раздел 2) и включается в сессии своими переменными
окружения; без них он ничего не делает. Подробности и правила: [PLUGINS.md](PLUGINS.md).

| Плагин | Что даёт | Документ |
|---|---|---|
| `kind` | агент работает с одним локальным kind-кластером (macOS) | [plugins/kind.md](plugins/kind.md) |

Настройки плагина лежат в `~/.config/agentcell/plugins/<имя>/config`. Повторная установка их
не перезаписывает, `--without` удаляет вместе с плагином.

## 6. Частые проблемы

| Сообщение или симптом | Что делать |
|---|---|
| `Docker is not available` (Linux) | `sudo systemctl start docker` и проверьте, что вы в группе `docker`. |
| `Colima is not installed` / `Docker CLI is not installed` | `brew install colima docker`. |
| `The 'docker' command is not Docker CLI` | `docker` в `PATH` — обёртка podman. Установите `brew install docker` и сделайте так, чтобы `/opt/homebrew/bin` шёл в `PATH` раньше обёртки. |
| `... uses "credsStore": "...", but docker-credential-... is not installed` | Уберите строку `credsStore` из `~/.docker/config.json` (обычно осталась от Docker Desktop) или поставьте нужную программу. |
| `Do not run this script as root or with sudo` | Запустите скрипт от своего пользователя, без `sudo`. |
| `Config not found` / `No PROJECT_DIR` | Запустите `./scripts/install.sh` в терминале: он спросит папки проектов (или передайте `--project-dir <папка>`). |
| `The agentcell VM does not exist` | Запустите `./scripts/install.sh`. |
| `Folders '...' overlap` | Папки из `PROJECT_DIR` (или хранилище) пересекаются, в том числе как начало пути: `~/src` и `~/src2`. Оставьте одну папку или переименуйте. |
| `The config was changed after the VM was set up` | `agentcell --vm-apply`. |
| `Folder '...' is not inside any PROJECT_DIR` | Допишите папку в конфиг и выполните `agentcell --vm-apply`. |
| `The agentcell VM can see your home folder` | VM настроена не тем способом. Пересоздайте её: `colima delete --profile agentcell`, затем `./scripts/install.sh` (конфиг, плагины и вход сохранятся). |
| `agentcell sessions are running in the VM` | Завершите сессии agentcell и повторите команду. |
| `Image 'agentcell' not found` | Выполните `./scripts/install.sh`. |
| `DeadlineExceeded` при сборке образа | Так падала сборка в v0.2.0–v0.2.1, пока macOS ждала ответа в окне доступа docker к связке ключей. Установщик v0.2.2 сначала скачивает базовый образ отдельно и с повторами; если ошибка всё же есть, повторите `./scripts/install.sh`. |
| macOS просит пароль для `docker-credential-osxkeychain` | Это docker просит доступ к связке ключей (там он хранит данные входа в реестры), а не agentcell. Нажмите «Разрешать всегда». |
| `Could not block container access to your Mac` | Не удалось поставить правило межсетевого экрана в VM. Поставьте `BLOCK_HOST_ACCESS=0` в конфиге и выполните `agentcell --vm-apply`; если нужна опция, сообщите об ошибке. |
| `Another agentcell is starting the VM, waiting for it...` | Это нормально: два запуска одновременно, второй ждёт, пока первый поднимет VM. |
| `Waited 5 minutes for another agentcell` | Замок `~/.config/agentcell/vm.lock` остался от аварийно завершённого запуска. Если других запусков нет, удалите его: `rmdir ~/.config/agentcell/vm.lock`. |
| `Refusing to mount ...` (Linux) | Вы запустили из `~` или `/`. Перейдите в папку проекта. Если это осознанно — `AGENTCELL_ALLOW_ANY_DIR=1`. |
| `Plugin '...' supports only: ...` | Плагин не поддерживает вашу систему (например, kind только на macOS). |
| `Plugins '...' and '...' cannot be used together` | Два установленных плагина конфликтуют. Уберите один: `./scripts/install.sh --without <имя>`. |
| `Unknown plugin '...'` | Такого плагина нет в `plugins/`. |
| Проблемы конкретного плагина | См. таблицу «Частые проблемы» в его документе, например [plugins/kind.md](plugins/kind.md). |
| Не получается войти | Удалите хранилище и повторите вход: `rm -rf ~/.config/agentcell/state`. |

Проверить, что VM agentcell не видит домашнюю папку (macOS):

```bash
colima ssh --profile agentcell -- grep /Users /proc/mounts   # только PROJECT_DIR и хранилище
```

Команда `ls /Users/$USER` внутри VM тоже уместна, но после удаления папки из конфига там может
остаться пустой каталог с её именем: он не смонтирован и ничего не содержит.

## 7. Удаление

```bash
./scripts/uninstall.sh                 # всё, включая вход в аккаунт
./scripts/uninstall.sh --keep-state    # всё, кроме хранилища (для переустановки)
./scripts/uninstall.sh --plugin kind   # только плагин kind
```

Скрипт работает для любой версии, показывает, что удалит, и ждёт подтверждения. Что он
удаляет и чего не трогает: [UNINSTALL.md](UNINSTALL.md).

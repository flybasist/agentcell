# Удаление agentcell

Из папки репозитория, для любой установленной версии (v0.1.0, v0.2.x):

```bash
./scripts/uninstall.sh                 # всё, включая вход в аккаунт Claude
./scripts/uninstall.sh --keep-state    # всё, кроме хранилища: для переустановки без нового входа
./scripts/uninstall.sh --plugin kind   # только плагин kind, agentcell остаётся
```

Скрипт сначала показывает точный список того, что нашёл и удалит, и что оставит, и ждёт
подтверждения (`--yes` — без вопроса, для скриптов). sudo не нужен. Если работают сессии
agentcell, он откажется: завершите их. Если ставили v0.1.0–v0.2.1 с нестандартным `BIN_DIR`,
укажите его: `BIN_DIR=<папка> ./scripts/uninstall.sh` (для v0.2.2 путь записан при установке).

## Что удаляется

Только то, что поставил agentcell и что скрипт опознаёт наверняка:

| Что | Как опознаётся |
|---|---|
| VM Colima `agentcell` со всем содержимым: образ, кластеры kind в ней, диск данных; её docker-контекст `colima-agentcell` | имя профиля |
| Команда `agentcell` (`~/bin/agentcell`, путь из записи установщика, `BIN_DIR` или первая в `PATH`) | файл действительно скрипт agentcell; чужой файл с тем же именем остаётся |
| Папка `~/.config/agentcell`: конфиг, плагины и их настройки, служебные файлы, хранилище (с `--keep-state` хранилище остаётся) | папка agentcell |
| macOS: образ `agentcell` от v0.1.0 в других docker-контекстах (обычно Colima `default`). Linux: образ `agentcell` | точка входа `claude`; проверяются только работающие локальные контексты, остальные скрипт перечислит с командой для удаления |

С `--plugin kind`: файлы и настройки плагина, образ пересобирается без kubectl
(`./scripts/install.sh --without kind`), удаляются kubeconfig агента
(`<хранилище>/.kube/agentcell-*.config`). Ваши кластеры kind остаются: вы создавали их сами,
скрипт покажет команду для их удаления.

## Что не трогается

Скрипт это перечислит; удалите сами, если нужно:

- пакеты Homebrew: `brew uninstall kind`, `brew uninstall colima docker` (только если Colima и
  Docker не нужны для другой работы);
- строку `export PATH="$HOME/bin:$PATH"` в `~/.zshrc`, если добавляли её ради agentcell;
- кластеры kind, созданные не в VM agentcell (без `DOCKER_CONTEXT=colima-agentcell`): найти
  `kind get clusters`, удалить `kind delete cluster --name <кластер>`;
- хранилище вне `~/.config/agentcell` (`AGENTCELL_STATE`);
- `~/.kube`, другие профили Colima, папку репозитория;
- на Linux — базовый образ `node:24`: его скачивает установщик, но им могут пользоваться и
  другие проекты (`docker rmi node:24`, если не нужен). На macOS он лежит в VM agentcell и
  удаляется вместе с ней.

## Переустановка с нуля

```bash
./scripts/uninstall.sh --keep-state
./scripts/install.sh
```

`--keep-state` удаляет и конфиг, и плагины: установщик заново спросит папки проектов, плагины
поставьте снова (`./scripts/install.sh --with kind`). Входить в аккаунт заново не нужно.

Если нужно только пересоздать VM (например, при ошибке `The agentcell VM can see your home
folder`), удалять всё не нужно: `colima delete --profile agentcell`, затем
`./scripts/install.sh` — конфиг, плагины и вход сохранятся.

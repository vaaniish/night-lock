#!/bin/bash
set -euo pipefail
project_dir="$(cd -- "$(dirname -- "$0")" && pwd)"
app_path='/Library/Application Support/NightLock/NightLock.app'
if [ ! -d "$app_path" ]; then
    printf 'Сначала запустите TestStop.command: он установит приложение без блокировки.\n'
    read -r
    exit 1
fi
/usr/bin/python3 -I '/Library/Application Support/NightLock/manage.py' request-permissions
printf '\nРазрешите NightLock в «Конфиденциальность и безопасность → Универсальный доступ».\nТерминалу и другим приложениям доступ для NightLock не нужен.\nНажмите Enter после изменения настроек.\n'
read -r
if /usr/bin/python3 -I '/Library/Application Support/NightLock/manage.py' check-permissions; then
    printf 'Проверка фильтра прошла. Клавиатура сейчас не блокируется.\n'
else
    printf 'Фильтр ещё недоступен. Защитный тест и постоянный режим не будут включены.\n'
fi
read -r

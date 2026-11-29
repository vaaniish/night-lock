#!/bin/bash
set -euo pipefail
support='/Library/Application Support/NightLock'
app_path="$support/NightLock.app"
if [[ ! -d $app_path || ! -x $support/python/bin/python3 ]]; then
    printf 'Сначала запустите Update.command, чтобы установить NightLock без блокировки.\n'
    read -r
    exit 1
fi
"$support/python/bin/python3" -I "$support/manage.py" request-permissions
printf '\nРазрешите NightLock в «Конфиденциальность и безопасность → Универсальный доступ».\nТерминалу и другим приложениям доступ для NightLock не нужен.\nНажмите Enter после изменения настроек.\n'
read -r
if "$support/python/bin/python3" -I "$support/manage.py" check-permissions; then
    printf 'Проверка фильтра прошла. Клавиатура сейчас не блокируется.\n'
else
    printf 'Фильтр ещё недоступен. Защитный тест и постоянный режим не будут включены.\n'
fi
read -r

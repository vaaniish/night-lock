#!/bin/bash
set -euo pipefail
project_dir="$(cd -- "$(dirname -- "$0")" && pwd)"
cd "$project_dir"
trap 'printf "\nОбновление не завершено. Защита не запускалась.\nНажмите Enter, чтобы закрыть окно.\n"; read -r' ERR
printf 'NightLock: установка исправлений БЕЗ запуска блокировки.\nКлавиатура и сон не затрагиваются. Защита останется выключенной.\nПароль администратора вводится только здесь, в Терминале.\n\n'
if [[ ! -d $project_dir/build/NightLock.app || ! -x $project_dir/build/python/bin/python3 ]]; then
    bash "$project_dir/build.sh"
fi
if [ -d '/Library/Application Support/NightLock' ]; then
    sudo /usr/bin/python3 "$project_dir/manage.py" update
else
    sudo /usr/bin/python3 "$project_dir/manage.py" install --target-uid "$(/usr/bin/id -u)"
fi
sudo /usr/bin/python3 "$project_dir/manage.py" status
/usr/bin/open -n '/Library/Application Support/NightLock/NightLock.app'
printf '\nИсправления установлены. Ожидается paused=true, все jobs=false.\nТесты и постоянная защита НЕ запускались.\nНажмите Enter, чтобы закрыть окно.\n'
read -r

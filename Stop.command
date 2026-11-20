#!/bin/bash
set -euo pipefail
project_dir="$(cd -- "$(dirname -- "$0")" && pwd)"
printf 'NightLock: полное отключение защиты и автозапуска.\nПароль администратора вводится только в Терминале.\n'
sudo /usr/bin/python3 "$project_dir/manage.py" stop --target-uid "$(/usr/bin/id -u)"
sudo /usr/bin/python3 "$project_dir/manage.py" status
printf '\nНажмите Enter, чтобы закрыть окно.\n'
read -r

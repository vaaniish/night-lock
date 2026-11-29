#!/bin/bash
set -euo pipefail
project_dir="$(cd -- "$(dirname -- "$0")" && pwd)"
cd "$project_dir"
trap 'printf "\nТест не запущен или остановлен с ошибкой. Сообщение выше поможет её исправить.\nНажмите Enter, чтобы закрыть окно.\n"; read -r' ERR
printf 'NightLock: полный тест защиты на 60 секунд.\nНа весь экран: «15 минут», ввод кода и «Полностью отключить защиту».\nКлавиатура и сочетания клавиш блокируются; цифры и Backspace работают только в поле кода.\nБез продления через 20 секунд запрашивается сон.\nНезависимый процесс остановит тест через 60 секунд.\nПароль администратора вводится только здесь, в Терминале.\n\n'
if [[ ! -d $project_dir/build/NightLock.app || ! -x $project_dir/build/python/bin/python3 ]]; then
    bash "$project_dir/build.sh"
fi
if [ -d '/Library/Application Support/NightLock' ]; then
    sudo /usr/bin/python3 "$project_dir/manage.py" update
else
    sudo /usr/bin/python3 "$project_dir/manage.py" install --target-uid "$(/usr/bin/id -u)"
fi
app_path='/Library/Application Support/NightLock/NightLock.app'
if /usr/bin/python3 "$project_dir/manage.py" check-permissions; then
    printf '\nРазрешение NightLock уже есть. Сохраните файлы и нажмите Enter для полного теста.\n'
    read -r
else
    /usr/bin/open -n "$app_path" --args --permissions
    /usr/bin/open 'x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility'
    printf '\nРазрешите именно NightLock в «Универсальном доступе».\nЕсли NightLock ещё нет в списке, нажмите «+», затем Command-Shift-G и вставьте путь:\n%s\nПри запросе «Мониторинг ввода» разрешите NightLock и там.\n\nСохраните файлы. Нажмите Enter, когда разрешение выдано и можно начать тест.\n' "$app_path"
    while true; do
        read -r
        if /usr/bin/python3 "$project_dir/manage.py" check-permissions; then
            break
        fi
        /usr/bin/open -R "$app_path"
        /usr/bin/open 'x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility'
        printf '\nТест пока не начнётся. Добавьте NightLock из открытой папки в «Универсальный доступ» и включите переключатель.\nЕсли запись NightLock уже есть, выключите и включите её снова.\nЗатем вернитесь сюда и нажмите Enter для повторной проверки и запуска теста.\n'
    done
fi
sudo /usr/bin/python3 "$project_dir/manage.py" test --mode shield --duration 60
printf '\nНажмите «Полностью отключить защиту» в полноэкранном окне.\nПосле остановки вернитесь сюда и нажмите Enter для проверки.\n'
read -r
sleep 2
sudo /usr/bin/python3 "$project_dir/manage.py" status
printf '\nОжидается paused=true и все jobs=false.\nНажмите Enter, чтобы закрыть окно.\n'
read -r

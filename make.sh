#!/usr/bin/env bash
#
# make_bootimage.sh
# При появлении файлов BOOT.bin, image.bin и boot.scr в указанной папке:
#   1) считает md5sum каждого файла
#   2) создаёт README.txt (проект, ревизия, список изменений, baudrate, gain, md5, размеры,
#      дата сборки, дата изменения image.bin)
#   3) упаковывает BOOT.bin, image.bin, boot.scr и README.txt в архив bootimage.zip
#
# Использование:
#   ./make_bootimage.sh /путь/к/папке          — одноразовая обработка (если файлы уже лежат)
#   ./make_bootimage.sh /путь/к/папке --watch  — следить за папкой и обрабатывать при появлении файлов
#
# Для режима --watch нужен пакет inotify-tools:
#   sudo apt install inotify-tools

set -euo pipefail

DIR="${1:-.}"
MODE="${2:-once}"

# абсолютный путь — чтобы повторные вызовы process() в режиме --watch не ломались
DIR="$(cd "$DIR" && pwd)"

BOOT_FILE="BOOT.bin"
IMAGE_FILE="image.bin"
SCR_FILE="boot.scr"
README_FILE="README.txt"
ZIP_NAME="bootimage.zip"

# Файлы, которые должны попасть в архив (кроме README.txt)
PAYLOAD_FILES=("$BOOT_FILE" "$IMAGE_FILE" "$SCR_FILE")

# Описания файлов для README
declare -A FILE_DESC=(
    ["$BOOT_FILE"]="загрузочный образ"
    ["$IMAGE_FILE"]="образ прошивки"
    ["$SCR_FILE"]="скрипт загрузки U-Boot"
)

# --- Выбор проекта -----------------------------------------------------------
PROJECT=""
echo "Выберите проект:"
PS3="Введите номер (1 или 2): "
select choice in "OFDM" "BOC"; do
    case "$choice" in
        OFDM|BOC)
            PROJECT="$choice"
            break
            ;;
        *)
            echo "Неверный выбор, введите 1 или 2."
            ;;
    esac
done
echo "Выбран проект: $PROJECT"
echo

# --- Ввод номера ревизии -----------------------------------------------------
REVISION=""
echo "Введите номер ревизии в формате X.Y.Z (первая ревизия — 1.0.0):"
echo "  X — глобальные изменения"
echo "  Y — изменения в Modbus, изменение функций, влияющих на конечный результат"
echo "  Z — незначительные изменения"
while [[ -z "$REVISION" ]]; do
    read -r -p "Ревизия [1.0.0]: " REVISION
    REVISION="${REVISION:-1.0.0}"
    if [[ ! "$REVISION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo "Неверный формат. Ожидается три числа через точку, например 1.0.0 или 2.3.11."
        REVISION=""
    fi
done
echo "Выбрана ревизия: $REVISION"
echo

# --- Описание изменений в ревизии --------------------------------------------
CHANGES=()
while true; do
    CHANGES=()
    echo "Опишите изменения в ревизии $REVISION — по одному за раз."
    while true; do
        n=$(( ${#CHANGES[@]} + 1 ))
        change=""
        while [[ -z "$change" ]]; do
            read -e -r -p "Изменение $n: " change
            # убираем пробелы по краям
            change="${change#"${change%%[![:space:]]*}"}"
            change="${change%"${change##*[![:space:]]}"}"
            if [[ -z "$change" ]]; then
                echo "Описание не может быть пустым."
            fi
        done
        CHANGES+=("$change")

        echo "  1) Описать следующее изменение"
        echo "  2) Все изменения описаны — продолжить"
        ans=""
        while [[ "$ans" != "1" && "$ans" != "2" ]]; do
            read -r -p "Введите номер (1 или 2): " ans
            if [[ "$ans" != "1" && "$ans" != "2" ]]; then
                echo "Неверный выбор, введите 1 или 2."
            fi
        done
        [[ "$ans" == "2" ]] && break
    done

    echo
    echo "Изменения в ревизии $REVISION:"
    for i in "${!CHANGES[@]}"; do
        printf '  %d. %s\n' "$(( i + 1 ))" "${CHANGES[$i]}"
    done
    echo "  1) Всё верно — продолжить"
    echo "  2) Ввести изменения заново"
    ans=""
    while [[ "$ans" != "1" && "$ans" != "2" ]]; do
        read -r -p "Введите номер (1 или 2): " ans
        if [[ "$ans" != "1" && "$ans" != "2" ]]; then
            echo "Неверный выбор, введите 1 или 2."
        fi
    done
    [[ "$ans" == "1" ]] && break
    echo
done
echo

# --- Выбор baudrate при запуске ----------------------------------------------
BAUDRATE=""
echo "Выберите baudrate для образа:"
PS3="Введите номер (1 или 2): "
select choice in "9600" "115200"; do
    case "$choice" in
        9600|115200)
            BAUDRATE="$choice"
            break
            ;;
        *)
            echo "Неверный выбор, введите 1 или 2."
            ;;
    esac
done
echo "Выбран baudrate: $BAUDRATE"
echo

# --- Ввод gain вручную -------------------------------------------------------
GAIN=""
while [[ -z "$GAIN" ]]; do
    read -r -p "Введите значение gain: " GAIN
    if [[ -z "$GAIN" ]]; then
        echo "Значение gain не может быть пустым."
    fi
done
echo "Введён gain: $GAIN"
echo
# ----------------------------------------------------------------------------

# Время последнего изменения файла (mtime, «Modified» в свойствах файла).
file_mtime() {
    date -r "$1" '+%Y-%m-%d %H:%M:%S %Z'
}

# Проверка наличия всех нужных файлов в $DIR
all_files_present() {
    local f
    for f in "${PAYLOAD_FILES[@]}"; do
        [[ -f "$DIR/$f" ]] || return 1
    done
    return 0
}

process() {
    cd "$DIR"

    # 0. Проверяем, что все файлы на месте
    local missing=()
    local f
    for f in "${PAYLOAD_FILES[@]}"; do
        [[ -f "$f" ]] || missing+=("$f")
    done
    if (( ${#missing[@]} > 0 )); then
        echo "Ошибка: в $DIR не найдены файлы: ${missing[*]}" >&2
        return 1
    fi

    # 1. Считаем md5 и размеры всех файлов (в отдельный файл не пишем — только в README)
    local -A md5_hash size_bytes
    for f in "${PAYLOAD_FILES[@]}"; do
        md5_hash["$f"]="$(md5sum "$f" | cut -d' ' -f1)"
        size_bytes["$f"]="$(stat -c %s "$f")"
        echo "MD5 ($f): ${md5_hash[$f]}"
    done

    local build_date image_modified
    build_date="$(date '+%Y-%m-%d %H:%M:%S %Z')"
    image_modified="$(file_mtime "$IMAGE_FILE")"
    echo "Дата изменения $IMAGE_FILE: $image_modified"

    # 2. Создаём README.txt со всей информацией
    {
        cat <<EOF
bootimage — загрузочный образ
==============================

Дата сборки          : $build_date
Дата изменения $IMAGE_FILE : $image_modified
Хост                 : $(hostname)
Проект               : $PROJECT
Ревизия              : $REVISION
Baudrate             : $BAUDRATE
Gain                 : $GAIN

Изменения в ревизии $REVISION:
EOF
        for i in "${!CHANGES[@]}"; do
            printf '  %d. %s\n' "$(( i + 1 ))" "${CHANGES[$i]}"
        done

        cat <<EOF

Содержимое архива:
EOF
        for f in "${PAYLOAD_FILES[@]}"; do
            printf '  %-11s — %s, размер %s байт\n' "$f" "${FILE_DESC[$f]}" "${size_bytes[$f]}"
        done
        printf '  %-11s — этот файл\n' "$README_FILE"

        echo
        echo "MD5:"
        for f in "${PAYLOAD_FILES[@]}"; do
            printf '  %-11s : %s\n' "$f" "${md5_hash[$f]}"
        done

        cat <<EOF

Проверка целостности:
  unzip $ZIP_NAME
  md5sum ${PAYLOAD_FILES[*]}   # должно совпасть с MD5 выше
EOF
    } > "$README_FILE"
    echo "README записан в $README_FILE"

    # 3. Создаём zip-архив со всеми файлами и README.txt
    rm -f "$ZIP_NAME"
    zip -j "$ZIP_NAME" "${PAYLOAD_FILES[@]}" "$README_FILE"
    echo "Готово: $DIR/$ZIP_NAME"
}

if [[ "$MODE" == "--watch" ]]; then
    command -v inotifywait >/dev/null 2>&1 || {
        echo "Для режима --watch установите inotify-tools: sudo apt install inotify-tools" >&2
        exit 1
    }
    echo "Слежу за папкой $DIR, жду появления файлов: ${PAYLOAD_FILES[*]} ..."
    inotifywait -m -e close_write -e moved_to --format '%f' "$DIR" | while read -r fname; do
        for f in "${PAYLOAD_FILES[@]}"; do
            if [[ "$fname" == "$f" ]]; then
                echo "Обнаружен $fname"
                if all_files_present; then
                    echo "Все файлы на месте — обрабатываю..."
                    process || true
                else
                    echo "Жду остальные файлы..."
                fi
                break
            fi
        done
    done
else
    process
fi

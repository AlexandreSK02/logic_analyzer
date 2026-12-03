#!/usr/bin/env bash
#
# init_tree.sh - разворачивает скелет репозитория в том каталоге, где лежит сам.
#
#   chmod +x init_tree.sh
#   ./init_tree.sh
#
# Идемпотентен: существующие каталоги и файлы не трогает, ничего не перезаписывает.
# Пустые каталоги помечаются .gitkeep, иначе git их не сохранит.

set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

created=0
skipped=0

mk() {  # mk <путь> [gitkeep]
    if [ -d "$1" ]; then
        printf '  = %s\n' "$1/"
        skipped=$((skipped + 1))
    else
        mkdir -p "$1"
        printf '  + %s/\n' "$1"
        created=$((created + 1))
    fi
    if [ "${2:-}" = "gitkeep" ] && [ ! -e "$1/.gitkeep" ]; then
        : > "$1/.gitkeep"
    fi
}

echo "Разворачиваю структуру в: $ROOT"
echo

# --- каталоги под контролем версий -------------------------------------------
mk fpga/src         gitkeep   # рукописный HDL: .v .sv .vhd .vh .svh
mk fpga/constraints gitkeep   # XDC (обязателен хотя бы один)
mk fpga/ip          gitkeep   # свои упакованные IP: <name>/component.xml
mk fpga/scripts     gitkeep   # adi_env.tcl, system_bd.tcl, system_project.tcl
mk sw/src           gitkeep   # исходники приложения: .c
mk sw/scripts       gitkeep   # build_sw.tcl
mk flasher          gitkeep   # прошивка QSPI с SD: Makefile, sd.bif, flash.cmd
mk device_tree      gitkeep   # gendt.tcl, zynq-qmtech.dtb, u-boot.elf
mk docs             gitkeep   # документация, схемы, инструкции

# --- каталоги, которые пересоздаются при сборке ------------------------------
mk fpga/vivado                # [generated] проект Vivado
mk sw/workspace               # [generated] workspace Vitis
mk build                      # [generated] XSA, .bit, BOOT.BIN, build/sd, логи

# --- субмодули ----------------------------------------------------------------
# deps/ каталогом не создаём: его разворачивает git из .gitmodules.
if [ -f .gitmodules ] && [ -d .git ]; then
    if [ -z "$(ls -A deps/u-boot-xlnx 2>/dev/null)" ] \
    || [ -z "$(ls -A deps/device-tree-xlnx 2>/dev/null)" ]; then
        echo
        echo "  ! субмодули не развёрнуты, тяну (несколько минут)"
        git submodule update --init --recursive
    else
        echo
        echo "  = deps/ (субмодули на месте)"
    fi
fi

# --- .gitignore ---------------------------------------------------------------
if [ -e .gitignore ]; then
    echo
    echo "  = .gitignore (оставлен как есть)"
else
    cat > .gitignore <<'EOF'
# --- генерируемое при сборке ---
/fpga/vivado/
/sw/workspace/
/build/

# --- промежуточные продукты генерации devicetree ---
/device_tree/dt/
/device_tree/xsa_dts/

# --- локальные копии инструментов и старые артефакты ---
/dtc/
/sw/boot/

# --- мусор Vivado/Vitis ---
*.jou
*.log
*.str
.Xil/
vivado*.backup.jou
vivado*.backup.log
hs_err_pid*.log
.metadata/

# --- прочее ---
*.swp
*~
.DS_Store
EOF
    echo
    echo "  + .gitignore"
    created=$((created + 1))
fi

echo
echo "Готово: создано $created, уже существовало $skipped."
echo
echo "Осталось положить на места:"
echo "  Makefile                          — единая точка входа"
echo "  setenv.sh                         — окружение Xilinx"
echo "  README.md"
echo "  fpga/scripts/adi_env.tcl          — заполнить part, project_name, top_module, bd_name"
echo "  fpga/scripts/system_project.tcl"
echo "  fpga/scripts/system_bd.tcl        — только через write_bd_tcl из GUI"
echo "  sw/scripts/build_sw.tcl           — заполнить platform_name, app_name, proc_name"
echo "  fpga/constraints/*.xdc            — без единого .xdc сборка остановится"
echo "  sw/src/*.c                        — без единого .c сборка остановится"
echo
echo "Для прошивки в QSPI (make flasher):"
echo "  flasher/Makefile"
echo "  flasher/sd.bif                    — шаблон образа FSBL + U-Boot"
echo "  flasher/flash.cmd                 — исходник boot.scr"
echo "  device_tree/gendt.tcl             — генерация devicetree из XSA"
echo "  device_tree/zynq-qmtech.dtb       — дерево для U-Boot"
echo "  device_tree/u-boot.elf            — собранный U-Boot (make -C flasher uboot)"

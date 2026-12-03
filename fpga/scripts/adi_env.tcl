###############################################################################
# adi_env.tcl - проверка окружения и общие пути.
# Подключается первым из всех остальных скриптов.
###############################################################################

# --- версия инструмента --------------------------------------------------
# Проект провалидирован только на этой версии. IP в block design прибиты
# к конкретным версиям (например processing_system7:5.5), поэтому сборка
# другой версией Vivado либо упадёт, либо молча даст другой результат.
set REQUIRED_VIVADO_VERSION "2021.1"

set current_version [version -short]
if {[string first $REQUIRED_VIVADO_VERSION $current_version] != 0} {
  return -code error "ERROR: требуется Vivado $REQUIRED_VIVADO_VERSION, найдена $current_version"
}

# --- пути ----------------------------------------------------------------
# ad_hdl_dir  - корень репозитория (на два уровня выше fpga/scripts)
set ad_hdl_dir  [file normalize [file join [file dirname [info script]] ".." ".."]]
set fpga_dir    [file join $ad_hdl_dir fpga]
set build_dir   [file join $ad_hdl_dir build]

file mkdir $build_dir

# --- параметры проекта ---------------------------------------------------
# >>> ЗАПОЛНИТЬ: имя проекта и имя top-модуля.
#     Имя top должно совпадать с именем модуля в fpga/src/*.v
set project_name  "analyzer_git" 
set top_module    "analyzer_wrapper" 
set bd_name       "analyzer" 

# Партномер уже подставлен из твоего вывода get_property PART.
set fpga_part     "xc7z020clg400-2"

set board_part    ""

# Число потоков для synth/impl
set num_jobs      8

puts "INFO: Vivado $current_version, part $fpga_part"
puts "INFO: repo root = $ad_hdl_dir"

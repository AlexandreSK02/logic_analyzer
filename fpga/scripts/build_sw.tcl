###############################################################################
# build_sw.tcl - сборка платформы, приложения, FSBL и BOOT.BIN через XSCT.
#
# Запуск:
#   xsct build_sw.tcl [repo_root]
#
# Workspace пересоздаётся с нуля при каждом запуске - как и проект Vivado.
# Это делает скрипт идемпотентным: повторный запуск не падает на
# "project with given name already exists".
###############################################################################
 
# Корень репозитория: аргумент или вычисляется от расположения скрипта
if {[llength $argv] > 0} {
  set repo [file normalize [lindex $argv 0]]
} else {
  set repo [file normalize [file join [file dirname [info script]] ".." ".."]]
}
 
set build   [file join $repo build]
set sw_dir  [file join $repo sw]
set ws      [file join $sw_dir workspace]
set app_src [file join $sw_dir src]
 
set platform_name "analyzer_plat"
set app_name      "analyzer_app"
set fsbl_name     "analyzer_fsbl"
set proc_name     "ps7_cortexa9_0"
 
#--- входные артефакты --------------------------------------------------------
set xsa_list [glob -nocomplain [file join $build "*.xsa"]]
if {[llength $xsa_list] == 0} {
  puts "ERROR: XSA не найден в $build - сначала выполни make hw"
  exit 1
}
set xsa [lindex $xsa_list 0]
 
set bit_list [glob -nocomplain [file join $build "*.bit"]]
if {[llength $bit_list] == 0} {
  puts "ERROR: битстрим не найден в $build"
  exit 1
}
set bit [lindex $bit_list 0]
 
puts "INFO: XSA = $xsa"
puts "INFO: BIT = $bit"
 
if {![file isdirectory $app_src]} {
  puts "ERROR: не найден каталог с исходниками приложения: $app_src"
  exit 1
}
set c_files [glob -nocomplain [file join $app_src "*.c"]]
if {[llength $c_files] == 0} {
  puts "ERROR: в $app_src нет .c файлов"
  exit 1
}
puts "INFO: app sources: [llength $c_files]"
 
#--- чистый workspace ---------------------------------------------------------
file delete -force $ws
file mkdir $ws
setws $ws
 
#--- платформа ----------------------------------------------------------------
platform create -name $platform_name \
                -hw $xsa \
                -proc $proc_name \
                -os standalone \
                -out $ws
 
# Отдельный домен для FSBL с файловой системой (нужна для загрузки с SD)
domain create -name fsbl_domain -os standalone -proc $proc_name
bsp setlib -name xilffs
 
platform generate
 
#--- приложение ---------------------------------------------------------------
app create -name $app_name \
           -platform $platform_name \
           -domain standalone_domain \
           -template {Empty Application(C)}
 
# Копируем исходники, а не линкуем: симлинк на абсолютный путь
# ломается при переносе репозитория.
importsources -name $app_name -path $app_src
 
app build -name $app_name
 
#--- FSBL ---------------------------------------------------------------------
app create -name $fsbl_name \
           -platform $platform_name \
           -domain fsbl_domain \
           -template {Zynq FSBL}
app config -name $fsbl_name -add define-compiler-symbols FSBL_DEBUG_INFO
app build -name $fsbl_name
 
#--- поиск собранных elf ------------------------------------------------------
# Конфигурация может быть Debug или Release - ищем, а не хардкодим.
proc find_elf {ws name} {
  foreach cfg {Debug Release} {
    set p [file join $ws $name $cfg "${name}.elf"]
    if {[file exists $p]} { return $p }
  }
  set found [glob -nocomplain [file join $ws $name "*" "${name}.elf"]]
  if {[llength $found] > 0} { return [lindex $found 0] }
  return ""
}
 
set fsbl_elf [find_elf $ws $fsbl_name]
set app_elf  [find_elf $ws $app_name]
 
if {$fsbl_elf eq ""} { puts "ERROR: не собран ${fsbl_name}.elf"; exit 1 }
if {$app_elf  eq ""} { puts "ERROR: не собран ${app_name}.elf";  exit 1 }
 
puts "INFO: FSBL = $fsbl_elf"
puts "INFO: APP  = $app_elf"
 
#--- BOOT.BIN -----------------------------------------------------------------
set bif [file join $build boot.bif]
set fh [open $bif w]
puts $fh "the_ROM_image:"
puts $fh "\{"
puts $fh "    \[bootloader\] $fsbl_elf"
puts $fh "    $bit"
puts $fh "    $app_elf"
puts $fh "\}"
close $fh
 
set bootbin [file join $build BOOT.BIN]
if {[catch {exec bootgen -arch zynq -image $bif -w -o $bootbin} result]} {
  puts "ERROR: bootgen failed:\n$result"
  exit 1
}
 
puts "INFO: BOOT.BIN -> $bootbin"
puts "INFO: SW build OK"
exit 0


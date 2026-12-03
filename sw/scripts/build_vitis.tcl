###############################################################################
# build_vitis.tcl - сборка платформы, FSBL и приложения через XSCT.
#
# Запуск:
#   xsct build_vitis.tcl <workspace_dir> <path_to_xsa> <app_src_dir>
#
# Цель Zynq-7000 (xc7z020): процессор ps7_cortexa9_0, FSBL-шаблон "Zynq FSBL".
###############################################################################

if {[llength $argv] < 2} {
  puts "usage: xsct build_vitis.tcl <workspace> <xsa> \[app_src\]"
  exit 1
}

set ws      [file normalize [lindex $argv 0]]
set xsa     [file normalize [lindex $argv 1]]
set app_src [expr {[llength $argv] > 2 ? [file normalize [lindex $argv 2]] : ""}]

if {![file exists $xsa]} {
  puts "ERROR: не найден XSA: $xsa"
  exit 1
}

# >>> ЗАПОЛНИТЬ (при необходимости): имена платформы и приложения.
set platform_name "plat"
set app_name      "app"
set proc_name     "ps7_cortexa9_0"

file mkdir $ws
setws $ws

#--- platform -----------------------------------------------------------------
platform create -name $platform_name -hw $xsa -proc $proc_name -os standalone
platform generate

set domain_name [lindex [domain list] 0]
puts "INFO: domain = standalone_domain"

#--- FSBL ---------------------------------------------------------------------
app create -name fsbl \
           -platform $platform_name \
           -domain standalone_domain \
           -template {Zynq FSBL}
app build -name fsbl

#--- пользовательское приложение ---------------------------------------------
# Если app_src не передан или пуст - собирается только FSBL.
if {$app_src ne "" && [file isdirectory $app_src] && \
    [llength [glob -nocomplain [file join $app_src "*.c"]]] > 0} {

  app create -name $app_name \
             -platform $platform_name \
             -domain standalone_domain \
             -template {Empty Application(C)}

  # >>> ЗАПОЛНИТЬ (при необходимости): если у тебя есть свой linker script,
  #     убери флаг -linker-script, чтобы он не перезатёрся сгенерированным.
  importsources -name $app_name -path $app_src -linker-script

  app build -name $app_name
} else {
  puts "INFO: исходники приложения не найдены в '$app_src', собран только FSBL"
}

puts "INFO: SW build OK"
exit 0

@echo off
rem ============================================================================
rem build.bat - замена Makefile для Windows. Лежит в корне репозитория.
rem
rem   build.bat          то же, что build.bat all
rem   build.bat hw       только Vivado
rem   build.bat sw       только Vitis (нужен готовый XSA)
rem   build.bat all      hw + sw
rem   build.bat clean    удалить всё сгенерированное
rem
rem   
rem ============================================================================

setlocal enabledelayedexpansion

set "ROOT=%~dp0"
if "%ROOT:~-1%"=="\" set "ROOT=%ROOT:~0,-1%"
cd /d "%ROOT%"

set "TARGET=%~1"
if "%TARGET%"=="" set "TARGET=all"

if /i "%TARGET%"=="clean" goto :clean
if /i "%TARGET%"=="hw"    goto :hw
if /i "%TARGET%"=="sw"    goto :sw
if /i "%TARGET%"=="all"   goto :all
if /i "%TARGET%"=="help"  goto :help
echo ERROR: неизвестная цель "%TARGET%"
goto :help

rem ---------------------------------------------------------------------------
:help
echo.
echo   build.bat hw      проект, синтез, имплементация, XSA и битстрим
echo   build.bat sw      платформа, FSBL, приложение, BOOT.BIN
echo   build.bat all     hw + sw
echo   build.bat clean   удалить fpga\vivado, sw\workspace, build
echo.
exit /b 1

rem ---------------------------------------------------------------------------
:clean
echo Удаляю сгенерированное...
if exist "fpga\vivado"  rmdir /s /q "fpga\vivado"
if exist "sw\workspace" rmdir /s /q "sw\workspace"
if exist "build"        rmdir /s /q "build"
del /q vivado*.jou vivado*.log 2>nul
if exist ".Xil" rmdir /s /q ".Xil"
echo Готово.
exit /b 0

rem ---------------------------------------------------------------------------
:all
call :hw || exit /b 1
call :sw || exit /b 1
exit /b 0

rem ---------------------------------------------------------------------------
:hw
where vivado >nul 2>nul
if errorlevel 1 (
    echo ERROR: vivado не в PATH - выполни setenv.bat
    exit /b 1
)
if not exist "build" mkdir "build"

echo === Vivado ===
rem call обязателен: vivado на Windows это vivado.bat
call vivado -mode batch -source "fpga\scripts\system_project.tcl" ^
            -notrace -nojournal -log "build\vivado_build.log"
if errorlevel 1 (
    echo ERROR: Vivado упал, см. build\vivado_build.log
    exit /b 1
)

dir /b "build\*.xsa" >nul 2>nul
if errorlevel 1 (
    echo ERROR: XSA не создан, см. build\vivado_build.log
    exit /b 1
)
echo HW OK
exit /b 0

rem ---------------------------------------------------------------------------
:sw
where xsct >nul 2>nul
if errorlevel 1 (
    echo ERROR: xsct не в PATH - выполни setenv.bat
    exit /b 1
)

dir /b "build\*.xsa" >nul 2>nul
if errorlevel 1 (
    echo XSA не найден, собираю hardware...
    call :hw || exit /b 1
)

echo === Vitis ===
rem xsct тоже .bat, и тоже через call
call xsct "sw\scripts\build_sw.tcl" "%ROOT%" > "build\vitis_build.log" 2>&1
if errorlevel 1 (
    echo ERROR: Vitis упал, см. build\vitis_build.log
    type "build\vitis_build.log" | findstr /i "ERROR"
    exit /b 1
)

if not exist "build\BOOT.BIN" (
    echo ERROR: BOOT.BIN не создан, см. build\vitis_build.log
    exit /b 1
)
echo SW OK - build\BOOT.BIN
exit /b 0

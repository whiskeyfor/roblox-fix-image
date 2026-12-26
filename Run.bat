@echo off
chcp 65001 >nul 2>&1
title roblox-fix-image - tr.rbxcdn.com
cd /d "%~dp0"

REM ============================================================
REM  roblox-fix-image: проверка IPv4 tr.rbxcdn.com, обновление hosts,
REM  сброс DNS-кэша и запуск Roblox.
REM  Просто двойной клик по файлу - всё остальное само.
REM ============================================================

net session >nul 2>&1
if %errorlevel% neq 0 (
    echo [i] Запрашиваю права администратора...
    if "%~1"=="" (
        powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    ) else (
        powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -ArgumentList '%*' -Verb RunAs"
    )
    exit /b
)

echo ============================================================
echo   roblox-fix-image: tr.rbxcdn.com
echo   Проверка IP, обновление hosts, запуск Roblox
echo ============================================================
echo.

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0RobloxFix.ps1" %*

echo.
echo Готово. Нажмите любую клавишу, чтобы закрыть окно...
pause >nul

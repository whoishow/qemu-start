@echo off
setlocal EnableExtensions
chcp 65001 >nul

rem Prefer an explicit path, then the standard Git for Windows locations.
set "BASH="
if defined GIT_BASH if exist "%GIT_BASH%" set "BASH=%GIT_BASH%"
if not defined BASH if exist "%ProgramFiles%\Git\bin\bash.exe" set "BASH=%ProgramFiles%\Git\bin\bash.exe"
if not defined BASH if exist "%ProgramFiles(x86)%\Git\bin\bash.exe" set "BASH=%ProgramFiles(x86)%\Git\bin\bash.exe"
if not defined BASH if exist "%LocalAppData%\Programs\Git\bin\bash.exe" set "BASH=%LocalAppData%\Programs\Git\bin\bash.exe"

if not defined BASH (
    echo [QEMU VM Manager] 未找到 Git for Windows 的 bash.exe。
    echo.
    echo 请先安装 Git for Windows:
    echo   winget install --id Git.Git -e
    echo 然后重新运行本文件，或设置环境变量 GIT_BASH 指向 bash.exe。
    echo.
    pause
    exit /b 1
)

"%BASH%" "%~dp0termux-qemu-tool.sh" %*
set "RC=%ERRORLEVEL%"
endlocal & exit /b %RC%

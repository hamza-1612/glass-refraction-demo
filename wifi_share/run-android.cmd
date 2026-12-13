@echo off
setlocal
cd /d "%~dp0"
if not exist android\app\src\main\AndroidManifest.xml (
  echo Run setup-android.cmd first.
  exit /b 1
)
if "%~1"=="" (
  call flutter run --release
) else (
  call flutter run --release -d "%~1"
)
exit /b %errorlevel%

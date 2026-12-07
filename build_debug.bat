@echo off
rem Build a debug APK without a connected phone. Result: dist\inkpick-debug.apk
cd /d "%~dp0"
if not exist android (
  echo [!] Run setup.bat first.
  pause
  exit /b 1
)
if exist secrets.json (
  echo secrets.json found - AI key will be included.
  call flutter build apk --debug --dart-define-from-file=secrets.json
) else (
  echo secrets.json not found - building without AI key.
  call flutter build apk --debug
)
if errorlevel 1 (
  echo [!] Build failed. Copy the messages above.
  pause
  exit /b 1
)
if not exist dist mkdir dist
copy /y build\app\outputs\flutter-apk\app-debug.apk dist\inkpick-debug.apk >nul
echo.
echo Done: dist\inkpick-debug.apk
explorer dist
pause

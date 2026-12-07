@echo off
rem Build a debug APK for sharing. The AI key (secrets.json) is NOT included.
rem Result: dist\inkpick-v<version>-nokey.apk
cd /d "%~dp0"
if not exist android (
  echo [!] Run setup.bat first.
  pause
  exit /b 1
)
set VER=unknown
for /f "tokens=2 delims=: " %%v in ('findstr /b "version:" pubspec.yaml') do set VER=%%v
for /f "tokens=1 delims=+" %%a in ("%VER%") do set VER=%%a
echo Building InkPick %VER% WITHOUT the AI key...
call flutter build apk --debug
if errorlevel 1 (
  echo [!] Build failed. Copy the messages above.
  pause
  exit /b 1
)
if not exist dist mkdir dist
copy /y build\app\outputs\flutter-apk\app-debug.apk "dist\inkpick-v%VER%-nokey.apk" >nul
echo.
echo Done: dist\inkpick-v%VER%-nokey.apk
echo This file has no AI key. It is safe to upload to the team page.
explorer dist
pause

# 연결된 폰(또는 에뮬레이터)에서 잉크픽을 실행한다.
# secrets.json 이 있으면 그 안의 Gemini API 키를 앱에 넣어 실행한다.
$ErrorActionPreference = 'Continue'
Set-Location -LiteralPath $PSScriptRoot

if (-not (Test-Path "android\app")) {
    Write-Host "android 폴더가 없습니다. 먼저 setup.bat 을 실행하세요." -ForegroundColor Red
    exit 1
}
$flutterArgs = @("run")
if (Test-Path "secrets.json") {
    $flutterArgs += "--dart-define-from-file=secrets.json"
    Write-Host "secrets.json 의 키를 넣어 실행합니다." -ForegroundColor Cyan
} else {
    Write-Host "secrets.json 이 없습니다. AI 키 없이 실행합니다(앱 설정에서 직접 넣을 수 있음)." -ForegroundColor Yellow
}
flutter devices
flutter @flutterArgs

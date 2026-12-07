# 배포용 APK를 만든다. 결과: dist\inkpick-<버전>.apk
# secrets.json 이 있으면 그 안의 Gemini API 키를 앱에 넣는다(받은 사람이 키를 넣지 않아도 AI가 동작).
$ErrorActionPreference = 'Continue'
Set-Location -LiteralPath $PSScriptRoot

function Step($text) { Write-Host ""; Write-Host "==== $text ====" -ForegroundColor Cyan }

if (-not (Test-Path "android\app")) {
    Write-Host "android 폴더가 없습니다. 먼저 setup.bat 을 실행하세요." -ForegroundColor Red
    exit 1
}

$version = "1.0.0"
$pub = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot "pubspec.yaml"))
$m = [regex]::Match($pub, '(?m)^version:\s*([0-9]+\.[0-9]+\.[0-9]+)')
if ($m.Success) { $version = $m.Groups[1].Value }

$flutterArgs = @("build", "apk", "--release")
if (Test-Path "secrets.json") {
    $flutterArgs += "--dart-define-from-file=secrets.json"
    Write-Host "secrets.json 의 키를 앱에 넣습니다. 이 APK를 받은 사람은 키 없이 AI를 쓸 수 있습니다." -ForegroundColor Cyan
    Write-Host "주의: APK 안의 키는 뽑아낼 수 있습니다. 믿을 수 있는 사람에게만 주고, 공개된 곳에 올리지 마세요." -ForegroundColor Yellow
} else {
    Write-Host "secrets.json 이 없습니다. 키 없이 만듭니다(받은 사람이 설정에서 자기 키를 넣어야 AI가 동작)." -ForegroundColor Yellow
}

Step "APK 빌드 (몇 분 걸립니다)"
flutter @flutterArgs
if ($LASTEXITCODE -ne 0) {
    Write-Host "빌드 실패. 위의 빨간 줄부터 끝까지 복사해서 Claude에게 보여 주세요." -ForegroundColor Red
    exit 1
}

$src = Join-Path $PSScriptRoot "build\app\outputs\flutter-apk\app-release.apk"
if (-not (Test-Path $src)) {
    Write-Host "APK 파일을 찾지 못했습니다: $src" -ForegroundColor Red
    exit 1
}
$distDir = Join-Path $PSScriptRoot "dist"
New-Item -ItemType Directory -Force -Path $distDir | Out-Null
$dst = Join-Path $distDir "inkpick-$version.apk"
Copy-Item $src $dst -Force

Step "끝"
$size = [math]::Round((Get-Item $dst).Length / 1MB, 1)
Write-Host "만든 파일: $dst ($size MB)" -ForegroundColor Green
Write-Host "이 파일을 폰으로 옮겨(카카오톡, 드라이브, USB) 눌러서 설치합니다."
Write-Host "설치할 때 '출처를 알 수 없는 앱' 허용이 필요합니다."

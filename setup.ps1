# 잉크픽 프로젝트 준비 스크립트 (Windows PowerShell)
# 하는 일: ① 안드로이드 프로젝트 뼈대 생성(없을 때만) ② 권한·minSdk·앱 이름·아이콘 설정 ③ 패키지 설치 ④ 분석·테스트
# 실행: 이 폴더의 setup.bat을 더블클릭. 여러 번 실행해도 된다.

$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot
$utf8 = New-Object System.Text.UTF8Encoding $false

function Step($text) { Write-Host ""; Write-Host "==== $text ====" -ForegroundColor Cyan }

Step "0. Flutter 확인"
if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    Write-Host "flutter 명령을 찾을 수 없습니다. Flutter SDK가 설치되어 있고 PATH에 등록되어 있는지 확인하세요." -ForegroundColor Red
    exit 1
}
flutter --version

Step "1. 안드로이드 프로젝트 뼈대"
if (Test-Path "android\app") {
    Write-Host "android 폴더가 이미 있습니다. 그대로 씁니다."
} else {
    flutter create --platforms=android --org com.inkpick --project-name inkpick .
    if ($LASTEXITCODE -ne 0) { Write-Host "flutter create 실패" -ForegroundColor Red; exit 1 }
}

# flutter create가 만든 기본 테스트와, 예전 버전에서 쓰다가 없어진 파일을 지운다
$stale = @("test\widget_test.dart", "lib\ui\dday_page.dart", "lib\services\llm_corrector.dart", "test\llm_corrector_test.dart")
foreach ($f in $stale) {
    if (Test-Path $f) { Remove-Item $f; Write-Host "지움: $f" }
}

# 우리 소스가 그대로 있는지 확인
$main = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot "lib\main.dart"))
if ($main -notmatch "InkPickApp") {
    Write-Host "lib\main.dart 가 덮어써졌습니다. zip을 다시 풀고 실행해 주세요." -ForegroundColor Red
    exit 1
}

Step "2. 안드로이드 설정 (권한, 앱 이름, minSdk 24, 아이콘)"
$manifestPath = Join-Path $PSScriptRoot "android\app\src\main\AndroidManifest.xml"
$xml = [System.IO.File]::ReadAllText($manifestPath)
$perms = @("android.permission.INTERNET", "android.permission.READ_CALENDAR", "android.permission.WRITE_CALENDAR", "android.permission.RECORD_AUDIO", "android.permission.REQUEST_INSTALL_PACKAGES")
$add = ""
foreach ($p in $perms) {
    if ($xml -notmatch [regex]::Escape($p)) { $add += "`n    <uses-permission android:name=`"$p`" />" }
}
if ($add -ne "") {
    $re = New-Object System.Text.RegularExpressions.Regex "(<manifest[^>]*>)"
    $xml = $re.Replace($xml, { param($m) $m.Value + $add }, 1)
}
$xml = [regex]::Replace($xml, 'android:label="[^"]*"', 'android:label="잉크픽"')
# 암호화되지 않은 연결(http)은 아예 못 쓰게 한다. 앱은 https로만 서버와 이야기한다
if ($xml -notmatch 'usesCleartextTraffic') { $xml = $xml -replace '<application', '<application android:usesCleartextTraffic="false"' }
[System.IO.File]::WriteAllText($manifestPath, $xml, $utf8)
Write-Host "AndroidManifest.xml 설정 완료 (인터넷·캘린더 권한, 앱 이름)"

$gradleFiles = @("android\app\build.gradle.kts", "android\app\build.gradle")
foreach ($g in $gradleFiles) {
    $gp = Join-Path $PSScriptRoot $g
    if (Test-Path $gp) {
        $txt = [System.IO.File]::ReadAllText($gp)
        $txt = [regex]::Replace($txt, 'minSdk\s*=\s*flutter\.minSdkVersion', 'minSdk = 24')
        $txt = [regex]::Replace($txt, 'minSdkVersion\s+flutter\.minSdkVersion', 'minSdkVersion 24')
        [System.IO.File]::WriteAllText($gp, $txt, $utf8)
        Write-Host "$g : minSdk 24 설정 완료"
    }
}

$iconSrc = Join-Path $PSScriptRoot "android_assets\res"
$iconDst = Join-Path $PSScriptRoot "android\app\src\main\res"
if ((Test-Path $iconSrc) -and (Test-Path $iconDst)) {
    Get-ChildItem -Path $iconSrc -Recurse -File | ForEach-Object {
        $rel = $_.FullName.Substring($iconSrc.Length + 1)
        $target = Join-Path $iconDst $rel
        New-Item -ItemType Directory -Force -Path (Split-Path $target) | Out-Null
        Copy-Item $_.FullName $target -Force
    }
    Write-Host "앱 아이콘 설정 완료"
}

$ErrorActionPreference = 'Continue'

Step "3. 패키지 설치 (flutter pub get)"
flutter pub get
if ($LASTEXITCODE -ne 0) {
    Write-Host "pub get 실패. 위 오류 메시지를 그대로 복사해서 Claude에게 보여 주세요." -ForegroundColor Red
    exit 1
}

Step "4. 코드 분석 (flutter analyze)"
flutter analyze 2>&1 | Tee-Object -FilePath (Join-Path $PSScriptRoot "analyze_result.txt")

Step "5. 단위 테스트 (flutter test)"
flutter test 2>&1 | Tee-Object -FilePath (Join-Path $PSScriptRoot "test_result.txt")

Step "끝"
Write-Host "analyze_result.txt 와 test_result.txt 에 결과가 저장되었습니다."
Write-Host "error 가 있으면 두 파일 내용을 그대로 Claude에게 붙여 넣으세요."
Write-Host ""
Write-Host "다음 단계" -ForegroundColor Green
Write-Host "  폰에서 바로 실행 : run.bat        (USB 디버깅을 켠 폰을 연결)" -ForegroundColor Green
Write-Host "  배포용 APK 만들기: build_apk.bat  (결과: dist 폴더)" -ForegroundColor Green
Write-Host "  AI 키를 앱에 넣으려면 secrets.example.json 을 secrets.json 으로 복사하고 키를 적으세요." -ForegroundColor Green

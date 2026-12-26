#!/usr/bin/env python3
"""가상 폰에서 앱을 차례로 눌러 보며 화면을 찍는다(깃허브 빌드 서버에서 돈다).

기기 없이도 앱 화면을 눈으로 확인하려고 만든 것이다. 찍은 그림은 ui-shots 가지에 올라간다.
쓰는 법: python3 tool/ui_tour.py <설치할 APK> <그림을 둘 폴더>

화면의 단추는 좌표가 아니라 글자로 찾는다(화면 구조를 떠서 그 글자가 있는 자리를 누른다).
글자를 못 찾으면 그 단계만 건너뛰고 계속한다. 무엇을 찾았고 못 찾았는지는 tour.log에 남는다.
"""
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

APK, OUT = sys.argv[1], sys.argv[2]
PKG = 'com.inkpick.inkpick'
LOG = []
N = [0]


def adb(*args, check=False, timeout=60):
    return subprocess.run(['adb', *args], capture_output=True, timeout=timeout, check=check)


def log(msg):
    print(msg, flush=True)
    LOG.append(msg)


def shot(name):
    """지금 화면을 찍는다. 번호가 앞에 붙어 찍은 순서대로 늘어선다."""
    N[0] += 1
    path = f'{OUT}/{N[0]:02d}-{name}.png'
    png = adb('exec-out', 'screencap', '-p').stdout
    open(path, 'wb').write(png)
    log(f'찍음 {path} ({len(png)} bytes)')


def nodes():
    """화면에 있는 것들: (글자, 가운데 x, 가운데 y)"""
    adb('shell', 'uiautomator', 'dump', '/sdcard/ui.xml')
    xml = adb('exec-out', 'cat', '/sdcard/ui.xml').stdout.decode('utf-8', 'replace')
    out = []
    try:
        for n in ET.fromstring(xml).iter('node'):
            label = (n.get('text') or '') + ' ' + (n.get('content-desc') or '')
            m = re.match(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', n.get('bounds') or '')
            if label.strip() and m:
                x0, y0, x1, y1 = map(int, m.groups())
                out.append((label.strip().replace('\n', ' / '), (x0 + x1) // 2, (y0 + y1) // 2, (x1 - x0) * (y1 - y0)))
    except ET.ParseError:
        log('화면 구조를 읽지 못함')
    return out


def tap(x, y, wait=1.5):
    adb('shell', 'input', 'tap', str(x), str(y))
    time.sleep(wait)


def tap_text(text, wait=2.0, last=False):
    """그 글자가 들어 있는 것 가운데 가장 작은 것(가장 구체적인 것)을 누른다. 눌렀으면 True."""
    all_nodes = nodes()
    # 글자가 똑같은 것이 있으면 그것을, 없으면 그 글자가 들어 있는 것을 고른다
    found = [n for n in all_nodes if n[0] == text or n[0].split(' / ')[0] == text] or [n for n in all_nodes if text in n[0]]
    if not found:
        log(f'못 찾음: "{text}"')
        return False
    found.sort(key=lambda n: (n[3], n[2]))
    label, x, y, _ = found[-1] if last else found[0]
    log(f'누름: "{text}" → ({x},{y}) [{label[:40]}]')
    tap(x, y, wait)
    return True


def dump(name):
    """화면에 보이는 글자들을 적어 둔다(다음에 무엇을 누를 수 있는지 알려고)."""
    lines = [f'{x:5d},{y:5d}  {label[:90]}' for label, x, y, _ in nodes()]
    open(f'{OUT}/{N[0]:02d}-{name}.txt', 'w', encoding='utf-8').write('\n'.join(lines))


def back(wait=1.5):
    adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')
    time.sleep(wait)


def swipe(x0, y0, x1, y1, ms=300, wait=1.0):
    adb('shell', 'input', 'swipe', str(x0), str(y0), str(x1), str(y1), str(ms))
    time.sleep(wait)


def size():
    m = re.search(r'(\d+)x(\d+)', adb('shell', 'wm', 'size').stdout.decode())
    return (int(m.group(1)), int(m.group(2))) if m else (1080, 2400)


# ------------------------------------------------------------------ 준비
r = adb('install', '-r', APK, timeout=300)
log('설치: ' + (r.stdout + r.stderr).decode('utf-8', 'replace').strip()[-200:])
for perm in ('RECORD_AUDIO', 'READ_CALENDAR', 'WRITE_CALENDAR'):
    adb('shell', 'pm', 'grant', PKG, f'android.permission.{perm}')
adb('shell', 'am', 'start', '-n', f'{PKG}/.MainActivity')
W, H = size()
log(f'화면 {W}x{H}')

# ------------------------------------------------------------------ 둘러보기
time.sleep(14)
shot('launch'); dump('launch')

# 로그인 화면 → 소개 → 처음 설정 → 홈
tap_text('로그인 없이 써 보기', wait=3)
shot('intro'); dump('intro')
tap_text('시작하기', wait=3)
shot('onboarding'); dump('onboarding')
swipe(W // 2, int(H * 0.8), W // 2, int(H * 0.2))
swipe(W // 2, int(H * 0.8), W // 2, int(H * 0.2))
shot('onboarding-bottom'); dump('onboarding-bottom')
if not tap_text('모델 없이 시작하기', wait=5):
    tap_text('시작하기', wait=5, last=True)
shot('home'); dump('home')
swipe(W // 2, int(H * 0.8), W // 2, int(H * 0.3))
shot('home-2')
swipe(W // 2, int(H * 0.3), W // 2, int(H * 0.8))

# 아래 탭들
for label, name in (('노트', 'notes'), ('플래너', 'planner'), ('설정', 'settings')):
    if tap_text(label, wait=2.5, last=True):
        shot(name); dump(name)
        if name == 'settings':
            for i in range(3):
                swipe(W // 2, int(H * 0.8), W // 2, int(H * 0.25))
                shot(f'settings-{i + 2}')
tap_text('홈', wait=2, last=True)

# 새 필기: 몇 줄 긋고, 녹음 화면도 연다
if tap_text('새 필기', wait=4):
    shot('editor-empty'); dump('editor-empty')
    for row in range(3):
        y = int(H * 0.32) + row * 150
        swipe(140, y, 760, y + 30, ms=600, wait=0.4)
        swipe(200, y + 50, 520, y - 40, ms=400, wait=0.4)
    time.sleep(2)
    shot('editor-drawn')
    if tap_text('녹음', wait=3):
        shot('rec-page'); dump('rec-page')
        back()
    if tap_text('더 보기', wait=2):
        shot('editor-menu')
        back()
    if tap_text('문서로 보기', wait=3):
        shot('editor-doc'); dump('editor-doc')
    tap_text('저장', wait=3)
    shot('after-save'); dump('after-save')

open(f'{OUT}/tour.log', 'w', encoding='utf-8').write('\n'.join(LOG))

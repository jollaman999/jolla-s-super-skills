#!/usr/bin/env python3
# 상태줄 명령을 감싸서, Claude Code 가 상태줄에 넘기는 사용 한도(5시간·주간 사용률과 초기화 시각)를 파일에 적는다.
# 훅 입력에는 한도가 없고 상태줄 입력에만 있다 (2.1.337 의 rate_limits.five_hour / seven_day). 그래서 상태줄에서 받아 둔다.
# remind-guard.py 가 이 파일을 읽어, 한도가 80% 를 넘었을 때만 Claude 에게 알린다.
#
# usage:
#   usage-tap.py            상태줄 명령으로 불린다. stdin 을 읽어 한도를 적고, 원래 상태줄 명령에 같은 stdin 을 넘겨 그 출력을 그대로 낸다
#   usage-tap.py --wrap     settings.json 의 statusLine 을 이 스크립트로 바꾼다. 원래 것은 따로 저장해 두고 계속 부른다
#   usage-tap.py --unwrap   저장해 둔 원래 statusLine 으로 되돌린다
#   usage-tap.py --show     적어 둔 한도를 보여 준다
#
# 파일 (설정 폴더 = $CLAUDE_CONFIG_DIR, 기본 ~/.claude):
#   .jolla-skills.usage.json            {"t": 적은 시각, "rate_limits": 상태줄 입력의 rate_limits 그대로}
#   .jolla-skills.statusline-orig.json  감싸기 전 statusLine 설정 (없었으면 null)
# 상태줄 모양은 바꾸지 않는다. 원래 명령이 없었으면 아무것도 출력하지 않는다(감싸기 전과 같다).
# 상태줄로 불릴 때는 언제나 원래 명령의 종료 코드로 끝나고, 이 스크립트가 깨져도 원래 명령은 부른다.
import json
import os
import subprocess
import sys
import time

CFG = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")
USAGE = os.path.join(CFG, ".jolla-skills.usage.json")
ORIG = os.path.join(CFG, ".jolla-skills.statusline-orig.json")
SETTINGS = os.path.join(CFG, "settings.json")
MARK = "usage-tap.py"
WRITE_EVERY = 30   # 같은 값이면 30초에 한 번만 다시 쓴다. 상태줄은 자주 불린다


def write_json(path, obj):
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(obj, f, ensure_ascii=False, indent=2)
    os.replace(tmp, path)


def record(raw):
    try:
        rl = json.loads(raw.decode("utf-8", "replace")).get("rate_limits")
    except (ValueError, AttributeError):
        return
    if not isinstance(rl, dict):
        return
    try:
        with open(USAGE, encoding="utf-8") as f:
            old = json.load(f)
        if old.get("rate_limits") == rl and time.time() - float(old.get("t", 0)) < WRITE_EVERY:
            return
    except (OSError, ValueError):
        pass
    write_json(USAGE, {"t": time.time(), "rate_limits": rl})


def run_orig(raw):
    try:
        with open(ORIG, encoding="utf-8") as f:
            orig = json.load(f)
    except (OSError, ValueError):
        return 0
    cmd = orig.get("command") if isinstance(orig, dict) else None
    if not cmd:
        return 0
    # Claude Code 는 상태줄 명령을 셸로 돌린다. 원래 명령도 같은 셸 문법이라 sh 로 넘긴다
    shell = ["sh", "-c", cmd] if os.name != "nt" else ["bash", "-c", cmd]
    try:
        r = subprocess.run(shell, input=raw, stdout=subprocess.PIPE, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return 0
    sys.stdout.buffer.write(r.stdout)
    return r.returncode


def tap():
    raw = sys.stdin.buffer.read()
    try:
        record(raw)
    except Exception:
        pass
    return run_orig(raw)


def load_settings():
    try:
        with open(SETTINGS, encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        return {}


def wrap():
    s = load_settings()
    cur = s.get("statusLine")
    if isinstance(cur, dict) and MARK in str(cur.get("command", "")):
        print("이미 감싸 두었습니다")
        return 0
    write_json(ORIG, cur if cur is not None else None)
    py = os.path.basename(sys.executable) or "python3"
    me = os.path.join(CFG, "skills", "shared", "scripts", MARK)
    new = dict(cur) if isinstance(cur, dict) else {"type": "command"}
    new["type"] = "command"
    new["command"] = f'P="{me}"; [ -f "$P" ] && {py} "$P"; exit 0'
    s["statusLine"] = new
    write_json(SETTINGS, s)
    print(f"statusLine 을 감쌌습니다. 원래 설정은 {ORIG} 에 두었습니다")
    return 0


def unwrap():
    try:
        with open(ORIG, encoding="utf-8") as f:
            orig = json.load(f)
    except FileNotFoundError:
        print("감싼 기록이 없습니다")
        return 0
    s = load_settings()
    cur = s.get("statusLine")
    if not (isinstance(cur, dict) and MARK in str(cur.get("command", ""))):
        print("statusLine 이 이 스크립트가 아닙니다. 그대로 둡니다 (원래 설정: " + ORIG + ")")
        return 1
    if orig is None:
        s.pop("statusLine", None)
    else:
        s["statusLine"] = orig
    write_json(SETTINGS, s)
    os.remove(ORIG)
    print("statusLine 을 원래대로 되돌렸습니다")
    return 0


def show():
    try:
        with open(USAGE, encoding="utf-8") as f:
            print(json.dumps(json.load(f), ensure_ascii=False, indent=2))
    except (OSError, ValueError):
        print("적어 둔 한도가 없습니다")
    return 0


if __name__ == "__main__":
    arg = sys.argv[1] if len(sys.argv) > 1 else ""
    if arg == "--wrap":
        sys.exit(wrap())
    if arg == "--unwrap":
        sys.exit(unwrap())
    if arg == "--show":
        sys.exit(show())
    try:
        sys.exit(tap())
    except Exception:
        sys.exit(0)

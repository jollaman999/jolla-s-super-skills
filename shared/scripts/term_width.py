#!/usr/bin/env python3
# 지금 Claude Code 가 떠 있는 터미널의 폭을 읽고, 마크다운 표가 그 폭에서 잘리는지 계산한다.
# remind-guard.py(메시지마다 폭을 알림)와 report-guard.py(끝난 응답의 표를 검사)가 불러 쓴다.
#
# 왜: 6일치 세션 6개에서 "표 오른쪽이 안 보인다" 를 8번 받았다. 58칸 창에 표를 띄워 본 결과 (2.1.358, 2026-12-30):
#   - Claude Code 는 좁은 화면에서 칸을 띄어쓰기 자리에서 줄바꿈한다. 긴 문장이 든 표는 안 잘린다
#   - 경로·해시·URL 처럼 띄어쓰기 없는 영문 낱말은 끊지 않는다. 열마다 가장 긴 낱말의 폭을 더한 값에
#     테두리(3 x 열 + 1)를 합쳐 화면 폭 - 2 를 넘으면 오른쪽을 `…` 로 자른다. 잘린 글은 볼 방법이 없다
#   - 한글만 든 표는 낱말 중간에서도 끊어서 안 잘린다
# 신고된 표 중 셋(최소 폭 60·65·72칸)이 이 조건에 맞았다. 창 폭이 사람마다 달라서 규칙에 숫자를 적지 않고 그때 읽는다.
#
# 훅 프로세스는 제어 터미널이 없어 /dev/tty 를 못 연다. 부모를 따라 올라가 처음 나오는 터미널의 폭을 읽는다.
# tmux 안이면 그 창(pane)의 폭이 나온다. 못 읽으면(Windows, 데스크톱 앱, claude -p, CI) None 이고 두 훅은 아무 말도 안 한다.
# 시험에서는 환경변수 JOLLA_TERM_COLS 로 폭을 준다. 0 이면 못 읽은 것으로 친다.
import os
import re
import subprocess
import unicodedata

INDENT = 2      # Claude Code 가 응답 왼쪽에 두는 빈칸


def _parents():
    """(터미널 장치 경로 또는 None) 을 부모 순서로 낸다."""
    pid = os.getpid()
    for _ in range(20):
        if pid <= 1:
            return
        try:
            with open(f"/proc/{pid}/stat") as f:
                rest = f.read().rpartition(")")[2].split()
            ppid, dev = int(rest[1]), int(rest[4])
            major, minor = (dev >> 8) & 0xFFF, (dev & 0xFF) | ((dev >> 12) & 0xFFF00)
            yield f"/dev/pts/{minor + 256 * (major - 136)}" if 136 <= major <= 143 else (f"/dev/tty{minor}" if major == 4 else None)
        except (OSError, ValueError, IndexError):
            if os.path.isdir("/proc/self"):
                return
            # macOS 는 /proc 이 없다
            out = subprocess.run(["ps", "-o", "ppid=,tty=", "-p", str(pid)], capture_output=True, text=True, timeout=2).stdout.split()
            if len(out) < 2:
                return
            ppid = int(out[0])
            yield "/dev/" + out[1] if out[1] not in ("?", "??") else None
        pid = ppid


def columns():
    """터미널 폭. 못 읽으면 None."""
    env = os.environ.get("JOLLA_TERM_COLS")
    if env is not None:
        return int(env) if env.isdigit() and int(env) > 0 else None
    try:
        for dev in _parents():
            if not dev:
                continue
            fd = os.open(dev, os.O_RDONLY | os.O_NOCTTY)
            try:
                cols = os.get_terminal_size(fd).columns
            finally:
                os.close(fd)
            return cols if cols > 0 else None
    except Exception:
        pass
    return None


def wide(c):
    return unicodedata.east_asian_width(c) in "WF"


def width(s):
    return sum(0 if unicodedata.combining(c) else 2 if wide(c) else 1 for c in s)


FENCE = re.compile(r"^[ \t]*(```|~~~).*?(?:^[ \t]*\1[^\n]*$|\Z)", re.S | re.M)
SEP = re.compile(r"^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$")


def tables(text):
    """마크다운 표마다 행(칸 글의 목록)의 목록. 코드 블록 안은 뺀다."""
    out, cur = [], []
    for line in FENCE.sub("", text).splitlines() + [""]:
        if "|" in line and (line.lstrip().startswith("|") or cur):
            cur.append(line)
            continue
        if len(cur) >= 2 and SEP.match(cur[1]):
            rows = [ln for i, ln in enumerate(cur) if i != 1]
            out.append([[_plain(c) for c in re.split(r"(?<!\\)\|", re.sub(r"(?<!\\)\|$", "", ln.strip().removeprefix("|")))] for ln in rows])
        cur = []
    return out


def _plain(cell):
    cell = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", cell)
    return cell.replace("\\|", "|").replace("`", "").replace("**", "").strip()


def cut(rows, cols):
    """폭 cols 에서 이 표가 잘리면 (필요한 폭, 가장 긴 안 끊기는 낱말), 아니면 None."""
    n = max(len(r) for r in rows)
    mins = [max((width(w) for r in rows if i < len(r) for w in r[i].split()), default=1) for i in range(n)]
    need = sum(mins) + 3 * n + 1 + INDENT
    if need <= cols:
        return None
    room = max(cols - INDENT - (3 * n + 1), 0)
    worst = ""
    for i in range(n):
        share = mins[i] * room / sum(mins)
        for r in rows:
            for w in (r[i].split() if i < len(r) else []):
                # 전각 글자 사이는 끊긴다. 끊기지 않는 것은 그 사이의 영문·숫자 덩어리다
                run = max("".join("\0" if wide(c) else c for c in w).split("\0"), key=width)
                if width(run) > share and width(run) > width(worst):
                    worst = run
    return (need, worst) if worst else None


def cut_tables(text, cols):
    return [c for c in (cut(t, cols) for t in tables(text)) if c]


if __name__ == "__main__":
    print(columns() or "모름")

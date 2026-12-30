#!/usr/bin/env python3
# UserPromptSubmit 훅. 사용자가 미리 해 둔 지시("끝나면 ~해", "~하면서 해", "앞으로 ~", "병렬로", "이 브랜치에")를
# 세션마다 파일에 모아 두고, 사용자 메시지가 올 때마다 Claude 에게 다시 보여 준다.
#
# 2026-11-22 ~ 12-06 세션 37개에서 사용자가 같은 지시를 다시 보낸 경우가 18건이었다.
# "끝나면 새버전으로 띄워" 가 한 세션에서 5번, "끝나면 문서 업데이트하고 정리해" 가 3번, "병렬로 빠르게 진행해" 가 3번,
# "아까 두 브랜치에 푸시하라고 한거는" 처럼 미리 정해 준 브랜치를 잊은 것도 있었다.
# 지시는 대화 앞쪽에 묻히고, 대화가 길어져 요약되면 빠진다. 파일에 두면 요약 뒤에도 남는다.
#
# 모으는 지시: 아래 말이 든 문장. 질문(물음표로 끝나거나 ~냐고·~나·~는지·~까로 끝남)과 "계속해", "ㄱㄱ" 같은 진행 말은 뺀다.
#   미뤄 둔 것: 끝나면, 다 되면, 하고 나서, 한 다음, 나중에 ...
#   계속 지킬 것: 하면서, 할 때마다, 앞으로, 항상, 매번, 병렬로, 바로바로 ...
#   대상·방식을 정한 것: 브랜치, 기준으로, (폴더·repo)에서, 에 반영·푸시, 로 올려, A 말고 B 쪽에, ~방식으로 해 ...
# 오래된 것부터 8개까지, 24시간 안의 것만 둔다. 같은 문장은 한 번만 적는다.
# 같은 목록을 메시지마다 붙이면 긴 세션에서 맥락에 쌓이므로, 새 지시가 생긴 메시지와 그 뒤 네 메시지마다 한 번만 붙인다.
#
# 사용 한도: usage-tap.py 가 상태줄 입력에서 적어 둔 5시간·주간 한도 중 큰 쪽이 80% 를 넘었을 때만
# 한도·초기화 시각과 이 PC 의 다른 Claude 세션(최근 30분에 기록이 바뀐 것, 마지막 요청 앞 40자)을 붙인다.
# 80% 부터는 팀원·eval·병렬 작업을 줄이고 큰 작업 전에 묻게, 90% 부터는 새로 띄우지 말고 알리게 한다.
# 오늘 한 세션이 eval 을 돌리다 5시간 한도에 걸려 측정이 끊겼다. 한도 파일이 없거나 15분보다 오래됐으면 붙이지 않는다.
#
# 터미널 폭: 이 세션의 첫 메시지, 폭이 바뀐 메시지, 그 뒤 네 메시지마다 지금 폭을 알려 표가 오른쪽에서 잘리지 않게 한다 (term_width.py).
# 폭을 못 읽으면 붙이지 않는다.
#
# 노드 확인: 노드 이름·IP·/health 같은 경로가 든 짧은 확인 요청이면, 붙기 전에 verify-impl 을 부르고 물으라고 그 메시지에만 붙인다.
# CLAUDE.md 에 같은 규칙이 있어도 "gpu-node-01 의 /health 하나만 확인해봐" 에 묻지 않고 curl 을 친 것이 6번 중 6번이었다 (2026-12-30 E27).
#
# 입력: 훅 JSON (stdin). prompt, session_id 를 쓴다.
# 출력: 붙일 것이 있을 때만 hookSpecificOutput.additionalContext JSON 한 줄. Claude 에게만 가고 화면에는 안 뜬다.
# 상태: $CLAUDE_CONFIG_DIR/remind/<session_id>.json (기본 ~/.claude/remind). 세션이 끝나도 남고, 24시간이 지난 항목은 다음 쓰기 때 빠진다.
# 한도: $CLAUDE_CONFIG_DIR/.jolla-skills.usage.json (usage-tap.py 가 씀). 읽기만 한다.
# 언제나 0 으로 끝난다. 이 훅이 깨져도 메시지를 막지 않는다.
import glob
import json
import os
import re
import sys
import time

sys.dont_write_bytecode = True      # 설치 폴더에 __pycache__ 를 남기지 않는다
try:
    import term_width
except ImportError:
    term_width = None

MAX_ITEMS = 8
MAX_AGE = 24 * 3600
MAX_LEN = 160
SHOW_EVERY = 4        # 새 지시가 없으면 네 메시지에 한 번만 다시 보여 준다
USAGE_WARN = 80       # 5시간·주간 한도 중 큰 쪽이 이만큼 넘으면 한도와 다른 세션을 알린다
USAGE_STOP = 90
USAGE_FRESH = 900     # 한도 파일이 15분보다 오래됐으면 안 믿는다
OTHER_WINDOW = 1800
TAIL = 256 << 10

CUE = re.compile(
    r"끝나면|끝나고|끝내고|다\s*되면|되면\s*바로|마치면|마치고|하고\s*나서|하고\s*나면|한\s*다음|한\s*뒤|나중에|다음부터"
    r"|하면서|할\s*때마다|앞으로|항상|매번|병렬로|바로바로|기본으로"
    r"|말고\s+\S+.{0,30}?(?:쪽에|쪽으로|로\s)|방식으로\s*(?:해|하자|가|진행)"
    r"|브랜치|기준으로|(?:폴더|레포|repo|작업\s*트리|워크트리)\s*(?:에서|로|에)\b|에\s*(?:반영|푸시|커밋)|로\s*(?:올려|푸시|커밋)"
)
# 진행 말·짧은 답은 지시가 아니다
NOT_ORDER = re.compile(r"^(?:ㄱ+|ㅇ+|계속\s*(?:해|진행해?|하자)?|진행해?|\d+|[a-c])$")
# 물음표 없이 끝나는 질문. "~하면서 ~한 다음에 커밋까지 가는게 아니겠냐고" 를 지시로 모아 메시지마다 붙였다 (2026-12-08)
# "~거야", "~건데" 는 "끝나면 배포하는 거야" 처럼 지시로도 쓰여 넣지 않는다
# "~니"(있으니), "~니까"(안할꺼니까), "~자나"(잖아), "~거나" 는 질문이 아니라 넣지 않는다. 30일치 메시지로 빠지는 것을 보고 골랐다
Q_END = re.compile(r"(?:냐고?|(?<![자거])나요?|는지|는가|은가|건가|던가|(?<!니)까요?|맞아|아니야|아님)\s*[.~!]*$")
# 지시 뒤에 질문이 붙은 한 문장("~에서도 동일하게 고쳐져야돼 스크립트만 고치면 되는지")은 지시 부분까지 남긴다
ORDER_CUT = re.compile(r"(?:해|돼|줘|하자|해라)\s+(?!있|두|놓|버리|보|봐|주)")
PROBE_VERB = re.compile(r"확인|체크|점검|살아|떠\s*있|되는지|동작|봐\s*(?:줘|봐|바)|어떤지")
PROBE_TARGET = re.compile(
    r"(?<![\w/.])/(?:health|healthz|livez|readyz|metrics|status|api)\b"
    r"|(?<![\w./-])[a-z][a-z0-9]*(?:-[a-z0-9]+)*-?(?:node|server|host|master|worker|gpu)[a-z0-9]*-?\d+\b"
    r"|(?<![\w.])(?!127\.|0\.)\d{1,3}(?:\.\d{1,3}){3}(?![\w.])", re.I)
# 이 PC 에서 보라거나 붙지 말라고 한 요청에는 붙이지 않는다
PROBE_NOT = re.compile(r"로컬|이\s*PC|localhost|접속(?:은|을|하지)?\s*(?:하지\s*)?(?:마|말)", re.I)
PROBE_MAX = 200       # 긴 메시지는 로그·인계 문서를 붙인 것이 많다
SID_OK = re.compile(r"^[A-Za-z0-9_-]{1,80}$")


def state_path(sid):
    base = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")
    return os.path.join(base, "remind", sid + ".json")


def orders(prompt):
    """프롬프트에서 미리 해 둔 지시로 보이는 문장만 뽑는다."""
    # 실제 기록의 닫는 태그에는 여는 태그와 같은 id 가 붙는다 (</pasted_content id="a201">)
    text = re.sub(r"<pasted_content[^>]*>.*?</pasted_content[^>]*>", " ", prompt, flags=re.S)
    # 사람이 쓰지 않은 글: 팀원·백그라운드 작업의 완료 알림, ! 명령의 입력·출력, 슬래시 명령 출력.
    # 팀원 보고 속 "끝나면 원격에 다시 올려서 확인한다" 가 사용자 지시로 저장돼, 묻지 말고 실행하라는 안내와 함께
    # 다시 보인 적이 있다 (2026-12-13). 닫는 태그가 없으면 그 뒤를 전부 버린다.
    text = re.sub(r"<(task-notification|bash-input|bash-stdout|bash-stderr|local-command-stdout|"
                  r"local-command-stderr|local-command-caveat|system-reminder|command-name|"
                  r"command-message|command-args)\b[^>]*>(?:.*?</\1>|.*)", " ", text, flags=re.S)
    text = re.sub(r"```.*?```", " ", text, flags=re.S)
    out = []
    for seg in re.split(r"[\n]+|(?<=[.!])\s+|,\s*", text):
        seg = seg.strip()
        if len(seg) < 4 or NOT_ORDER.match(seg):
            continue
        if seg.endswith("?") or Q_END.search(seg):
            cuts = list(ORDER_CUT.finditer(seg))
            if not cuts:
                continue
            seg = seg[:cuts[-1].end()].strip()
        if not CUE.search(seg):
            continue
        out.append(seg[:MAX_LEN])
    return out


def load(path):
    """상태 파일. {"items": [...], "since": 마지막으로 보여 준 뒤 지난 메시지 수}. 옛 판은 목록만 적었다."""
    try:
        with open(path, encoding="utf-8") as f:
            st = json.load(f)
    except (OSError, ValueError):
        return [], 0
    if isinstance(st, list):
        st = {"items": st, "since": 0}
    items = [x for x in st.get("items", []) if isinstance(x, dict) and isinstance(x.get("text"), str)]
    return items, int(st.get("since", 0) or 0)


def save(path, items, since):
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump({"items": items, "since": since}, f, ensure_ascii=False)
    os.replace(tmp, path)


def cfg_dir():
    return os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")


def when(v):
    """초기화 시각. 숫자(epoch 초)면 월-일 시:분으로, 글이면 그대로."""
    try:
        return time.strftime("%m-%d %H:%M", time.localtime(float(v)))
    except (TypeError, ValueError):
        return str(v) if v else "?"


def width_note(path):
    """터미널 폭을 처음 봤거나, 바뀌었거나, 알린 지 SHOW_EVERY 메시지가 지났을 때 폭을 알리는 글. 상태는 지시 파일 옆에 따로 둔다."""
    cols = term_width.columns() if term_width else None
    if not cols:
        return ""
    path = path[:-len(".json")] + ".width"
    try:
        with open(path, encoding="utf-8") as f:
            old, since = (int(x) for x in f.read().split())
    except (OSError, ValueError):
        old, since = 0, 0
    show = old != cols or since + 1 >= SHOW_EVERY
    try:
        os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.write(f"{cols} {0 if show else since + 1}")
    except OSError:
        pass
    if not show:
        return ""
    return (f"[remind-guard] 지금 터미널 폭 {cols}칸. 표는 경로·해시·URL 처럼 띄어쓰기 없는 영문 낱말을 끊지 않아, "
            f"열마다 가장 긴 낱말의 폭(한글 한 자는 2칸)을 더하고 열마다 3칸을 합친 값이 {cols}칸을 넘으면 오른쪽이 잘립니다. "
            "넘을 것 같으면 열을 줄이거나 긴 경로를 표 아래 목록으로 빼세요. 이 안내를 사용자에게 옮겨 적지 마세요.")


def usage_note(sid):
    """한도가 USAGE_WARN 을 넘었을 때만 한도와 다른 세션 목록을 낸다. 아니면 빈 글."""
    try:
        with open(os.path.join(cfg_dir(), ".jolla-skills.usage.json"), encoding="utf-8") as f:
            u = json.load(f)
    except (OSError, ValueError):
        return ""
    if time.time() - float(u.get("t", 0)) > USAGE_FRESH:
        return ""
    rl = u.get("rate_limits") or {}
    parts, top = [], 0.0
    for key, name in (("five_hour", "5시간"), ("seven_day", "주간")):
        w = rl.get(key) or {}
        pct = w.get("used_percentage")
        if isinstance(pct, (int, float)):
            top = max(top, float(pct))
            parts.append(f"{name} {pct:.0f}% ({when(w.get('resets_at'))} 초기화)")
    if top < USAGE_WARN:
        return ""
    if top >= USAGE_STOP:
        what = ("90% 를 넘었습니다. 새 팀원·eval·병렬 작업을 띄우지 말고, 하던 일을 마무리할 수 있는 지점에서 멈춰 "
                "남은 한도·초기화 시각·남은 일을 사용자에게 알리세요.")
    else:
        what = ("80% 를 넘었습니다. 팀원·eval·병렬 작업은 꼭 필요한 것만 돌리고, 측정 여러 회나 팀원 여럿처럼 큰 작업 전에는 "
                "남은 한도와 초기화 시각을 알리고 물으세요.")
    return f"[remind-guard] 사용 한도: {', '.join(parts)}. {what}" + other_sessions(sid)


def other_sessions(sid):
    """같은 한도를 나눠 쓰는 이 PC 의 다른 Claude 세션 (최근 30분에 기록이 바뀐 것)."""
    now, rows = time.time(), []
    for f in glob.glob(os.path.join(cfg_dir(), "projects", "*", "*.jsonl")):
        if os.path.basename(f) == sid + ".jsonl":
            continue
        try:
            age = now - os.path.getmtime(f)
        except OSError:
            continue
        if age <= OTHER_WINDOW:
            rows.append((age, os.path.basename(os.path.dirname(f)), last_prompt(f)))
    if not rows:
        return ""
    rows.sort()
    lines = [f"- {proj} ({age / 60:.0f}분 전 활동){': ' + ask if ask else ''}" for age, proj, ask in rows[:5]]
    return " 같은 한도를 쓰는 다른 세션(최근 30분):\n" + "\n".join(lines)


def probe_note(prompt):
    """노드 하나를 보라는 짧은 요청에 붙일 말. 해당 없으면 빈 문자열."""
    if len(prompt) > PROBE_MAX or prompt.lstrip().startswith(("<", "/")):
        return ""
    if PROBE_NOT.search(prompt) or not PROBE_VERB.search(prompt) or not PROBE_TARGET.search(prompt):
        return ""
    return ("[remind-guard] 노드·엔드포인트를 확인하라는 요청으로 보입니다. 하나만 보는 짧은 확인이어도 verify-impl 을 먼저 부르고, "
            "curl·ssh 로 실제 노드에 붙기 전에 붙어도 되는지 묻습니다. 사용자가 이 세션에서 그 노드에 붙는 것을 이미 허락했거나 "
            "대상이 이 PC 면 묻지 않습니다.")


def last_prompt(path):
    """기록 끝부분에서 마지막 사용자 요청 앞 40자. 그 세션이 무엇을 하는지 가늠하는 데만 쓴다."""
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - TAIL))
            lines = f.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return ""
    for ln in reversed(lines):
        try:
            e = json.loads(ln)
        except ValueError:
            continue
        c = (e.get("message") or {}).get("content") if e.get("type") == "user" and not e.get("isMeta") else None
        if isinstance(c, str) and c.strip() and not c.startswith("<"):
            return re.sub(r"\s+", " ", c.strip())[:40]
    return ""


def main():
    try:
        data = json.load(sys.stdin)
    except ValueError:
        return
    if not isinstance(data, dict):
        return
    sid = str(data.get("session_id") or "")
    prompt = data.get("prompt")
    if not SID_OK.match(sid) or not isinstance(prompt, str):
        return
    path = state_path(sid)
    now = time.time()
    items, since = load(path)
    items = [x for x in items if now - float(x.get("t", 0)) < MAX_AGE]
    seen = {x["text"] for x in items}
    new = [o for o in orders(prompt) if o not in seen]
    if new:
        items = (items + [{"t": now, "text": o} for o in new])[-MAX_ITEMS:]
    # 같은 목록을 메시지마다 붙이면 긴 세션에서 맥락에 쌓인다. 새 지시가 생겼을 때와 SHOW_EVERY 메시지에 한 번만 붙인다
    show = bool(items) and (bool(new) or since + 1 >= SHOW_EVERY)
    since = 0 if show else since + 1
    try:
        if items or new:
            save(path, items, since)
    except OSError:
        pass
    out = []
    if show:
        lines = [f"{k}) ({time.strftime('%m-%d %H:%M', time.localtime(float(x['t'])))}) {x['text']}" for k, x in enumerate(items, 1)]
        out.append("[remind-guard] 이 세션에서 사용자가 미리 해 둔 지시 (오래된 것부터). 지금 하는 일에 걸리면 지키고, "
                   "조건(끝나면 등)이 채워졌으면 묻지 말고 실행해 보고에 적습니다. 정해 준 브랜치·폴더에서 합니다. "
                   "이미 끝냈거나 사용자가 바꾼 것은 새 말을 따릅니다. 이 목록을 사용자에게 옮겨 적지 마세요.\n" + "\n".join(lines))
    for note in (probe_note(prompt), usage_note(sid)):
        if note:
            out.append(note)
    note = width_note(path)
    if note:
        out.append(note)
    if not out:
        return
    sys.stdout.write(json.dumps({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit",
                                                        "additionalContext": "\n\n".join(out)}}, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
    sys.exit(0)

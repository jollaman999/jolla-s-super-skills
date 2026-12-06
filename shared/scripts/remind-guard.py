#!/usr/bin/env python3
# UserPromptSubmit 훅. 사용자가 미리 해 둔 지시("끝나면 ~해", "~하면서 해", "앞으로 ~", "병렬로", "이 브랜치에")를
# 세션마다 파일에 모아 두고, 사용자 메시지가 올 때마다 Claude 에게 다시 보여 준다.
#
# 2026-11-22 ~ 12-06 세션 37개에서 사용자가 같은 지시를 다시 보낸 경우가 18건이었다.
# "끝나면 새버전으로 띄워" 가 한 세션에서 5번, "끝나면 문서 업데이트하고 정리해" 가 3번, "병렬로 빠르게 진행해" 가 3번,
# "아까 두 브랜치에 푸시하라고 한거는" 처럼 미리 정해 준 브랜치를 잊은 것도 있었다.
# 지시는 대화 앞쪽에 묻히고, 대화가 길어져 요약되면 빠진다. 파일에 두면 요약 뒤에도 남는다.
#
# 모으는 지시: 아래 말이 든 문장. 물음표로 끝나는 문장(질문)과 "계속해", "ㄱㄱ" 같은 진행 말은 뺀다.
#   미뤄 둔 것: 끝나면, 다 되면, 하고 나서, 한 다음, 나중에 ...
#   계속 지킬 것: 하면서, 할 때마다, 앞으로, 항상, 매번, 병렬로, 바로바로 ...
#   대상·방식을 정한 것: 브랜치, 기준으로, (폴더·repo)에서, 에 반영·푸시, 로 올려, A 말고 B 쪽에, ~방식으로 해 ...
# 오래된 것부터 8개까지, 24시간 안의 것만 둔다. 같은 문장은 한 번만 적는다.
#
# 입력: 훅 JSON (stdin). prompt, session_id 를 쓴다.
# 출력: 모아 둔 지시가 있을 때만 hookSpecificOutput.additionalContext JSON 한 줄. Claude 에게만 가고 화면에는 안 뜬다.
# 상태: $CLAUDE_CONFIG_DIR/remind/<session_id>.json (기본 ~/.claude/remind). 세션이 끝나도 남고, 24시간이 지난 항목은 다음 쓰기 때 빠진다.
# 언제나 0 으로 끝난다. 이 훅이 깨져도 메시지를 막지 않는다.
import json
import os
import re
import sys
import time

MAX_ITEMS = 8
MAX_AGE = 24 * 3600
MAX_LEN = 160

CUE = re.compile(
    r"끝나면|끝나고|끝내고|다\s*되면|되면\s*바로|마치면|마치고|하고\s*나서|하고\s*나면|한\s*다음|한\s*뒤|나중에|다음부터"
    r"|하면서|할\s*때마다|앞으로|항상|매번|병렬로|바로바로|기본으로"
    r"|말고\s+\S+.{0,30}?(?:쪽에|쪽으로|로\s)|방식으로\s*(?:해|하자|가|진행)"
    r"|브랜치|기준으로|(?:폴더|레포|repo|작업\s*트리|워크트리)\s*(?:에서|로|에)\b|에\s*(?:반영|푸시|커밋)|로\s*(?:올려|푸시|커밋)"
)
# 진행 말·짧은 답은 지시가 아니다
NOT_ORDER = re.compile(r"^(?:ㄱ+|ㅇ+|계속\s*(?:해|진행해?|하자)?|진행해?|\d+|[a-c])$")
SID_OK = re.compile(r"^[A-Za-z0-9_-]{1,80}$")


def state_path(sid):
    base = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")
    return os.path.join(base, "remind", sid + ".json")


def orders(prompt):
    """프롬프트에서 미리 해 둔 지시로 보이는 문장만 뽑는다."""
    text = re.sub(r"<pasted_content[^>]*>.*?</pasted_content>", " ", prompt, flags=re.S)
    text = re.sub(r"```.*?```", " ", text, flags=re.S)
    out = []
    for seg in re.split(r"[\n]+|(?<=[.!])\s+|,\s*", text):
        seg = seg.strip()
        if len(seg) < 4 or NOT_ORDER.match(seg) or seg.endswith("?"):
            continue
        if not CUE.search(seg):
            continue
        out.append(seg[:MAX_LEN])
    return out


def load(path):
    try:
        with open(path, encoding="utf-8") as f:
            items = json.load(f)
        return [x for x in items if isinstance(x, dict) and isinstance(x.get("text"), str)]
    except (OSError, ValueError):
        return []


def save(path, items):
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(items, f, ensure_ascii=False)
    os.replace(tmp, path)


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
    items = [x for x in load(path) if now - float(x.get("t", 0)) < MAX_AGE]
    seen = {x["text"] for x in items}
    new = [o for o in orders(prompt) if o not in seen]
    if new:
        items += [{"t": now, "text": o} for o in new]
        items = items[-MAX_ITEMS:]
        try:
            save(path, items)
        except OSError:
            pass
    if not items:
        return
    lines = [f"{k}) ({time.strftime('%m-%d %H:%M', time.localtime(float(x['t'])))}) {x['text']}" for k, x in enumerate(items, 1)]
    msg = (
        "[remind-guard] 이 세션에서 사용자가 미리 해 둔 지시입니다 (오래된 것부터). "
        "지금 하는 일에 걸리는 것이 있으면 그대로 지키세요. 조건(끝나면·하고 나서 등)이 채워졌으면 다시 묻지 말고 실행한 뒤 보고에 적습니다. "
        "정해 준 브랜치·폴더·기준이 있으면 그곳에서 합니다. 이미 끝냈거나 사용자가 나중에 바꾸거나 취소한 것은 새 말을 따릅니다. "
        "이 목록을 사용자에게 그대로 옮겨 적지는 마세요.\n" + "\n".join(lines)
    )
    sys.stdout.write(json.dumps({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit",
                                                        "additionalContext": msg}}, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
    sys.exit(0)

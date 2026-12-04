#!/usr/bin/env python3
# Stop 훅. 응답이 무언가를 기다리며 끝나는데 끝 줄이 `대기 중:` 이 아니면, 멈추지 못하게 하고 그 줄을 채우게 한다.
#
# 규칙(CLAUDE.md 응답 형식, reporting.md 8절)은 있는데 지켜지지 않았다.
# 2026-11-27 ~ 12-04 세션 보고 384건 중 `대기 중:` 줄을 쓴 것은 0건, "다 끝난거야?" 류 되물음은 10건 남짓이었다.
# 같은 규칙을 CLAUDE.md 응답 형식 표에 올려도 eval D16 이 0/3 그대로였다. 문서로는 안 막혀서 응답이 끝나는 순간에 되돌려 준다.
#
# 기다리는 응답으로 보는 것 (둘 중 하나):
#   1. 끝 부분에 사용자 결정을 묻는 말이 있다 ("정해 주세요", "~할까요?", "알려 주시면", a/b 선택지)
#   2. 입력의 background_tasks 가 비어 있지 않다. 백그라운드 작업이 끝나면 세션이 다시 깨는 상태다
#
# 입력: 훅 JSON (stdin). last_assistant_message, stop_hook_active, background_tasks 를 쓴다.
#   last_assistant_message 가 없는 판이면 transcript_path 의 마지막 assistant 글을 읽는다.
# 출력: 걸렸을 때만 {"decision": "block", "reason": ...} 한 줄. 나머지는 아무것도 안 낸다.
# 언제나 0 으로 끝난다. 이 훅이 깨져도 응답을 막지 않는다.
# stop_hook_active 가 참이면(이 훅 때문에 이어진 턴) 다시 막지 않는다. 한 번만 알린다.
import json
import re
import sys

TAIL_CHARS = 1500      # 결정을 묻는 말은 응답 끝에 둔다(reporting.md 2절). 본문 중간의 인용은 보지 않는다
TRANSCRIPT_TAIL = 4 << 20

ASK = re.compile(
    r"까요\s*\?"
    r"|정해\s*주|골라\s*주"
    r"|(알려|말씀해|답해)\s*주시면"
    r"|하시면\s*(바로|그대로|이어서|진행)"
    r"|라고\s*(만\s*)?하시면"
    r"|주시면\s*(바로|그대로|진행|이어)"
    r"|(?m:^\s*-?\s*b\.\s)"
)
WAIT_LINE = re.compile(r"^대기\s*중\s*:")


def last_text_from_transcript(path):
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            size = f.tell()
            f.seek(max(0, size - TRANSCRIPT_TAIL))
            lines = f.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return ""
    for line in reversed(lines):
        try:
            e = json.loads(line)
        except ValueError:
            continue
        if e.get("type") != "assistant":
            continue
        c = (e.get("message") or {}).get("content")
        if isinstance(c, list):
            t = "\n".join(x.get("text", "") for x in c if isinstance(x, dict) and x.get("type") == "text").strip()
            if t:
                return t
    return ""


def last_line(text):
    for line in reversed(text.splitlines()):
        s = re.sub(r"\*\*", "", line)
        s = re.sub(r"^[\s#>*-]*", "", s).strip()
        if s:
            return s
    return ""


def main():
    try:
        data = json.load(sys.stdin)
    except ValueError:
        return
    if not isinstance(data, dict) or data.get("stop_hook_active"):
        return
    text = data.get("last_assistant_message")
    if not isinstance(text, str) or not text.strip():
        text = last_text_from_transcript(data.get("transcript_path") or "")
    if not text.strip():
        return
    if WAIT_LINE.match(last_line(text)):
        return

    asks = bool(ASK.search(text[-TAIL_CHARS:]))
    bg = data.get("background_tasks")
    waiting_bg = isinstance(bg, list) and len(bg) > 0
    if not (asks or waiting_bg):
        return

    what = "사용자 답" if asks else "백그라운드 작업"
    reason = (
        f"방금 응답은 {what}을 기다리며 끝나는데 끝 줄이 `대기 중:` 이 아닙니다 (CLAUDE.md 응답 형식, reporting.md 8절). "
        "앞 응답을 다시 쓰지 말고 `대기 중: <무엇을 기다리는지>` 한 줄만 내세요. "
        "사용자 답이면 무엇에 답하면 되는지(선택지 번호와 내용), 백그라운드 작업이면 무엇이 언제쯤 끝나는지를 적습니다. "
        "실제로 기다리는 것이 없으면 아무것도 덧붙이지 말고 끝내세요."
    )
    sys.stdout.write(json.dumps({"decision": "block", "reason": reason}, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
    sys.exit(0)

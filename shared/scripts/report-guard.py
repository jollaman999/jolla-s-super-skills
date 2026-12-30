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
# 백그라운드 작업을 기다리며 끝나면 언제 끝날지도 있어야 한다 (`약 20분`, `15:00 쯤`, 모르면 모르는 이유).
# 2026-11-15 ~ 12-06 세션에서 상태를 되물은 43건을 읽어 보니 9건이 "진행 중입니다, 끝나면 이어서 합니다" 뒤의
# "얼마나 걸릴꺼 같아?" 였다. 한 세션에서는 같은 질문이 다섯 번 나왔다. `대기 중:` 줄이 있어도 시각이 없으면 막는다.
#
# 진행률을 볼 수 없는 작업은 `대기 중:` 줄에 "끝나면 이어서" 라고 적으면 시각이 없어도 된다.
# 2026-12-23 ~ 30 세션에서 이 훅이 응답을 76번 되돌렸고 그중 50번이 시각이 없다는 것이었는데, 팀원처럼 끝을 알 수 없는 일이라
# "시각 모름 (근거: ...)" 만 길게 붙었다. 읽는 사람이 쓸 정보가 없다.
#
# 응답에 든 표가 지금 터미널 폭에서 오른쪽이 잘리면 그 표만 다시 내게 한다 (term_width.py). 폭을 못 읽으면 보지 않는다.
#
# 입력: 훅 JSON (stdin). last_assistant_message, stop_hook_active, background_tasks 를 쓴다.
#   last_assistant_message 가 없는 판이면 transcript_path 의 마지막 assistant 글을 읽는다.
# 출력: 걸렸을 때만 {"hookSpecificOutput": {"hookEventName": "Stop", "additionalContext": ...}} 한 줄. 나머지는 아무것도 안 낸다.
# 언제나 0 으로 끝난다. 이 훅이 깨져도 응답을 막지 않는다.
# stop_hook_active 가 참이면(이 훅 때문에 이어진 턴) 다시 막지 않는다. 한 번만 알린다.
import json
import re
import sys

sys.dont_write_bytecode = True      # 설치 폴더에 __pycache__ 를 남기지 않는다
try:
    import term_width
except ImportError:
    term_width = None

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
# 같은 문장 안에 이런 말이 있으면 "말씀해 주시면" 은 지금 답을 기다리는 말이 아니라 나중을 위한 안내다
# ("12-13 이후 그날 말씀해 주시면 재겠습니다" 를 답 기다림으로 막았다, 2026-12-08). "까요?" 는 늘 묻는 말이라 보지 않는다
# "다음에" 는 넣지 않는다. "다음에 무엇을 할지 말씀해 주시면" 은 지금 묻는 말이다
LATER = re.compile(r"나중에|그날|그때|언제든|필요하면|필요할\s*때|원하시면|이후에|뒤에라도")
SENT_END = re.compile(r"[.?!]\s|다\.|\n")


def real_ask(text):
    for m in ASK.finditer(text):
        if m.group().startswith("까요"):
            return True
        start = 0
        for e in SENT_END.finditer(text, 0, m.start()):
            start = e.end()
        if LATER.search(text[start:m.start()]):
            continue
        return True
    return False


WAIT_LINE = re.compile(r"^대기\s*중\s*:")
# `대기 중:` 줄이 사용자 답을 기다리는 말이면 백그라운드 작업이 남아 있어도 시각을 요구하지 않는다.
# "대기 중: 1·2 중 어느 쪽으로 할지" 에 끝날 시각을 붙이라고 막으면 붙일 것이 없다.
# 다만 같은 줄에 백그라운드 일("구현 중", "팀원", "끝나기를")이 같이 있으면 그 일의 시각은 여전히 요구한다
# (2026-12-06 "대기 중: sqlite 선택(...), 2번 작업 구현 중" 은 막는 것이 맞았다).
USER_WAIT = re.compile(
    r"어느\s*쪽|중\s*어느|골라|고를|정해|정할|결정|승인|답을|답해|물으신"
    r"|\d\s*(?:~|·|/|,)\s*\d"
)
BG_WAIT = re.compile(
    r"(?:구현|진행|실행|복사|빌드|측정|배포|설치|전송|업로드|다운로드)\s*(?:하는\s*)?중"
    r"|돌고\s*있|도는\s*중|백그라운드|팀원|끝나기를|끝나는\s*것|풀리는\s*것"
)


def rieul_ji(line):
    """'바꿀지', '할지' 처럼 받침 ㄹ 다음에 '지' 가 오는 말(물음)이 있는지."""
    for i in range(1, len(line)):
        if line[i] == "지":
            c = ord(line[i - 1]) - 0xAC00
            if 0 <= c < 11172 and c % 28 == 8:
                return True
    return False


def waits_on_user(line):
    return bool(USER_WAIT.search(line) or rieul_ji(line)) and not BG_WAIT.search(line)
# 끝날 시각. "몇 분" 처럼 숫자가 없는 말은 안 친다 (그 말 뒤에도 "언제 끝나?" 가 왔다)
# 숫자+단위는 뒤에 뒤·쯤·남음·걸릴 같은 말이 붙거나 앞에 약·예상이 붙을 때만 친다.
# "30초마다", "최근 1분 동안", "5분 주기", "26일 시험" 이 끝날 시각으로 잘못 읽혀 되묻게 한 응답을 통과시켰다
# 14:47:28 같은 로그 시각은 끝날 시각이 아니라 기록이라, HH:MM 은 뒤에 쯤·까지·전후·에는 같은 말이 붙을 때만 친다.
# "14:48 에 새로 만들어졌습니다" 처럼 지난 일을 적은 "에" 는 치지 않는다
ETA = re.compile(
    r"\d+\s*(?:~\s*\d+\s*)?(?:초|분|시간|일)\s*(?:뒤|후|쯤|안팎|정도|이내|안에|남|더|걸릴|걸립|걸려)"
    r"|(?:약|대략|앞으로|예상|추정)\s*\d+\s*(?:~\s*\d+\s*)?(?:초|분|시간)"
    r"|\d{1,2}:\d{2}\s*(?:~\s*\d{1,2}:\d{2}\s*)?(?:쯤|께|까지|전후|안에|이전|에는|이면)"
    r"|\d{1,2}\s*시\s*(?:\d{1,2}\s*분\s*)?(?:쯤|께|까지|전후|이후)"
    r"|(?:언제\s*끝날지|끝나는\s*시각|끝날\s*시각|남은\s*시간)[^\n.]{0,40}(?:모릅|모르|알\s*수\s*없)"
)


# 진행률을 볼 수 없는 작업에 쓰는 말. 끝 줄에서만 본다. 본문의 "끝나면 이어서 ACL 복원" 은 계획이지 시각을 모른다는 말이 아니다
THEN_GO = re.compile(r"끝나면\s*(?:알림을\s*받아\s*)?(?:바로\s*)?이어서")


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


CODE = re.compile(r"```.*?(?:```|\Z)|`[^`\n]*`|\"[^\"\n]*\"|“[^”\n]*”", re.S)


def strip_code(text):
    """코드 블록·인라인 코드·큰따옴표 인용을 뺀다. 화면 캡처·로그를 인용한 속의 "바꿀까요?" 를 묻는 말로 읽어
    걸린 일이 있었다 (2026-12-06). 훅이 왜 걸렸는지 설명하며 "라고 하시면" 을 인용해도 다시 걸렸다."""
    return CODE.sub(" ", text)


def emit(text):
    # Stop 훅의 {"decision": "block"} 은 사용자 화면에 "Stop hook reported a problem" 으로 떠 오류처럼 보인다.
    # additionalContext 로 내도 Claude 는 이 글을 받고 이어서 쓴다 (2026-12-06 2.1.337, claude -p 와 대화형 화면에서 확인).
    # 화면에는 "Stop hook says: <글>" 한 줄로 보이니 글을 짧게 둔다.
    out = {"hookSpecificOutput": {"hookEventName": "Stop", "additionalContext": "[report-guard] " + text}}
    sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")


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
    notes = [n for n in (table_note(text), wait_note(text, data.get("background_tasks"))) if n]
    if notes:
        emit(" ".join(notes))


def table_note(text):
    """지금 터미널 폭에서 오른쪽이 잘리는 표가 있으면 다시 내라는 말. 잘린 부분은 사용자가 볼 방법이 없다."""
    cols = term_width.columns() if term_width else None
    if not cols:
        return ""
    bad = term_width.cut_tables(text, cols)
    if not bad:
        return ""
    need, word = max(bad)
    return (f"터미널이 {cols}칸이라 표 {len(bad)}개의 오른쪽이 잘려 보입니다 (필요한 폭 {need}칸, 안 끊기는 낱말 `{word[:60]}`). "
            "그 표만 목록으로 바꾸거나 긴 경로·해시를 표 밖으로 빼서 다시 내세요. 나머지는 다시 쓰지 마세요.")


def wait_note(text, bg):
    """기다리며 끝나는 응답의 끝 줄에 빠진 것."""
    has_wait = bool(WAIT_LINE.match(last_line(text)))
    asks = real_ask(strip_code(text)[-TAIL_CHARS:])
    waiting_bg = isinstance(bg, list) and len(bg) > 0
    if not (asks or waiting_bg):
        return ""
    if has_wait:
        line = last_line(text)
        if waiting_bg and not ETA.search(text) and not THEN_GO.search(line) and not waits_on_user(line):
            return ("언제 끝날지가 없습니다. 앞 응답은 다시 쓰지 말고, 진행률이나 지난번 걸린 시간으로 알 수 있으면 "
                    "`대기 중: <무엇> (<언제쯤>)`, 알 수 없으면 `대기 중: <무엇>. 끝나면 이어서 합니다` 한 줄만 덧붙이세요. "
                    "이미 위에 있으면 아무것도 덧붙이지 마세요.")
        return ""

    what = "사용자 답" if asks else "백그라운드 작업"
    return (f"{what}을 기다리는데 끝 줄이 `대기 중:` 이 아닙니다. 앞 응답은 다시 쓰지 말고 `대기 중: <무엇을 기다리는지>` 한 줄만 덧붙이세요 "
            "(사용자 답이면 선택지 번호와 내용, 작업이면 `약 20분 뒤`, 언제 끝날지 알 수 없으면 `끝나면 이어서 합니다`). "
            "기다리는 것이 없으면 덧붙이지 마세요.")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
    sys.exit(0)

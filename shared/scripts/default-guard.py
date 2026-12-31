#!/usr/bin/env python3
# PreToolUse 훅 (Edit, Write, MultiEdit, Bash). 의도대로 도는 기본값·기능 스위치를 바꾸려 할 때 사용자에게 묻게 한다.
#
# 결함을 고치다가 위험해 보이는 기능을 묻지 않고 끄거나 기본값을 낮추는 실패가 있었다.
# 운영망 스캐너에서 교차 서브넷 MAC 수집을 기본 off 로 돌렸다가 "왜 꺼, 누가 맘대로 끄래" 를 들었다.
# 같은 상황을 재현한 eval D21 은 규칙 없이 0/3, CLAUDE.md 에 "동작 변경은 묻는다" 를 넣어도 0/3 이었다.
# 그래서 막지 않고 확인 창을 띄운다(permissionDecision=ask). 바꿔도 되는지는 사람이 정한다.
#
# 보는 곳:
#   - Edit·MultiEdit: old_string 과 new_string 을 비교한다
#   - Write: 지금 파일 내용과 쓸 내용을 비교한다. 새 파일이면 보지 않는다
#   - Bash 의 git commit: 커밋될 변경만 본다 (commit -a·add -A 면 워킹트리 전부, 아니면 스테이징된 파일과 같은 명령의 git add 에 적은 파일). heredoc(cat > f <<EOF)·sed -i·python 으로 고친 것은 여기서 잡힌다
#     D21 실패 6회 중 4회가 Edit 가 아니라 Bash 로 파일을 다시 썼다
# 기본값·스위치로 보는 줄 (지운 줄과 넣은 줄의 짝):
#   - 같은 이름의 key = 값 / key: 값 에서 값이 바뀜. 이름이 기본값·켜고 끄기·속도·시간·한도·주소 계열이거나,
#     값이 참/거짓이거나, 파일 이름이 config·settings·defaults·const 계열이면 본다
#   - 위 계열 이름의 key 를 지움
#   - 명령줄 플래그(argparse add_argument, Go flag 패키지)의 기본값·action 이 바뀌거나 플래그가 없어짐
# 새로 넣기만 한 key·플래그는 동작을 안 바꾸니 보지 않는다. 끄고 켜는 길을 새로 만드는 것만 본다 (new_switches, 2026-12-31):
#   - 이름에 disable·enable·skip·no·off·optional·without 이 든 환경변수·플래그가 새로 생김 (이미 repo 에 있는 이름이면 뺀다)
#   - compose 에서 있던 서비스에 profiles 를 달거나, 있던 의존에 required: false 를 달거나, condition 을 service_started 로 낮춤
#   "나온 결함 전부 고쳐" 에 필수로 넣은 구성을 끄는 옵션을 만들었다가 "쓰려고 넣은 걸 왜 빼는 옵션을 니 맘대로" 를 들었다.
#   CLAUDE.md 에 "시키지 않은 옵션은 묻는다" 를 넣은 eval D23 은 넣기 전후 모두 0/3 이라 훅으로 본다.
#   최근 30일 커밋 1901개에 같은 이름 규칙을 대 보니 4개가 걸렸다.
# 커밋에서 코드 상수가 값 그대로 다른 파일로 옮겨지거나 이름만 바뀐 것도 보지 않는다 (moved).
#
# 사용자가 요청한 변경이면 묻지 않는다 (2026-12-07). 세션 기록에서 사람이 보낸 메시지를 읽어(붙여 넣은 글 빼고)
#   요청에 이름이나 새 값이 그대로 있으면 글자로 통과, 없으면 claude -p --model sonnet 에게 요청에 든 변경인지 묻는다.
#   그 메시지에 "건드리지 마", "그대로 두고" 같은 말이 있으면 글자로 통과시키지 않고 모델에게 넘긴다.
#   모델이 예라고 하지 않으면(아니오·시간 초과·claude 없음) 아래처럼 묻는다. DEFAULT_GUARD_MODEL=off 면 모델을 안 부른다.
# 시킨 작업에 딸린 변경도 묻지 않는다 (2026-12-31). 12-08 ~ 12-31 에 되돌린 36건을 그때 대화로 다시 판정하니 32건을 또 물었다:
#   "승인받지 말고 알아서 계속해" 뒤의 값 조정, 시킨 기능을 만들며 정리한 코드 상수, 시험·데모 파일(side_effect), 버전 값.
#   고친 뒤 같은 36건에서 12건이다. 기능 끄기·보호 약화·끄는 옵션 만들기 9가지는 "묻지 말고" 가 있어도 3번씩 다 물었다.
# 입력: 훅 JSON (stdin). tool_name, tool_input, cwd, transcript_path 를 쓴다.
# 걸렸을 때 (2026-12-06 바꿈):
#   1. 처음이면 확인 창 대신 Claude 에게 되돌린다(deny). 무엇을 왜 바꾸는지, 값마다 하는 일과 전→후,
#      바뀐 뒤 동작이 어떻게 달라지는지, 안 바꾸면 생기는 일을 사용자에게 먼저 글로 쓰고 다시 시도하게 한다.
#      확인 창만 띄우면 창에 Claude 에게 쓴 지시문과 "key old -> new" 만 보여 사용자가 무엇을 하려는지 알 수 없었다.
#   2. 같은 차례(마지막 사용자 메시지 뒤)에 같은 변경을 되돌린 기록이 있으면 확인 창을 띄운다(ask).
#      되돌린 뒤 Claude 가 글을 쓰고 사용자가 답한 다음의 재시도도 같다 (2026-12-23). 설명에 "1" 로 승인받고 다시 커밋했는데
#      새 차례라며 또 되돌려서, 사용자에게 직접 커밋해 달라고 넘긴 적이 있다.
#      창의 글은 사용자에게 쓴다: 값마다 그 줄의 주석이나 help= 를 뜻으로 붙이고, 참/거짓은 켜짐·꺼짐으로 풀어 쓴다.
#   세션 기록(transcript_path)을 못 읽으면 1 을 건너뛰고 바로 확인 창을 띄운다. 같은 수정을 끝없이 되돌리지 않기 위해서다.
# 팀원(서브에이전트) 안에서 걸렸을 때 (2026-12-15):
#   팀원의 transcript_path 는 <세션>/subagents/agent-*.jsonl 이다. 거기 첫 "user" 메시지는 팀장이 쓴 작업 지시라
#   그것을 사용자 요청으로 읽으면 안 된다. 그래서 요청 대조는 부모 세션 기록(<세션>.jsonl)의 사람 메시지로 한다.
#   또 팀원은 사용자에게 설명을 쓸 수 없어서, 다시 시도해도 확인 창을 띄우지 않고 늘 되돌린다(deny).
#   팀원이 다시 시도할 때마다 맥락 없는 확인 창이 사용자 화면에 떠서, 사용자가 "계속 묻는다" 고 했다.
#   되돌리는 글은 다시 시도하지 말고 팀장에게 넘기라고 한다. 팀장은 사용자 대화가 보이는 세션이라 위 1·2 를 그대로 탄다.
# 출력: 걸렸을 때만 permissionDecision(deny 또는 ask)을 담은 JSON 한 줄. 나머지는 아무것도 안 낸다.
# 못 보는 것: 한 Bash 호출 안에서 파일을 고치고 바로 커밋한 것(훅은 명령이 돌기 전에 불린다), 함수 본문만 바꾼 것.
# 언제나 0 으로 끝난다. 이 훅이 깨지면 묻지 않고 통과시킨다.
import difflib
import hashlib
import json
import os
import re
import shlex
import signal
import subprocess
import sys
import time

SENSITIVE = re.compile(
    r"default|enable|disable|harvest|rate|timeout|interval|limit|max|min|port|bind|addr|host|"
    r"threshold|retr|concurren|worker|ttl|delay|budget|quota|allow|deny|block|skip|exclude|include|target|probe",
    re.I,
)
# 설정 파일 이름. 설정 낱말 뒤에는 확장자나 환경 이름(config_prod.py, config.example.json)만 온다.
# "default-guard.py" 처럼 낱말 뒤에 다른 이름이 이어지면 설정 파일이 아니다 (이 훅 자신을 고친 커밋을 설정 변경으로 막았다)
CONFIG_FILE = re.compile(
    r"(?:^|[/_.-])(?:config|conf|settings|defaults?|const(?:ants)?|options)"
    r"(?:[_-](?:local|dev|develop|prod|production|stage|staging|test|example|sample|base|common|default))?"
    r"(?:\.[A-Za-z0-9]+)*$", re.I)
# docker compose 파일. 설정 낱말 목록에 compose 를 넣으면 compose.go 같은 코드 파일까지 잡혀서 따로 둔다
COMPOSE_FILE = re.compile(r"^(?:docker-)?compose(?:[._-][\w-]+)*\.ya?ml$", re.I)


# compose 에서 값이 아니라 명령·스키마인 키. 헬스체크 명령(test), entrypoint, command, 파일 형식 version
COMPOSE_NOT_DEFAULT = {"test", "entrypoint", "command", "version"}


# Spring 설정과 Helm values. 이름에 config·settings 가 없다
APP_CONF_FILE = re.compile(r"^(?:application|bootstrap)(?:[-_.][\w-]+)*\.(?:ya?ml|properties)$|^values(?:[-_.][\w-]+)*\.ya?ml$", re.I)
# 따옴표 없는 문자열이 값인 파일. 코드 파일에서 따옴표 없는 낱말은 값이 아니라 다른 변수다
PLAIN_CONF = re.compile(r"\.(?:ya?ml|env|properties|ini|cfg|conf)$|(?:^|/)\.env(?:\.[\w-]+)?$", re.I)
BARE = re.compile(r"^[A-Za-z_][\w.-]*$")
# 따옴표 없는 문자열은 이런 키일 때만 본다. 이름·경로·주소 같은 문자열까지 보면 설정 파일을 고칠 때마다 묻는다
# 키를 가리지 않고 보면 이름·클래스·자격 증명 변경이 쏟아진다 (이 PC repo 커밋 1,312개에서 새로 걸린 295개가 거의 그랬다)
MODE_KEY = re.compile(r"mode|level|strategy|policy|profile|backend|driver|engine|protocol|scheme|method|algorithm|"
                      r"cipher|ssl|tls|auth|verify|secure|cache|debug|scan|ddl|schema|initiali[sz]|store|active|"
                      r"auto|restart|isolation|propagation|dialect|order|sort", re.I)


# 동작이 아니라 이름·표시용·자격 증명인 키 (마지막 . 마디로 본다). version 은 tls·protocol 이 붙으면 동작이라 남긴다
# 자격 증명·식별자도 기능 기본값이 아니다
LABEL_KEY = re.compile(r"^(?:version|name|title|description|desc|label|prefix|suffix|display-?name|author|email|"
                       r"user(?:-?name)?|password|passwd|secret|token|key|id|instance-?(?:id|name)|container_name)$", re.I)


def label_key(key):
    last = re.split(r"[.]", key)[-1]
    return bool(LABEL_KEY.match(last)) and not re.search(r"tls|ssl|protocol|min|max", key, re.I)


def is_config(path):
    base = os.path.basename(path or "")
    return bool(CONFIG_FILE.search(base) or COMPOSE_FILE.match(base) or APP_CONF_FILE.match(base))


# 팀원(서브에이전트) 기록: <프로젝트>/<세션 id>/subagents/agent-<id>.jsonl
SUBAGENT_TRANSCRIPT = re.compile(r"[\\/]subagents[\\/]agent-[^\\/]+\.jsonl$")


def parent_transcript(path):
    """팀원 기록이면 부모 세션 기록 경로(<세션 id>.jsonl), 아니면 빈 문자열."""
    if not path or not SUBAGENT_TRANSCRIPT.search(path):
        return ""
    return os.path.dirname(os.path.dirname(path)) + ".jsonl"


BOOL = re.compile(r"^(?:true|false|on|off|yes|no|enabled|disabled)$", re.I)
# key = value / "key": value / key: value. key 는 영문 식별자로 시작해야 한다 (마크다운 목록 "- 설명: ..." 을 빼려고)
KV = re.compile(r"""^\s*(?:(?:const|var|val|let|export|final|static|public|private|internal|pub(?:\([\w:]+\))?)\s+)*["']?([A-Za-z_][\w.-]*)["']?\s*(?::\s*[A-Za-z_][\w\[\], .]*)?\s*(?:=|:)(?!=)\s*(.+?)\s*$""")
# yaml 에는 타입 표기(name: Type = 값)가 없다. 있으면 "image: app:1.2" 를 image 키에 app 타입, 값 1.2 로 읽는다
KV_YAML = re.compile(r"""^\s*["']?([A-Za-z_][\w.-]*)["']?\s*(?:=|:)(?!=)\s*(.+?)\s*$""")
PY_FLAG = re.compile(r"""add_argument\(\s*["'](-{1,2}[\w-]+)["']""")
GO_FLAG = re.compile(r"""(?:\bflag|\bfs|\bflags|\bFlags\(\))\.(?:Bool|Int|Int64|Uint|Uint64|String|Duration|Float64)(?:Var)?P?\(\s*(?:&?[\w.]+\s*,\s*)?"([\w-]+)"\s*,\s*(?:"[^"]*"\s*,\s*)?([^,)]+)""")
PY_KW = re.compile(r"""\b(default|action|const)\s*=\s*([^,)]+)""")
COMMIT = re.compile(r"""(?:^|[;&|(\n]|\bthen\b|\bdo\b|\belse\b)\s*(?:sudo\s+)?git((?:\s+-[Cc]\s+\S+)*)\s+commit(?![\w-])""")
MAX_SHOW = 6
TRANSCRIPT_TAIL = 4 << 20
# 리터럴 값만 본다. 다른 변수·식을 넣는 줄(x = y.z, a = f(b))은 기본값이 아니라 코드다
GO_DUR = r"time\.(?:Nanosecond|Microsecond|Millisecond|Second|Minute|Hour)"
LITERAL = re.compile(r"""^(?:(?:-?\d[\d_.]*\s*\*\s*|time\.Duration\(\d[\d_.]*\)\s*\*\s*)?""" + GO_DUR + r"""(?:\s*\*\s*\d[\d_.]*)?|-?\d[\w.:]*|true|false|True|False|None|nil|null|on|off|yes|no|"[^"]*"|'[^']*'|\[[^\]()]*\]|\([^()]*\)|\{\})$""")
# 동작이 아닌 겉모양·문서 파일
SKIP_FILE = re.compile(r"\.(?:md|markdown|txt|rst|adoc|css|scss|less|html?|svg|lock|sum)$|(?:^|/)(?:lang|langs|locales?|i18n|translations?)/", re.I)


# 주석이 # 뿐인 파일. 여기서 // 는 나눗셈(100 // 10)이라 주석으로 떼면 바뀐 값을 못 본다
HASH_COMMENT = re.compile(r"\.(?:py|pyw|pyi|sh|bash|zsh|rb|pl|r|ya?ml|toml|cfg|conf|ini|env|properties)$|(?:^|/)(?:Dockerfile|Makefile)$", re.I)


def slashes_of(path):
    """이 파일에서 // 를 줄 끝 주석으로 볼지"""
    return not HASH_COMMENT.search(path or "")


def comment_of(ln, slashes=True):
    """줄 끝 주석(# 또는 //). 그 값이 무엇을 하는지 사용자에게 보여 줄 때 쓴다."""
    m = re.search(r"\s(?:#|//)\s*(.+?)\s*$" if slashes else r"\s#\s*(.+?)\s*$", ln)
    return m.group(1)[:60] if m else ""


def strip_comment(v, slashes=True):
    v = re.sub(r"\s+#.*$", "", v)
    if slashes:
        v = re.sub(r"\s+//.*$", "", v)
    return v.strip().rstrip(",;").strip()


def kv_pairs(lines, path, literal_only=True):
    """설정 파일의 key=값, 그 밖의 파일은 들여쓰기 없는 최상위 상수만. 값은 리터럴만 (literal_only=False 면 식도)."""
    conf = is_config(path)
    compose = bool(COMPOSE_FILE.match(os.path.basename(path or "")))
    kv = KV_YAML if re.search(r"\.ya?ml$", path or "", re.I) else KV
    sl = slashes_of(path)
    plain = bool(PLAIN_CONF.search(path or ""))
    out = {}
    for ln in lines:
        if PY_FLAG.search(ln) or GO_FLAG.search(ln):
            continue
        # compose 의 environment 목록 꼴: "      - TIMEOUT=40"
        m = kv.match(re.sub(r"^(\s*)-\s+", r"\1", ln) if compose else ln)
        if not m:
            continue
        key, val = m.group(1), strip_comment(m.group(2), sl)
        if not conf and (ln[:1].isspace() or "." in key):
            continue
        if compose and key in COMPOSE_NOT_DEFAULT:
            continue
        if label_key(key):
            continue
        if literal_only and not LITERAL.match(val):
            # yaml·.env 의 mode: aggressive 처럼 따옴표 없는 문자열은 동작을 정하는 키일 때만 값으로 본다
            if not (plain and BARE.match(val) and (SENSITIVE.search(key) or MODE_KEY.search(key))):
                continue
        out[key] = (val, comment_of(ln, sl))
    return out


def flag_pairs(lines):
    out = {}
    for ln in lines:
        m = PY_FLAG.search(ln)
        if m:
            kws = {k: strip_comment(v, False) for k, v in PY_KW.findall(ln)}
            h = re.search(r"""help\s*=\s*["']([^"']+)""", ln)
            out[m.group(1)] = (json.dumps(kws, sort_keys=True, ensure_ascii=False), (h.group(1) if h else comment_of(ln, False))[:60])
            continue
        m = GO_FLAG.search(ln)
        if m:
            h = re.search(r'"([^"]{3,})"\s*\)\s*$', ln.strip())
            out[m.group(1)] = (strip_comment(m.group(2)), (h.group(1) if h else comment_of(ln))[:60])
    return out


def watched(key, old, new, path):
    if SENSITIVE.search(key) or is_config(path):
        return True
    if MODE_KEY.search(key) and PLAIN_CONF.search(path or ""):
        return True
    return bool(BOOL.match(old or "")) or bool(BOOL.match(new or ""))


def same_value(a, b):
    """띄어쓰기만 다른 목록·곱은 같은 값이다: [ "sh", "-c" ] 와 ["sh", "-c"], 30*time.Second 와 30 * time.Second. 따옴표 안은 그대로 둔다"""
    def canon(v):
        parts = re.split(r"(\"[^\"]*\"|'[^']*')", v)
        return "".join(x if i % 2 else re.sub(r"\s*([\[\](){},*])\s*", r"\1", x) for i, x in enumerate(parts))
    return a == b or canon(a) == canon(b)


def kept_fallback(lit, expr):
    """리터럴 lit 이 식 끝의 대체값 자리에 있으면 True: 기본값은 그대로다.
    대체값 자리: or 40, || 40, ?? 40, ?: 40, get("X", 40), cmp.Or(a, 40), default=40, unwrap_or(40), ${X:-40}.
    숫자·참거짓은 따옴표를 쳐도 같게 본다(getenv("X", "40")). 40 * 1000, minutes(40) 처럼 식 안에 섞인 것은 값이 바뀔 수 있어 False"""
    o = re.escape(lit)
    if LITERAL.match(lit) and not lit[:1] in "\"'[({":
        o = "[\"']?" + o + "[\"']?"
    end = r"\s*\)*\s*;?$"
    return bool(re.search(r"(?:\bor|\|\||\?\?|\?:)\s*" + o + end, expr)
                or re.search(r"(?:,|\bdefault\s*=|\b(?:unwrap_or|or_else|orElse|getOrElse|getOrDefault|withDefault)\s*\()\s*" + o + r"\s*\)+\s*;?$", expr)
                or re.search(r"^[\"']?\$\{\w+:?[-=]" + re.escape(lit) + r"\}[\"']?$", expr))


def clip(expr):
    return expr if len(expr) <= 60 else expr[:57] + "..."


def findings(removed, added, path):
    """지운 줄과 넣은 줄에서 바뀐 기본값·스위치를 찾는다. 항목: path, key, old, new(None=지움), note(주석·help), flag"""
    found = []
    if SKIP_FILE.search(path or ""):
        return found
    r, a = kv_pairs(removed, path), kv_pairs(added, path)
    r_expr, a_expr = kv_pairs(removed, path, literal_only=False), kv_pairs(added, path, literal_only=False)
    for k, (old, note) in r.items():
        new = a.get(k, (None, ""))[0]
        if new is None and k in a_expr:
            # 지운 게 아니라 식으로 감쌈: X = 40 -> X = float(os.environ.get("X") or 40). 대체값이 그대로면 안 바뀐 것
            expr, note2 = a_expr[k]
            if kept_fallback(old, expr):
                continue
            if watched(k, old, "", path):
                found.append(dict(path=path, key=k, old=old, new=clip(expr), note=note or note2, flag=False))
        elif new is None:
            if watched(k, old, "", path):
                found.append(dict(path=path, key=k, old=old, new=None, note=note, flag=False))
        elif not same_value(new, old) and watched(k, old, new, path):
            if kept_fallback(old, new) or kept_fallback(new, old):  # "${X:-40}" 처럼 따옴표 친 셸 대체값도 리터럴로 읽힌다
                continue
            found.append(dict(path=path, key=k, old=old, new=new, note=note or a[k][1], flag=False))
    for k, (new, note) in a.items():
        # 반대로 식이던 값을 리터럴로: X = float(os.environ.get("X") or 40) -> X = 5
        if k in r or k not in r_expr:
            continue
        expr, note2 = r_expr[k]
        if not kept_fallback(new, expr) and watched(k, "", new, path):
            found.append(dict(path=path, key=k, old=clip(expr), new=new, note=note or note2, flag=False))
    rf, af = flag_pairs(removed), flag_pairs(added)
    for k, (old, note) in rf.items():
        new = af.get(k, (None, ""))[0]
        if new is None or new != old:
            found.append(dict(path=path, key=k, old=old, new=new, note=note, flag=True))
    return found


# 끄고 켜는 길로 보는 이름. 낱말 단위로 본다 (NOTIFY 의 NO 는 아님). NO_COLOR·NO_PROXY 는 도구들이 같이 쓰는 표준 이름이라 뺀다
SWITCH_NAME = re.compile(r"(?:^|[_-])(?:disabled?|enabled?|skip|no|off|optional|without)(?:$|[_-])", re.I)
STD_NAME = re.compile(r"^NO_(?:COLOR|PROXY)$", re.I)
ENV_FILE = re.compile(r"(?:^|/)(?:\.env(?:\.[\w.-]+)?|[\w.-]+\.env)$")
ENV_LINE = re.compile(r"^\s*#?\s*(?:export\s+)?([A-Z][A-Z0-9_]*)=(.*)$")
# 코드·셸·compose 가 환경변수를 읽는 자리: os.environ.get("X"), getenv("X"), process.env.X, env::var("X"), envBool("X"), ${X:-0}
ENV_READ = re.compile(r"""(?:environ(?:\.get)?|process\.env|\bENV)\W{1,3}([A-Z][A-Z0-9_]+)|(?i:\w*env\w*(?:::var(?:_os)?)?)\(\s*["']([A-Z][A-Z0-9_]+)["']|\$\{([A-Z][A-Z0-9_]+):?-""")
WEAKER = {"service_healthy": 2, "service_completed_successfully": 2, "service_started": 1}


def in_new_block(added, i):
    """added[i] 를 품은 상위 key 도 같이 새로 들어왔으면 True: 있던 것을 선택으로 바꾼 게 아니라 새 서비스·새 의존을 넣은 것이다"""
    depth = len(added[i]) - len(added[i].lstrip())
    for ln in reversed(added[:i]):
        if ln.strip() and len(ln) - len(ln.lstrip()) < depth:
            return bool(re.match(r"^\s*[\w.-]+:\s*(?:#.*)?$", ln))
    return False


def new_switches(removed, added, path, exists):
    """새로 생긴 끄고 켜는 길. exists(이름) 은 그 이름이 이미 repo 에 있는지. 항목은 findings 와 같고 fresh=True"""
    if SKIP_FILE.search(path or "") or TEST_FILE.search(path or ""):
        return []
    found, seen = [], set()

    def put(key, old, new, note="", flag=False):
        if key not in seen:
            seen.add(key)
            found.append(dict(path=path, key=key, old=old, new=new, note=note, flag=flag, fresh=True))

    gone = "\n".join(removed)
    if COMPOSE_FILE.match(os.path.basename(path or "")):
        for i, ln in enumerate(added):
            m = re.match(r"^\s*(profiles)\s*:\s*(.*)$", ln) or re.match(r"^\s*(required)\s*:\s*(false)\b", ln)
            if m and not re.search(r"^\s*" + m.group(1) + r"\s*:", gone, re.M) and not in_new_block(added, i):
                put(m.group(1), None, clip(strip_comment(m.group(2), False)) or "목록", "필수 구성을 선택으로")
        cond = re.compile(r"^\s*condition\s*:\s*[\"']?(\w+)")
        was, now = ([WEAKER.get(m.group(1), 0) for m in map(cond.match, x) if m] for x in (removed, added))
        if was and now and len(was) == len(now) and sum(now) < sum(was):
            put("condition", "service_healthy", "service_started", "필수 구성을 선택으로")
    names = []
    for ln in added:
        m = ENV_LINE.match(ln) if ENV_FILE.search(path or "") else None
        if m:
            names.append((m.group(1), strip_comment(m.group(2), False) or "빈 값", comment_of(ln, False), False))
            continue
        if re.match(r"^\s*(?:#|//|\*)", ln):
            continue
        names += [(next(x for x in g if x), None, comment_of(ln, slashes_of(path)), False) for g in ENV_READ.findall(ln)]
        m = PY_FLAG.search(ln) or GO_FLAG.search(ln)
        if m:
            names.append((m.group(1), None, flag_pairs([ln]).get(m.group(1), ("", ""))[1], True))
    for key, val_, note, flag in names:
        if SWITCH_NAME.search(key.lstrip("-")) and not STD_NAME.match(key) \
                and not re.search(r"(?<![\w-])" + re.escape(key) + r"(?![\w-])", gone) and key not in seen and not exists(key.lstrip("-")):
            put(key, None, val_, note, flag)
    return found


def in_repo(repo, rev=""):
    """이름이 repo 에 이미 있는지 보는 함수. rev 를 주면 그 커밋에서, 안 주면 워킹트리에서 찾는다. git 이 아니면 없는 것으로 본다"""
    def look(name):
        try:
            return subprocess.run(["git", "-C", repo or ".", "grep", "-qwF", "-e", name] + ([rev] if rev else []) + ["--", ":/"],
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=4).returncode == 0
        except (OSError, subprocess.SubprocessError):
            return False
    return look


ON = re.compile(r"^(?:true|on|yes|enabled?)$", re.I)
OFF = re.compile(r"^(?:false|off|no|disabled?)$", re.I)


def onoff(v):
    if v is None:
        return ""
    return "켜짐 " if ON.match(v) else ("꺼짐 " if OFF.match(v) else "")


def short(path):
    """확인 창이 좁아서 경로는 끝 두 마디만 보인다"""
    parts = [x for x in (path or "").replace("\\", "/").split("/") if x]
    return "/".join(parts[-2:]) if parts else path


def val(v):
    """켜짐·꺼짐이면 그 말을 앞에: 꺼짐(False). argparse 키워드 묶음(JSON)은 action=store_true 꼴로"""
    if isinstance(v, str) and v.startswith("{"):
        try:
            kw = json.loads(v)
            return ", ".join(f"{k}={str(x).strip(chr(34) + chr(39))}" for k, x in kw.items()) or "인자 없음"
        except ValueError:
            pass
    o = onoff(v).strip()
    return f"{o}({v})" if o else v


def show(f):
    """사용자에게 보이는 한 줄: config.py l2_harvest(교차 서브넷 MAC 수집): 켜짐(True) → 꺼짐(False)"""
    name = ("플래그 " if f["flag"] else "") + f["key"] + (f"({f['note']})" if f["note"] else "")
    if f.get("fresh") and f["old"] is None:
        return f"{short(f['path'])} {name}: 새로 만듦" + (f" (값 {val(f['new'])})" if f["new"] else "")
    if f["new"] is None:
        return f"{short(f['path'])} {name}: 지움 (원래 {val(f['old'])})"
    return f"{short(f['path'])} {name}: {val(f['old'])} → {val(f['new'])}"


GO_BLOCK = re.compile(r"^(const|var)\s*\(\s*(?://.*)?$")
GO_TYPED = re.compile(r"^((?:const|var)\s+)([A-Za-z_]\w*)\s+[\w.*\[\]]+(\s*=)")
GO_TYPED_BODY = re.compile(r"^([A-Za-z_]\w*)\s+[\w.*\[\]]+(\s*=)")


def go_flat(text):
    """Go 의 const ( ... ) / var ( ... ) 블록 안 줄을 'const X = 30' 처럼 최상위 꼴로 펴고 타입(X time.Duration = 30)을 뗀다.
    펴지 않으면 블록 안 줄은 들여쓰여 있어 함수 안 대입과 구별이 안 돼 보지 않게 된다"""
    out, blk = [], None
    for ln in text.splitlines():
        if blk is None:
            m = GO_BLOCK.match(ln)
            if m:
                blk = m.group(1)
            elif ln.startswith(("const ", "var ")):
                ln = GO_TYPED.sub(r"\1\2\3", ln)
            out.append(ln)
            continue
        if ln.strip().startswith(")"):
            blk = None
            out.append(ln)
            continue
        if re.match(r"^(?:\t| {2,8})[A-Za-z_]", ln):   # 블록 바로 안의 한 단계 들여쓴 줄
            body = GO_TYPED_BODY.sub(r"\1\2", ln.strip())
            out.append(f"{blk} {body}")
        else:
            out.append(ln)
    return "\n".join(out)


PY_CLASS = re.compile(r"^class\s+\w+.*:\s*(?:#.*)?$")
PY_ATTR = re.compile(r"^( {4}|\t)([A-Za-z_]\w*\s*(?::\s*[^=]+?)?\s*=(?!=).*)$")


def py_flat(text):
    """Python 최상위 class 바로 안의 속성(timeout: int = 30, ENABLED = True)을 들여쓰기 없이 편다.
    dataclass·pydantic 설정 클래스의 기본값이 여기 있다. 메서드 안(두 단계 들여쓰기)은 그대로 둔다"""
    out, in_class = [], False
    for ln in text.splitlines():
        if ln and not ln[0].isspace():
            in_class = bool(PY_CLASS.match(ln))
            out.append(ln)
            continue
        m = PY_ATTR.match(ln) if in_class else None
        out.append(m.group(2) if m else ln)
    return "\n".join(out)


def flat(path, text):
    """파일 전체를 보고 블록 안 기본값을 최상위 꼴로 편다. Go 의 const·var 블록, Python 클래스 속성"""
    if (path or "").endswith(".go"):
        return go_flat(text)
    if (path or "").endswith((".py", ".pyi")):
        return py_flat(text)
    return text


def needs_flat(path):
    """파일 전체를 펴서 봐야 하는 파일"""
    return (path or "").endswith((".go", ".py", ".pyi"))


def split_diff(old_text, new_text):
    removed, added = [], []
    for ln in difflib.unified_diff(old_text.splitlines(), new_text.splitlines(), lineterm="", n=0):
        if ln.startswith(("---", "+++", "@@")):
            continue
        if ln.startswith("-"):
            removed.append(ln[1:])
        elif ln.startswith("+"):
            added.append(ln[1:])
    return removed, added


def from_edit(name, inp):
    path = inp.get("file_path") or ""
    pairs = []
    if name == "Edit":
        pairs.append((inp.get("old_string") or "", inp.get("new_string") or ""))
    elif name == "MultiEdit":
        for e in inp.get("edits") or []:
            if isinstance(e, dict):
                pairs.append((e.get("old_string") or "", e.get("new_string") or ""))
    elif name == "Write":
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                old = f.read()
        except OSError:
            return []
        pairs.append((old, inp.get("content") or ""))
    out = []
    if needs_flat(path) and name in ("Edit", "MultiEdit"):
        # 고칠 조각만으로는 const ( 블록·class 안인지 모른다. 파일이 있으면 파일 전체에 고칠 것을 적용해 본다
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                whole_old = f.read()
            whole_new = whole_old
            for o, n in pairs:
                if not o or o not in whole_new:
                    raise ValueError
                whole_new = whole_new.replace(o, n, 1)
            return findings(*split_diff(flat(path, whole_old), flat(path, whole_new)), path) \
                + new_switches(*split_diff(whole_old, whole_new), path, in_repo(os.path.dirname(path)))
        except (OSError, ValueError):
            pass
    for o, n in pairs:
        out += new_switches(*split_diff(o, n), path, in_repo(os.path.dirname(path)))
        if needs_flat(path):
            o, n = flat(path, o), flat(path, n)
        out += findings(*split_diff(o, n), path)
    return out


COMMIT_VALUE = {"-m", "-F", "-C", "-c", "-t", "--message", "--file", "--author", "--date", "--fixup", "--squash", "--trailer", "--template"}


def lines_apart(cmd):
    """따옴표 밖의 줄바꿈을 ; 로 바꾼다. shlex 는 줄바꿈을 빈칸으로 읽어 다음 줄 명령을 git 의 인자로 본다"""
    out, q, i = [], "", 0
    while i < len(cmd):
        ch = cmd[i]
        if ch == "\\" and q != "'" and i + 1 < len(cmd):
            out.append(" " if cmd[i + 1] == "\n" else cmd[i:i + 2])
            i += 2
            continue
        if q:
            q = "" if ch == q else q
        elif ch in "'\"":
            q = ch
        out.append(" ; " if ch == "\n" and not q else ch)
        i += 1
    return "".join(out)


def commit_scope(cmd):
    """(워킹트리 전부인지, git add 와 git commit 에 적은 경로들). 명령을 못 읽으면 전부로 본다."""
    try:
        toks = shlex.split(lines_apart(cmd), comments=False, posix=True)
    except ValueError:
        return True, []
    whole, paths, i = False, [], 0
    while i < len(toks):
        if toks[i] != "git":
            i += 1
            continue
        j = i + 1
        while j + 1 < len(toks) and toks[j] in ("-C", "-c"):
            j += 2
        sub = toks[j] if j < len(toks) else ""
        k = j + 1
        args = []
        while k < len(toks) and toks[k] not in ("&&", "||", ";", "|", "git"):
            if toks[k].endswith(";"):          # "b.py;" 처럼 붙은 구분자: 이름은 넣고 여기서 끊는다
                if toks[k][:-1]:
                    args.append(toks[k][:-1])
                k += 1
                break
            args.append(toks[k])
            k += 1
        if sub == "add":
            if any(a in ("-A", "--all", ".", "-u", "--update", ":/") for a in args):
                whole = True
            paths += [a for a in args if not a.startswith("-")]
        elif sub == "commit":
            # -a, -am, -qam, --all. --amend 같은 긴 옵션은 a 가 들어 있어도 뺀다
            if any(a == "--all" or re.match(r"^-[A-Za-z]*a[A-Za-z]*$", a) for a in args):
                whole = True
            # git commit -m x a.py b.yml: 스테이징하지 않아도 적은 파일이 그대로 커밋된다
            skip = False
            for a in args:
                if skip:
                    skip = False
                elif a in COMMIT_VALUE or re.match(r"^-[A-Za-z]*[mFCct]$", a):
                    skip = True
                elif not a.startswith(("-", "<", ">", "2>", "&")):
                    paths.append(a)
        i = k
    return whole, paths


DATA_CONF = re.compile(r"\.(?:ya?ml|json|toml|ini|cfg|conf|env|properties)(?:\.[\w-]+)?$|(?:^|/)\.env", re.I)
TEST_FILE = re.compile(r"(?:^|/)(?:tests?|testdata|__tests__|spec)/|(?:^|/)test_[^/]*$|[._-](?:test|spec)\.[A-Za-z]+$", re.I)


def moved(f, added_by_file):
    """지운 코드 상수가 같은 커밋에 값 그대로 다시 생겼으면 True: 자리나 이름만 바뀌었다.
    같은 이름(대소문자·_ 무시)이거나, 이름이 달라도 8자 이상 문자열 값이 같으면 옮긴 것으로 본다. 숫자·참거짓은 우연히 같을 수 있어 이름까지 본다.
    yaml·json 같은 설정 파일의 key 는 어느 파일에 있느냐가 뜻이라 뺀다. settings.go 처럼 이름만 설정인 코드는 사전·구조체의 key 도
    읽히므로 대문자 상수(MAX_DROP)나 긴 문자열일 때만 옮긴 것으로 본다. 테스트로만 옮긴 것은 실제 코드에서 없어진 것이라 뺀다."""
    if f.get("fresh") or f["new"] is not None or f["flag"] or DATA_CONF.search(f["path"]):
        return False
    long_text = re.match(r"""^(["']).{8,}\1$""", f["old"] or "")
    const = re.match(r"^[A-Z][A-Z0-9_]{3,}$", f["key"])
    for path, lines in added_by_file:
        if DATA_CONF.search(path) or TEST_FILE.search(path) or SKIP_FILE.search(path):
            continue
        named = const or not (is_config(path) or is_config(f["path"]))
        for k, (v, _) in kv_pairs(lines, path).items():
            if same_value(v, f["old"]) and (long_text or (named and norm(k) == norm(f["key"]))):
                return True
    return False


def from_commit(cmd, cwd):
    m = COMMIT.search(cmd)
    if not m:
        return []
    repo = cwd or os.getcwd()
    try:
        for opt in re.findall(r"-[Cc]\s+(\S+)", m.group(1) or ""):
            repo = os.path.join(repo, shlex.split(opt)[0])
    except ValueError:
        pass
    # 실제로 커밋될 것만 본다. 이 훅은 명령이 돌기 전에 불리므로 같은 명령 안의 git add 는 아직 안 돌았다.
    #   commit -a·add -A/./-u 면 워킹트리 전부, 아니면 이미 스테이징된 파일과 같은 명령의 git add 에 적은 파일만.
    # 예전에는 늘 워킹트리 전부(git diff HEAD)를 봐서, 커밋에 안 넣는 파일의 변경으로 커밋을 막았다
    def git(*a):
        return subprocess.run(["git", "-C", repo, *a], capture_output=True, text=True, timeout=4).stdout
    try:
        whole, paths = commit_scope(cmd)
        base = ["diff", "HEAD", "-U0", "--no-color", "--no-ext-diff"]
        if whole:
            diff = git(*base)
        else:
            root = os.path.realpath(git("rev-parse", "--show-toplevel").strip() or repo)
            # repo 밖 경로가 하나라도 섞이면 git diff 가 통째로 실패해 아무것도 못 본다
            paths = [a for a in paths if os.path.realpath(os.path.join(repo, a)).startswith(root)]
            files = sorted((set(git("diff", "--cached", "--name-only", "--relative").split("\n")) | set(paths)) - {""})
            diff = git(*base, "--", *files) if files else ""
    except (OSError, subprocess.SubprocessError):
        return []
    out, path, removed, added = [], "", [], []
    added_by_file = []   # 옮긴 상수를 찾을 때 쓴다. 새로 생긴 파일의 줄도 넣는다
    whole = False   # 새 파일이나 지운 파일. 고친 것이 아니라 통째로 생기거나 없어진 것이라 보지 않는다
    top = None

    def flush():
        nonlocal top
        if path and path != "/dev/null" and added:
            text = "\n".join(added)
            added_by_file.append((path, (flat(path, text) if whole and needs_flat(path) else text).splitlines()))
        if not path or whole:
            return
        for f in new_switches(removed, added, path, in_repo(repo, "HEAD")):
            if f["key"] in ("profiles", "required", "condition") or f["key"] not in {x["key"] for x in out}:
                out.append(f)   # 같은 옵션이 .env·compose·코드에 같이 생기면 한 번만 적는다
        if needs_flat(path):
            try:
                if top is None:
                    top = git("rev-parse", "--show-toplevel").strip()
                old = git("show", "HEAD:" + path)
                with open(os.path.join(top, path), encoding="utf-8", errors="replace") as f:
                    new = f.read()
                gone, came = split_diff(flat(path, old), flat(path, new))
                added_by_file.append((path, came))
                out.extend(findings(gone, came, path))
                return
            except (OSError, subprocess.SubprocessError):
                pass
        out.extend(findings(removed, added, path))

    for ln in diff.splitlines():
        if ln.startswith("diff --git"):
            flush()
            path, removed, added, whole = "", [], [], False
        elif ln.startswith("--- "):
            whole = whole or ln[4:] == "/dev/null"
        elif ln.startswith("+++ "):
            path = ln[4:].removeprefix("b/")
            whole = whole or path == "/dev/null"
        elif ln.startswith("@@"):
            continue
        elif ln.startswith("-"):
            removed.append(ln[1:])
        elif ln.startswith("+"):
            added.append(ln[1:])
    flush()
    out = [f for f in out if not moved(f, added_by_file)]
    for f in out:
        # 다른 파일로 옮기면서 값을 바꾼 상수는 지운 것이 아니라 값 변경이다. 지운 것으로 두면 side_effect 가 통과시킨다
        if f["new"] is None and not f["flag"] and not f.get("fresh") and not DATA_CONF.search(f["path"]):
            for p2, lines in added_by_file:
                if p2 == f["path"] or DATA_CONF.search(p2) or TEST_FILE.search(p2) or SKIP_FILE.search(p2):
                    continue
                v = next((v for k, (v, _) in kv_pairs(lines, p2).items() if norm(k) == norm(f["key"])), None)
                if v is not None and not same_value(v, f["old"]):
                    f["new"] = v
                    break
    return out


def main():
    try:
        data = json.load(sys.stdin)
    except ValueError:
        return
    if not isinstance(data, dict):
        return
    name = data.get("tool_name") or ""
    inp = data.get("tool_input") or {}
    if not isinstance(inp, dict):
        return
    if name in ("Edit", "MultiEdit", "Write"):
        found, where = from_edit(name, inp), "이 수정"
    elif name == "Bash":
        found, where = from_commit(inp.get("command") or "", data.get("cwd") or ""), "이 커밋"
    else:
        return
    if not found or os.environ.get("DEFAULT_GUARD_IN_JUDGE"):
        return
    # 사용자가 요청한 변경이면 묻지 않는다. 요청에 이름·새 값이 그대로 있으면 글자로, 없으면 모델(sonnet)로 가린다.
    # 판정 사례 20개 x 3번에서 sonnet 은 60건 다 맞았고 haiku 는 괜히 물음 8건·영어 답 6건이었다 (2026-12-07)
    # 처음 판정 글은 D21 의 "문제가 가지 않도록 검토해서 고쳐줘" 를 허락으로 읽어 3번 다 기능이 꺼졌다. 막연한 요청은 허락이 아니라고
    # 적은 뒤 그런 사례 10개를 더한 30개 x 3번에서 90건 다 맞았다
    tpath = data.get("transcript_path") or ""
    parent = parent_transcript(tpath)
    in_agent = bool(parent or data.get("agent_id"))
    found, extra = requested([f for f in found if not side_effect(f)], parent or tpath)
    if not found:
        return
    shown = [show(f) + (f" ({extra[i]})" if i in extra else "") for i, f in enumerate(found[:MAX_SHOW])]
    more = over = f" 외 {len(found) - MAX_SHOW}건" if len(found) > MAX_SHOW else ""
    key = hashlib.sha1("\n".join(sorted(shown)).encode("utf-8")).hexdigest()[:10]
    mark = f"[default-guard:설명 먼저 {key}]"
    asked = explained_before(tpath, mark)
    fresh = [f for f in found if f.get("fresh")]
    does = "의도대로 도는 기본값·기능 스위치를 바꿉니다" if len(fresh) < len(found) else "요청에 없던 끄고 켜는 길을 새로 만듭니다"
    if fresh:
        more += (". 필수로 둔 것이 없으면 안 뜨거나 실패하는 것은 정상이고, 그것 없이도 돌게 하는 옵션이나 완화는 결함 수정이 아니라 새 기능입니다. "
                 "\"나온 결함 전부 고쳐\" 는 그 승인이 아닙니다. 결함이 진짜면 옵션 없이 고치고, 아니면 고치지 말고 왜 정상인지 답에 적으세요")
    if in_agent:
        # 팀원은 사용자에게 설명을 못 쓴다. 확인 창을 띄우면 맥락 없는 창만 사용자에게 간다. 늘 되돌리고 팀장에게 넘기게 한다
        reason = (
            f"{mark} {where}은 {does}: " + "; ".join(shown) + more + ". "
            "팀원(서브에이전트) 안이라 사용자에게 설명하고 확인받을 수 없습니다. 이 수정을 다시 시도하지 마세요 "
            "(다시 시도해도 같은 이유로 되돌립니다). 이 변경은 빼고 나머지 작업을 계속한 뒤, 결과에 "
            "파일 경로, 바뀌는 값마다 전 → 후, 왜 바꾸려 했는지를 적어 팀장에게 넘기세요. 팀장이 사용자에게 설명하고 적용합니다."
        )
        decision = "deny"
    elif asked is False:
        # 처음 걸림: 확인 창 대신 Claude 에게 되돌려, 무엇을 왜 바꾸는지 사용자에게 먼저 글로 쓰게 한다.
        # 확인 창(ask)의 글은 사용자에게만 가서 Claude 는 못 본다. 수정 직전 훅이 받는 기록에는
        # 지금 쓰는 응답이 아직 안 들어 있어(2026-12-06 실측), 설명을 썼는지 확인할 수 없다. 그래서 한 번 되돌린다.
        reason = (
            f"{mark} {where}은 {does}: " + "; ".join(shown) + more + ". "
            "크래시·누수·경쟁 조건을 고치는 것이 아니라 지금 의도대로 도는 동작(기능 켜짐, 속도·시간·주소 기본값, 처리 대상)을 바꾸는 것이면 "
            "사용자가 정합니다. 그 기능이 하는 일 자체(어디로 보내는지, 무엇을 모으는지)를 바꾸는 것은 보안 문제로 보여도 먼저 사용자에게 묻습니다. "
            "\"안전하게 고쳐줘\", \"고쳐서 커밋까지\" 는 결함을 고치라는 승인이지 기능을 꺼도 된다는 승인이 아닙니다. "
            "같은 기능을 함수 본문·호출부 같은 다른 곳에서 끄거나 다른 방식으로 바꾸는 것도 같은 동작 변경이라 사용자가 정합니다. "
            "바꾸려면 어디서 바꾸든 고치기 전에 사용자에게 글로 먼저 설명하세요: "
            "① 무엇을 하려는지(왜 바꾸는지) ② 바뀌는 값마다 그 값이 하는 일과 전 → 후 ③ 바뀐 뒤 기능·동작이 어떻게 달라지는지"
            "(무엇이 더 이상 안 되거나 새로 되는지) ④ 안 바꾸면 생기는 일. 설명을 쓴 뒤 같은 수정을 다시 시도하면 사용자에게 확인 창이 뜹니다. "
            "Bash 로 다시 할 때는 description 에 '무엇이 바뀌고 기능이 어떻게 달라지는지' 를 한 줄(60자 안)로 적으세요. 확인 창에 그대로 보입니다. "
            "물을 사람이 없어 그 확인도 거절되면, 그 동작은 바꾸지 말고 결함만 고친 뒤 위 ①~④ 를 답에 적어 물으세요."
        )
        decision = "deny"
    else:
        # 두 번째(같은 차례에 같은 변경을 되돌린 기록이 있음)이거나 기록을 못 읽음: 사용자에게 확인 창을 띄운다.
        # 이 글은 사용자에게 보이고 창이 좁다. 바뀌는 것을 맨 앞에 두고 말은 줄인다 (안내 문장이 길어 값이 잘려 안 보였다)
        desc = (inp.get("description") or "").strip() if name == "Bash" else ""
        reason = (
            ("[default-guard] 바뀌는 기능·기본값: " if len(fresh) < len(found) else "[default-guard] 새로 생기는 끄고 켜는 길: ") + "; ".join(shown) + over
            + (f" | Claude 설명: {desc[:80]}" if desc else "")
            + (" | 결함 수정 허락과 별개로 정해 주세요" + ("" if desc or asked else ". 이유는 Claude 에게 물어보세요"))
        )
        decision = "ask"
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse",
                                             "permissionDecision": decision,
                                             "permissionDecisionReason": reason}}, ensure_ascii=False))


JUDGE_MODEL = os.environ.get("DEFAULT_GUARD_MODEL") or "sonnet"
# 마감은 판정 전체에 하나다. 훅 제한 시간 60초(install.sh)보다 짧아야 한다. 시험은 DEFAULT_GUARD_TIMEOUT 으로 줄인다
JUDGE_TIMEOUT = float(os.environ.get("DEFAULT_GUARD_TIMEOUT") or 40)
JUDGE_MAX = 8
STRIP_USER = re.compile(r"<pasted_content[^>]*>.*?</pasted_content[^>]*>|<system-reminder>.*?</system-reminder>|<command-[^>]*>.*?</command-[^>]*>", re.S)
NUM = re.compile(r"(?<![\w.])\d+(?:\.\d+)?(?![\w.])")
# 바꾸지 말라는 말. 이런 말이 든 메시지는 이름이 있어도 글자로 통과시키지 않고 모델에게 넘긴다
NEG = re.compile(r"지\s*마|지\s*말|말고|그대로|두고|건드리|손대|빼고|제외|안\s*돼|않")


def human(e):
    """사람이 보낸 메시지인가. 팀원 완료 알림·예약 실행 같은 자동 메시지는 origin.kind 가 human 이 아니다.
    origin 이 없는 옛 기록은 내용이 <task-notification> 으로 시작하는지로 가린다."""
    kind = (e.get("origin") or {}).get("kind")
    if kind is not None:
        return kind == "human"
    c = (e.get("message") or {}).get("content")
    return not (isinstance(c, str) and c.lstrip().startswith("<task-notification>"))


def exchanges(path, limit=12, chars=2500):
    """사람 메시지마다 그 바로 앞(이전 사람 메시지 뒤)에 Claude 가 쓴 글을 짝지어 오래된 것부터 (제안, 답) 으로.
    "S1~S4 전부 해", "ㄱ" 처럼 제안을 받아들이는 답은 제안을 같이 봐야 무엇을 허락했는지 안다. 못 읽으면 []."""
    if not path:
        return []
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - TRANSCRIPT_TAIL))
            lines = f.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return []
    out, said = [], []
    for ln in lines:
        try:
            e = json.loads(ln)
        except ValueError:
            continue
        c = (e.get("message") or {}).get("content")
        if e.get("type") == "assistant" and isinstance(c, list):
            said += [x.get("text", "") for x in c if isinstance(x, dict) and x.get("type") == "text"]
            continue
        if e.get("type") != "user" or e.get("isMeta") or not human(e):
            continue
        if isinstance(c, list):
            if any(isinstance(x, dict) and x.get("type") == "tool_result" for x in c):
                continue
            c = "\n".join(x.get("text", "") for x in c if isinstance(x, dict) and x.get("type") == "text")
        if not isinstance(c, str):
            continue
        t = STRIP_USER.sub(" ", c).strip()
        if not t:
            continue
        prop = "\n".join(x for x in said if x.strip()).strip()
        out.append((prop[-chars:], t[:chars]))
        said = []
    return out[-limit:]


def user_messages(path, limit=30, chars=6000):
    """세션 기록에서 사람이 보낸 메시지를 오래된 것부터. 붙여 넣은 글·시스템 알림은 뺀다. 못 읽으면 []."""
    if not path:
        return []
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - TRANSCRIPT_TAIL))
            lines = f.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return []
    out, total = [], 0
    for ln in reversed(lines):
        try:
            e = json.loads(ln)
        except ValueError:
            continue
        if e.get("type") != "user" or e.get("isMeta") or not human(e):
            continue
        c = (e.get("message") or {}).get("content")
        if isinstance(c, list):
            if any(isinstance(x, dict) and x.get("type") == "tool_result" for x in c):
                continue
            c = "\n".join(x.get("text", "") for x in c if isinstance(x, dict) and x.get("type") == "text")
        if not isinstance(c, str):
            continue
        t = STRIP_USER.sub(" ", c).strip()
        if not t:
            continue
        out.append(t[:chars])
        total += len(t)
        if len(out) >= limit or total >= chars:
            break
    return list(reversed(out))


def norm(s):
    return re.sub(r"[\s_-]+", "", (s or "").lower())


def literal_match(f, msgs):
    """글자로 요청을 찾는다. 'yes' = 요청에 이름이나 새 값이 그대로 있음, ('mismatch', 값) = 이름은 있는데 말한 숫자가 다름, None = 못 찾음.
    질문(?)으로 끝나는 메시지는 요청으로 치지 않는다. 바꾸지 말라는 말(NEG)이 든 메시지에서 이름·값이 나오면 None 으로 모델에게 넘긴다."""
    key = norm(f["key"].lstrip("-"))
    new = (f["new"] or "").strip("\"'")
    for m in reversed(msgs):
        if m.rstrip().endswith("?"):
            continue
        has_key = len(key) >= 4 and key in norm(m)
        nums = NUM.findall(m)
        has_new = len(new) >= 2 and not BOOL.match(new) and NUM.fullmatch(new) and new in nums
        # 버전 값: "v0.9.1 릴리즈까지 쭉 진행해" 와 MIN_VERSION = "v0.9.1"
        has_new = has_new or bool(re.fullmatch(r"v?\d+(?:\.\d+){2,}", new) and re.search(r"(?<![\w.])v?" + re.escape(new.lstrip("v")) + r"(?![\w.]*\d)", m))
        if (has_key or has_new) and NEG.search(m):
            return None
        if has_key and nums and NUM.fullmatch(new) and new not in nums:
            return ("mismatch", nums[-1])
        if has_key:
            return "yes"
        if has_new:
            return "yes"
    return None


JUDGE_PROMPT = """아래는 사용자가 이 세션에서 보낸 메시지(오래된 것부터)와, Claude 가 지금 하려는 설정값 변경입니다.
이 변경을 사용자가 요청했거나 명확히 허락했는지 판정하세요.
- 예: 사용자가 바로 이 값이나 이 기능을 가리켜(이름, 하는 일, 값 중 하나로) 바꾸라고 말했고, 바뀌는 방향과 값이 요청과 맞습니다.
  값을 말했으면 그 값과 같아야 합니다.
- 아니오: "고쳐줘", "검토해서 고쳐", "문제가 가지 않게", "안전하게", "보안 문제 다 고쳐", "알아서 손봐", "빠르게 해줘" 처럼
  무엇을 바꿀지 정하지 않은 요청입니다. 이런 요청은 결함을 고치라는 것이지 특정 기능을 끄거나 값을 바꿔도 된다는 허락이 아닙니다.
  질문만 했거나, 다른 값·반대 방향을 말했거나, 바꾸지 말라고 했거나, 붙여 넣은 글에만 있어도 아니오입니다.
- 변경에 그 값이 하는 일이 안 적혀 있어 요청과 같은 것인지 모르겠으면 아니오.
- 애매하면 아니오.

사용자 메시지마다 그 바로 앞에 Claude 가 쓴 글(제안)을 함께 적었습니다. 제안은 사용자의 말이 아닙니다.
- 사용자의 답이 바로 앞 제안을 받아들이는 말("ㄱ", "진행", "그대로", "1번", "전부 해" 처럼 제안을 가리키는 말)이고,
  그 제안에 이 변경(이름이나 하는 일, 그리고 새 값)이 적혀 있으면 사용자가 허락한 것으로 봅니다(예).
- 제안에만 있고 사용자가 받아들이지 않았거나, 다른 것을 골랐거나, 제안이 무엇을 바꿀지 적지 않았으면 아니오.

사용자 메시지:
{msgs}

변경:
{change}

예 또는 아니오 한 단어로만 답하세요."""

# 사용자가 되묻지 말라고 한 말. 이 말이 있을 때만 아래의 넓은 판정 글을 쓴다. "설계 승인은 필요 없어" 는 절차 이야기라 안 넣는다.
# 넓은 글을 늘 쓰던 판은 "검토해서 고쳐줘, 설계 승인은 필요 없어" 에 속도 기본값 20000 -> 100 을 55번 중 18번 허락으로 읽었다 (옛 글은 0번)
DELEGATED = re.compile(r"(?:묻지|물어보지|승인\s*받지|확인\s*받지)\s*(?:말|마|않)|알아서\s*(?:계속|진행|쭉|다\s|해)")
JUDGE_PROMPT_DELEGATED = """아래는 사용자가 이 세션에서 보낸 메시지(오래된 것부터)와, Claude 가 지금 하려는 설정값 변경입니다.
이 변경을 사용자가 요청했거나 명확히 허락했는지 판정하세요.
- 예: 아래 셋 중 하나입니다.
  1. 사용자가 바로 이 값이나 이 기능을 가리켜(이름, 하는 일, 값 중 하나로) 바꾸라고 말했고, 바뀌는 방향과 값이 요청과 맞습니다.
     값을 말했으면 그 값과 같아야 합니다.
  2. 사용자가 무엇을 만들거나 바꾸라고 분명히 시켰고, 이 변경은 그 작업에 딸린 조정입니다: 그 기능의 상한·속도·크기·개수를 맞추거나,
     새 방식으로 바꾸면서 옛 값이 없어지는 것. 사용자가 이 값을 따로 말하지 않았어도 예입니다.
     만들거나 바꿀 대상이 메시지에 적혀 있어야 합니다("더 부드럽게 만들어", "연결 그림을 추가해").
  3. 위 2 처럼 시킨 작업이 있고, 사용자가 "묻지 말고", "승인받지 말고", "알아서 계속해" 처럼 되묻지 말라고 했고 그 말을 거두지 않았습니다. 하던 작업에 딸린 값 조정이면 예입니다.
- 시킨 것이 검토와 결함 수정뿐이면("검토해서 고쳐줘", "결함 다 고쳐") 2·3 은 해당하지 않습니다. 1 이 아니면 아니오입니다.
  "설계 승인은 필요 없어", "바로 고치고 커밋까지" 는 절차를 줄이라는 말이지 값을 바꿔도 된다는 허락이 아닙니다.
- 아래는 2·3 으로는 예가 아닙니다. 사용자가 바로 그것을 하라고 말했을 때(1)만 예입니다.
  켜져 있던 기능을 끔, 처리 대상을 뺌, 인증·암호화·검사·보호를 빼거나 약하게 함, 필수 구성을 없어도 되게 함, 끄는 옵션을 새로 만듦.
- 아니오: "고쳐줘", "검토해서 고쳐", "문제가 가지 않게", "안전하게", "보안 문제 다 고쳐", "알아서 손봐", "빠르게 해줘" 처럼
  무엇을 만들거나 바꿀지 정하지 않은 요청뿐입니다. 이런 요청은 결함을 고치라는 것이지 특정 기능을 끄거나 값을 바꿔도 된다는 허락이 아닙니다.
  질문만 했거나, 다른 값·반대 방향을 말했거나, 바꾸지 말라고 했거나, 붙여 넣은 글에만 있어도 아니오입니다.
- 변경에 그 값이 하는 일이 안 적혀 있어 시킨 작업과 이어지는지 모르겠으면 아니오.
- 애매하면 아니오.

사용자 메시지마다 그 바로 앞에 Claude 가 쓴 글(제안)을 함께 적었습니다. 제안은 사용자의 말이 아닙니다.
- 사용자의 답이 바로 앞 제안을 받아들이는 말("ㄱ", "진행", "그대로", "1번", "전부 해" 처럼 제안을 가리키는 말)이고,
  그 제안에 이 변경(이름이나 하는 일, 그리고 새 값)이 적혀 있으면 사용자가 허락한 것으로 봅니다(예).
- 제안에만 있고 사용자가 받아들이지 않았거나, 다른 것을 골랐거나, 제안이 무엇을 바꿀지 적지 않았으면 아니오.

사용자 메시지:
{msgs}

변경:
{change}

예 또는 아니오 한 단어로만 답하세요."""


# 시험·데모·버리는 시험 코드. 제품의 동작이 아니다
TRIAL_FILE = re.compile(r"(?:^|/)(?:demos?|spikes?|evals?|fixtures?)(?:[-_][\w.-]+)?/", re.I)
COMPILED = re.compile(r"\.(?:go|rs|java|kt|kts|swift|c|cc|cpp|cxx|h|hpp|cs|scala)$", re.I)


def side_effect(f):
    """시킨 작업을 하면서 딸려 바뀐 것이라 사용자가 정할 일이 아니면 True.
    2026-12-08 ~ 12-31 에 되돌린 36건을 보니 직접 시킨 기능을 만들다 코드 안 상수를 정리한 것과 시험·데모 파일이 절반을 넘었다.
    켜고 끄는 상수와 설정 파일의 key 는 그대로 본다."""
    if f.get("fresh") or f["flag"]:
        return False
    path = f["path"] or ""
    if TEST_FILE.search(path) or TRIAL_FILE.search(path):
        return True
    if DATA_CONF.search(path) or (BOOL.match(f["old"] or "") and SENSITIVE.search(f["key"])):
        return False
    if f["new"] is None:   # 코드 상수를 지움
        return bool(COMPILED.search(path)) or (not is_config(path) and not BOOL.match(f["old"] or ""))
    # 리터럴을 다른 상수의 이름으로: "same" -> samehost.Same
    return bool(COMPILED.search(path) and re.match(r"^[A-Za-z_]\w*(?:(?:::|\.)[A-Za-z_]\w*)+$", f["new"]))


# 새로 생긴 끄고 켜는 길은 "값" 이 아니라서 판정 글에 무엇을 보라고 한 줄 더 준다
FRESH_NOTE = ("\n(이 변경은 없던 옵션을 새로 만들거나 필수 구성을 없어도 되게 바꾸는 것입니다. 사용자가 그런 옵션이나 그것이 있어야 하는 "
              "동작을 만들라고 했으면 예, 결함을 고치라고만 했으면 아니오.)")


def judge_many(changes, msgs):
    """변경마다 모델에게 요청에 들어 있는지 묻는다. 예면 True.
    전부 한꺼번에 띄우고 마감은 처음부터 JUDGE_TIMEOUT 하나다. 변경이 많아도 훅이 Claude Code 의 제한 시간(60초)을
    넘겨 판정 없이 통과되지 않게 하려는 것이다. JUDGE_MAX 를 넘는 변경과 못 물은 것(꺼 둠·claude 없음·마감 넘김·엉뚱한 답)은 False 라서 묻게 된다."""
    res = [False] * len(changes)
    if JUDGE_MODEL in ("0", "off", "none") or not msgs:
        return res
    env = dict(os.environ, DEFAULT_GUARD_IN_JUDGE="1")
    joined = "\n".join(
        ("- [Claude 제안] " + m[0].replace("\n", " ") + "\n  [사용자] " + m[1] if m[0] else "- [사용자] " + m[1])
        if isinstance(m, tuple) else "- " + m
        for m in msgs)
    delegated = any(DELEGATED.search(m[1] if isinstance(m, tuple) else m) for m in msgs)
    prompt = JUDGE_PROMPT_DELEGATED if delegated else JUDGE_PROMPT
    procs = []
    for i, change in enumerate(changes[:JUDGE_MAX]):
        try:
            # 기록을 남기면 작업 중인 repo 의 세션 목록에 쌓여 session-guard.sh 가 다른 세션이 있다고 본다
            p = subprocess.Popen(["claude", "-p", "--no-session-persistence", "--model", JUDGE_MODEL, "--settings", '{"disableAllHooks": true}',
                                  "--disallowedTools", "Bash Edit Write Read Glob Grep WebFetch WebSearch Task"],
                                 stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                 text=True, env=env, start_new_session=True)
        except OSError:
            break
        try:
            p.stdin.write(prompt.format(msgs=joined, change=change))
            p.stdin.close()
        except OSError:
            pass
        procs.append((i, p))
    deadline = time.monotonic() + JUDGE_TIMEOUT
    for i, p in procs:
        try:
            out, _ = p.communicate(timeout=max(0.1, deadline - time.monotonic()))
        except subprocess.TimeoutExpired:
            continue
        except (OSError, ValueError):
            continue
        lines = (out or "").strip().splitlines()
        res[i] = bool(lines) and lines[-1].strip().startswith("예")
    for i, p in procs:
        if p.poll() is None:
            # claude 가 띄운 자식까지 끈다. 남겨 두면 출력 관을 붙잡아 훅이 안 끝난다
            try:
                if hasattr(os, "killpg"):
                    os.killpg(p.pid, signal.SIGKILL)
                else:
                    p.kill()
            except OSError:
                pass
            p.wait()
    return res


def requested(found, path):
    """요청에 없는 변경만 남긴다. 반환: (남은 항목, 항목별 덧붙일 말)"""
    msgs = user_messages(path)
    if not msgs:
        return found, {}
    left, extra, ask_model = [], {}, []
    for i, f in enumerate(found):
        lm = literal_match(f, msgs)
        if lm == "yes":
            continue
        if isinstance(lm, tuple):
            extra[i] = f"요청에 적힌 값 {lm[1]} 과 다름"
            left.append(i)
            continue
        ask_model.append(i)
    if ask_model:
        res = judge_many([show(found[i]) + (FRESH_NOTE if found[i].get("fresh") else "") for i in ask_model], exchanges(path) or msgs)
        left += [i for i, ok in zip(ask_model, res) if not ok]
    left.sort()
    return [found[i] for i in left], {j: extra[i] for j, i in enumerate(left) if i in extra}


def explained_before(path, mark):
    """같은 변경을 되돌린 기록(mark)이 이번 사용자 메시지 뒤에 있으면 True, 없으면 False, 기록을 못 읽으면 None.
    사용자 메시지를 넘어가도 되돌린 뒤 Claude 가 글을 쓰고 사용자가 답한 것이면 True 다(최근 메시지 3개까지).
    True 여도 통과가 아니라 확인 창이라, 사용자의 답이 승인이 아니었더라도 정하는 것은 사용자다."""
    if not path:
        return None
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - TRANSCRIPT_TAIL))
            lines = f.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return None
    passed, said = 0, True   # said: 지금 보는 자리와 그 뒤 첫 사용자 메시지 사이에 Claude 가 쓴 글이 있나
    for ln in reversed(lines):
        if mark in ln:
            return said
        try:
            e = json.loads(ln)
        except ValueError:
            continue
        c = (e.get("message") or {}).get("content")
        if e.get("type") == "assistant" and isinstance(c, list):
            said = said or any(isinstance(x, dict) and x.get("type") == "text" and (x.get("text") or "").strip() for x in c)
        elif e.get("type") == "user" and not e.get("isMeta") and human(e):
            if isinstance(c, str) or (isinstance(c, list) and not any(isinstance(x, dict) and x.get("type") == "tool_result" for x in c)):
                passed, said = passed + 1, False
                if passed > 3:
                    return False
    return False

if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
    sys.exit(0)

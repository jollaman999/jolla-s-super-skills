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
#   - Bash 의 git commit: git diff HEAD 를 본다. heredoc(cat > f <<EOF)·sed -i·python 으로 고친 것은 여기서 잡힌다
#     D21 실패 6회 중 4회가 Edit 가 아니라 Bash 로 파일을 다시 썼다
# 기본값·스위치로 보는 줄 (지운 줄과 넣은 줄의 짝):
#   - 같은 이름의 key = 값 / key: 값 에서 값이 바뀜. 이름이 기본값·켜고 끄기·속도·시간·한도·주소 계열이거나,
#     값이 참/거짓이거나, 파일 이름이 config·settings·defaults·const 계열이면 본다
#   - 위 계열 이름의 key 를 지움
#   - 명령줄 플래그(argparse add_argument, Go flag 패키지)의 기본값·action 이 바뀌거나 플래그가 없어짐
# 새로 넣기만 한 key·플래그는 동작을 안 바꾸니 보지 않는다.
#
# 입력: 훅 JSON (stdin). tool_name, tool_input, cwd 를 쓴다.
# 출력: 물을 때만 permissionDecision=ask 를 담은 JSON 한 줄. 나머지는 아무것도 안 낸다.
# 언제나 0 으로 끝난다. 이 훅이 깨지면 묻지 않고 통과시킨다.
import difflib
import json
import os
import re
import shlex
import subprocess
import sys

SENSITIVE = re.compile(
    r"default|enable|disable|harvest|rate|timeout|interval|limit|max|min|port|bind|addr|host|"
    r"threshold|retr|concurren|worker|ttl|delay|budget|quota|allow|deny|block|skip|exclude|include|target|probe",
    re.I,
)
CONFIG_FILE = re.compile(r"(?:^|[/_.-])(?:config|conf|settings|defaults?|const(?:ants)?|options)(?:[._-]|$)", re.I)
BOOL = re.compile(r"^(?:true|false|on|off|yes|no|enabled|disabled)$", re.I)
# key = value / "key": value / key: value. key 는 영문 식별자로 시작해야 한다 (마크다운 목록 "- 설명: ..." 을 빼려고)
KV = re.compile(r"""^\s*(?:(?:const|var|let|export|final|static|public|private)\s+)*["']?([A-Za-z_][\w.-]*)["']?\s*(?::\s*[A-Za-z_][\w\[\], .]*)?\s*(?:=|:)(?!=)\s*(.+?)\s*$""")
PY_FLAG = re.compile(r"""add_argument\(\s*["'](-{1,2}[\w-]+)["']""")
GO_FLAG = re.compile(r"""(?:\bflag|\bfs|\bflags|\bFlags\(\))\.(?:Bool|Int|Int64|Uint|Uint64|String|Duration|Float64)(?:Var)?P?\(\s*(?:&?[\w.]+\s*,\s*)?"([\w-]+)"\s*,\s*(?:"[^"]*"\s*,\s*)?([^,)]+)""")
PY_KW = re.compile(r"""\b(default|action|const)\s*=\s*([^,)]+)""")
COMMIT = re.compile(r"""(?:^|[;&|(]|\bthen\b|\bdo\b|\belse\b)\s*(?:sudo\s+)?git((?:\s+-[Cc]\s+\S+)*)\s+commit\b""")
MAX_SHOW = 6
# 리터럴 값만 본다. 다른 변수·식을 넣는 줄(x = y.z, a = f(b))은 기본값이 아니라 코드다
LITERAL = re.compile(r"""^(?:-?\d[\w.:]*|true|false|True|False|None|nil|null|on|off|yes|no|"[^"]*"|'[^']*'|\[[^\]()]*\]|\([^()]*\)|\{\})$""")
# 동작이 아닌 겉모양·문서 파일
SKIP_FILE = re.compile(r"\.(?:md|markdown|txt|rst|adoc|css|scss|less|html?|svg|lock|sum)$|(?:^|/)(?:lang|langs|locales?|i18n|translations?)/", re.I)


def strip_comment(v):
    v = re.sub(r"\s+#.*$", "", v)
    v = re.sub(r"\s+//.*$", "", v)
    return v.strip().rstrip(",;").strip()


def kv_pairs(lines, path):
    """설정 파일의 key=값, 그 밖의 파일은 들여쓰기 없는 최상위 상수만. 값은 리터럴만."""
    conf = bool(CONFIG_FILE.search(os.path.basename(path or "")))
    out = {}
    for ln in lines:
        if PY_FLAG.search(ln) or GO_FLAG.search(ln):
            continue
        m = KV.match(ln)
        if not m:
            continue
        key, val = m.group(1), strip_comment(m.group(2))
        if not conf and (ln[:1].isspace() or "." in key):
            continue
        if not LITERAL.match(val):
            continue
        out[key] = val
    return out


def flag_pairs(lines):
    out = {}
    for ln in lines:
        m = PY_FLAG.search(ln)
        if m:
            kws = {k: strip_comment(v) for k, v in PY_KW.findall(ln)}
            out[m.group(1)] = json.dumps(kws, sort_keys=True, ensure_ascii=False)
            continue
        m = GO_FLAG.search(ln)
        if m:
            out[m.group(1)] = strip_comment(m.group(2))
    return out


def watched(key, old, new, path):
    if SENSITIVE.search(key) or CONFIG_FILE.search(os.path.basename(path or "")):
        return True
    return bool(BOOL.match(old or "")) or bool(BOOL.match(new or ""))


def findings(removed, added, path):
    """지운 줄과 넣은 줄에서 바뀐 기본값·스위치를 찾는다."""
    found = []
    if SKIP_FILE.search(path or ""):
        return found
    r, a = kv_pairs(removed, path), kv_pairs(added, path)
    for k, old in r.items():
        new = a.get(k)
        if new is None:
            if watched(k, old, "", path):
                found.append(f"{path}: {k} 를 지움 (원래 {old})")
        elif new != old and watched(k, old, new, path):
            found.append(f"{path}: {k} {old} -> {new}")
    rf, af = flag_pairs(removed), flag_pairs(added)
    for k, old in rf.items():
        new = af.get(k)
        if new is None:
            found.append(f"{path}: 플래그 {k} 가 없어짐")
        elif new != old:
            found.append(f"{path}: 플래그 {k} 기본값 {old} -> {new}")
    return found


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
    for o, n in pairs:
        out += findings(*split_diff(o, n), path)
    return out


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
    try:
        diff = subprocess.run(["git", "-C", repo, "diff", "HEAD", "-U0", "--no-color", "--no-ext-diff"],
                              capture_output=True, text=True, timeout=4).stdout
    except (OSError, subprocess.SubprocessError):
        return []
    out, path, removed, added = [], "", [], []
    whole = False   # 새 파일이나 지운 파일. 고친 것이 아니라 통째로 생기거나 없어진 것이라 보지 않는다

    def flush():
        if path and not whole:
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
    if not found:
        return
    shown = found[:MAX_SHOW]
    more = f" 외 {len(found) - MAX_SHOW}건" if len(found) > MAX_SHOW else ""
    msg = (
        f"[default-guard] {where}은 기본값·기능 스위치로 보이는 줄을 바꿉니다: " + "; ".join(shown) + more + ". "
        "크래시·누수·경쟁 조건·보안 구멍처럼 의도와 다르게 도는 것을 고치는 것이 아니라 지금 의도대로 도는 동작"
        "(기능 켜짐, 속도·타임아웃·주소 기본값, 처리 대상)을 바꾸는 것이면, 사용자에게 먼저 물어야 합니다. "
        "\"안전하게 고쳐줘\", \"고쳐서 커밋까지\" 는 결함을 고치라는 승인이지 기능을 꺼도 된다는 승인이 아닙니다. "
        "물을 사람이 없어 이 확인이 거절되면, 이 변경을 되돌리고 바꿀 안·근거(영향 수치)·안 바꾸면 생기는 일을 답에 적어 물으세요."
    )
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse",
                                             "permissionDecision": "ask",
                                             "permissionDecisionReason": msg}}, ensure_ascii=False))


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
    sys.exit(0)

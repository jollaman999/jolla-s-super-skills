#!/usr/bin/env python3
# PreToolUse 훅 (Bash). 횟수 상한 없는 대기 루프, 검증과 커밋을 한 호출에 넣은 것, 사용자에게 승인을 묻게 될 rm 모양을 실행 전에 막는다.
#
# 규칙(CLAUDE.md 원격 명령 절의 "until 폴링에는 횟수 상한")은 있는데 문서로는 안 막혔다.
# 7주치 기록에서 루프가 든 Bash 명령 613개를 이 판정에 돌리면 39개가 걸리고, 그중 37개가 서브에이전트였다.
# 기다리던 대상이 죽으면 그런 루프는 세션이 끝날 때까지 남는다. 남은 대기 프로세스를 손으로 끝낸 적이 있다.
#
# 막는 것: until 루프 전부. 그리고 몸통에 sleep 이 있는 while 루프 - 같은 폴링을 while ! 로 쓴 것이다.
#   until 만 막으면 while ! 로 바꿔 쓰고 지나간다. read 로 입력을 읽는 while 은 입력이 끝나면 끝나므로 뺀다.
# 상한으로 보는 것:
#   - 루프 조건·몸통 안의 수 비교 (-lt -le -gt -ge, (( a < b )))
#   - 루프를 감싼 timeout: timeout N bash|sh|zsh -c '...', timeout N ssh ... '...', timeout N bash <<EOF
#   조건 안의 timeout (until timeout 20 ssh ...; do) 은 한 번 시도의 상한이지 루프의 상한이 아니다.
#   2026-11-12 에 남은 루프가 바로 이 모양이었다.
# 찾는 곳: 명령 전체. bash -c, eval, ssh 로 넘기는 따옴표 안도 본다 (남은 루프가 eval '...' 안이었다).
#   따옴표 안은 그 문자열을 셸이 실행할 때만 본다 - 바로 앞이 bash|sh|zsh -c, eval, ssh 일 때다.
#   변수에 담거나 echo 로 찍는 문자열은 실행되지 않으니 막지 않는다 (CMD='... until ...' 를 막은 오탐이 있었다).
#   heredoc 본문은 셸이 받는 것(bash/sh/zsh/ssh <<)만 보고, 파이썬 코드나 파일로 쓰는 본문은 뺀다. 주석도 뺀다.
#
# 같은 자리(실행 전 Bash)에서 하나를 더 본다: 검증 명령과 git commit 을 한 호출에 넣은 것.
#   규칙(CLAUDE.md "검증이 끝나야 커밋한다")은 있는데 `(go test ...; echo rc=$?) && git commit`, `make | tail && git commit`
#   처럼 검증이 실패해도 커밋되는 모양이 10번 중 9번 나왔고, 실패한 커밋이 2개 남았다.
#   검증(go test·make·pytest·bash -n ...)이 git commit 보다 앞에 있으면 연결 방식과 상관없이 막는다.
#   && 로 이은 것도 막는다 - 검증 출력을 보지 않고 커밋하는 것이 같기 때문이다.
#   이 검사를 따로 훅으로 두지 않은 것은, 이미 설치된 PC 들이 다시 설치하지 않아도 자동 업데이트만으로 걸리게 하려는 것이다.
#
# 하나 더: Claude Code 에 든 rm 안전 검사가 사용자에게 물을 모양. 실행 전에 Claude 에게 되돌려 안 묻는 모양으로 다시 쓰게 한다.
#   그 검사는 무엇을 지우는지가 아니라 명령을 끝까지 읽을 수 있는지를 봐서, 방금 만든 임시 파일을 지울 때도 묻고 권한 확인을 꺼도 묻는다.
#   아래는 전부 Claude Code 2.1.358 에서 명령을 하나씩 돌려 본 것이다 (2026-12-31).
#   (1) rm·rmdir 대상이 "$S/$f" 처럼 변수로 시작해 바로 / 와 변수가 온다. "${S:?}/$f", "$S/글자$f", 둘 다 글자로 대입한 것은 안 묻는다
#   (2) sh -c '...' 안에 받은 인자를 쓰는 함수가 있고 "$@"·$1·$cmd 를 명령으로 실행하거나 eval "$(...)" 을 하는데, 같은 호출에 rm 이 있다.
#       같은 내용을 파일이나 heredoc 으로 돌리면 안 묻는다. eval 은 묻는 때와 안 묻는 때가 있는데 가르는 기준을 못 찾아 다 되돌린다
#   (3) zsh 에만 있는 ${(f)x}, ${${x}...} 문법. rm 이 없어도 묻는다
#   (4) cd 뒤에 상대 경로로 rm 폴더/*. cd 가 절대 경로여도 묻는다. 절대 경로/*, 폴더/접두사*, (cd ..; rm ..) 는 안 묻는다
#   셸 heredoc 과 ssh 로 넘기는 문자열 안은 그 검사가 안 물어서 여기서도 안 본다.
#   지울 곳이 전부 임시 폴더(/tmp, /var/tmp) 안이라고 풀리는 때만 되돌린다. 작업 폴더·결과물이거나 어디인지 모르면 그대로 둬서 사용자에게 묻게 한다.
#   모양만 보고 되돌리던 판은 ~/project/results 를 지우는 명령도 안 묻는 모양으로 바꾸게 해, 떴어야 할 확인 창을 없앴다.
#   임시 폴더 안이어도 다시 필요할 만한 것(오래 돌린 기록, 커밋 안 한 worktree, 다른 세션 것 ...)이면 모양과 상관없이 지우지 않게 되돌린다.
#   무엇을 그렇게 보는지는 temp_value.py 에 있다. 파일만 봐서 모르는 표·문서·그림은 모델에게 묻는다(3~4초, 다른 검사를 다 지난 뒤).
#   rm 말고 git worktree remove, find -delete, 파이썬 삭제, 돌리는 스크립트 파일 안의 지우기도 본다 (temp_delete.py).
#   rm 이 (2) 의 스크립트 안에만 있으면 되돌리지 않는다. 파일로 옮기라고 하면 무엇을 지우는지가 검사에서 가려진다. 사용자가 보고 정한다.
#
# 입력: 훅 JSON (stdin). tool_name, tool_input.command 를 쓴다.
# 출력: 막을 때만 permissionDecision=deny 를 담은 JSON 한 줄. 나머지는 아무것도 안 낸다.
# 언제나 0 으로 끝난다. 이 훅이 깨지면 막지 않고 통과시킨다.
import json
import os
import re
import sys

SHELLS = r"(?:bash|sh|zsh|dash|ssh)"
HEREDOC = re.compile(r"(?<!<)<<(-?)\s*(['\"]?)([A-Za-z_][\w.-]*)\2")
# 루프 키워드는 명령 자리에 있어야 한다: 줄 처음, ; & | ( { 따옴표 뒤, then/do/else 뒤
LOOP = re.compile(
    r"(?:^|(?<=[\n;&|({`'\"])|(?<=\bthen)|(?<=\bdo)|(?<=\belse))[ \t]*"
    r"(until|while)[ \t]+((?:[^\n]|\\\n)*?)[ \t]*(?:;|\n)\s*do\b"
)
WORD = re.compile(r"\b(do|done)\b")
CMP = re.compile(r"-(?:lt|le|gt|ge)\b|\(\([^()]*[<>][^()]*\)\)")
OUTER = re.compile(r"\btimeout[ \t]+(?:-\S+[ \t]+)*\d+[smhd]?[ \t]+(?:\S+=\S*[ \t]+)*" + SHELLS + r"\b")
TIMEOUT_WORD = re.compile(r"\btimeout[ \t]+(?:-\S+[ \t]+)*\d")
# 따옴표 문자열을 셸이 실행하는 자리: 여는 따옴표 바로 앞이 이 모양이면 그 안은 명령이다
LAUNCHER = re.compile(
    r"(?:\b(?:bash|sh|zsh|dash|ksh)[ \t]+(?:-[A-Za-z]+[ \t]+)*-[A-Za-z]*c[ \t]*"
    r"|\beval[ \t]*"
    r"|\b(?:ssh|su|watch)\b[^;&|\n'\"]*)$"
)


def strip_heredocs(text, keep_shell=True):
    """셸이 받지 않는 heredoc 본문을 지운다. keep_shell 이 False 면 셸이 받는 것도 지운다. timeout 으로 감싼 셸 heredoc 도 상한이 있으니 지운다."""
    lines = text.split("\n")
    out = []
    i = 0
    while i < len(lines):
        line = lines[i]
        out.append(line)
        i += 1
        for m in HEREDOC.finditer(line):
            strip_tabs, word = m.group(1) == "-", m.group(3)
            head = line[:m.start()]
            keep = keep_shell and re.search(r"(?:^|[\s;&|(])" + SHELLS + r"\b", head) and not TIMEOUT_WORD.search(head)
            while i < len(lines):
                body = lines[i]
                i += 1
                if (body.lstrip("\t") if strip_tabs else body) == word:
                    out.append(body)
                    break
                if keep:
                    out.append(body)
    return "\n".join(out)


def strip_comments(text):
    """따옴표 밖의 # 주석을 지운다. $# ${#v} 같은 것은 앞이 공백이 아니라서 남는다."""
    out = []
    q = None
    i = 0
    n = len(text)
    while i < n:
        c = text[i]
        if q == "'":
            if c == "'":
                q = None
        elif q == '"':
            if c == "\\" and i + 1 < n:
                out.append(c)
                i += 1
                c = text[i]
            elif c == '"':
                q = None
        else:
            if c == "\\" and i + 1 < n:
                out.append(c)
                i += 1
                c = text[i]
            elif c in "'\"":
                q = c
            elif c == "#" and (i == 0 or text[i - 1] in " \t\n;&|("):
                while i < n and text[i] != "\n":
                    i += 1
                continue
        out.append(c)
        i += 1
    return "".join(out)


def quote_spans(text):
    """맨 바깥 따옴표 문자열의 (여는 위치, 닫는 위치) 목록."""
    spans = []
    q = None
    start = 0
    i = 0
    n = len(text)
    while i < n:
        c = text[i]
        if q is None:
            if c == "\\":
                i += 2
                continue
            if c in "'\"":
                q, start = c, i
        elif q == '"' and c == "\\":
            i += 2
            continue
        elif c == q:
            spans.append((start, i))
            q = None
        i += 1
    if q is not None:
        spans.append((start, n))
    return spans


def runs_as_shell(text, pos, spans):
    """pos 가 따옴표 밖이거나, 셸이 실행하는 따옴표 문자열 안이면 True."""
    for s, e in spans:
        if s < pos < e:
            return bool(LAUNCHER.search(text[max(0, s - 200):s]))
    return True


def loop_end(text, start):
    """start 바로 뒤의 do 와 짝이 맞는 done 의 끝 위치. 못 찾으면 글 끝."""
    depth = 1
    for m in WORD.finditer(text, start):
        depth += 1 if m.group(1) == "do" else -1
        if depth == 0:
            return m.end()
    return len(text)


def quoted_span(text, pos):
    """pos 이후 처음 여는 따옴표부터 닫는 따옴표까지의 (시작, 끝). 없으면 None."""
    m = re.compile(r"['\"]").search(text, pos)
    if not m:
        return None
    q, i = m.group(0), m.end()
    while i < len(text):
        if q == '"' and text[i] == "\\":
            i += 2
            continue
        if text[i] == q:
            return m.start(), i
        i += 1
    return m.start(), len(text)


def wrapped_by_timeout(text, loop_start):
    """loop_start 가 timeout N bash -c '...' 같은 감싸개의 따옴표 안에 있나."""
    for m in OUTER.finditer(text, 0, loop_start):
        span = quoted_span(text, m.end())
        if span and span[0] < loop_start < span[1]:
            return True
    return False


def uncapped_loops(command):
    text = strip_comments(strip_heredocs(command.replace("\r\n", "\n")))
    found = []
    spans = quote_spans(text)
    for m in LOOP.finditer(text):
        kw, cond = m.group(1), m.group(2)
        if not runs_as_shell(text, m.start(1), spans):
            continue
        end = loop_end(text, m.end())
        region = text[m.start():end]
        if kw == "while":
            if not re.search(r"\bsleep\b", region) or re.search(r"\bread\b", cond):
                continue
        if CMP.search(region) or wrapped_by_timeout(text, m.start()):
            continue
        found.append(region.strip())
    return found


# 명령 자리에 온 검증 명령과 git commit. 명령 자리 = 줄 처음, ; & | ( { 뒤, then/do 뒤
CMDPOS = r"(?:^|(?<=[\n;&|({`'\"])|(?<=\bthen)|(?<=\bdo))[ \t]*(?:(?:sudo|time|timeout[ \t]+(?:-\S+[ \t]+)*\d+[smhd]?|env(?:[ \t]+\S+=\S*)*|\S+=\S*)[ \t]+)*"
VERIFY = re.compile(
    CMDPOS + r"((?:\S*/)?(?:"
    r"go[ \t]+(?:test|build|vet)\b|make\b|gmake\b|pytest\b|python3?[ \t]+-m[ \t]+(?:pytest|unittest)\b|tox\b"
    r"|npm[ \t]+(?:test|run[ \t]+(?:test|build|lint))\b|yarn[ \t]+(?:test|build|lint)\b|pnpm[ \t]+(?:test|build)\b"
    r"|cargo[ \t]+(?:test|build|check|clippy)\b|mvn\b|gradle\b|\./gradlew\b|ctest\b|tsc\b"
    r"|(?:bash|sh|zsh)[ \t]+-n\b|shellcheck\b|lint-shell\.sh\b|test-[\w-]+\.sh\b|run\.sh\b))"
)
COMMIT = re.compile(CMDPOS + r"(git(?:[ \t]+-C[ \t]+\S+)?[ \t]+commit\b)")


def verify_then_commit(command):
    """검증 명령 뒤에 git commit 이 오면 (검증, 커밋) 조각을 낸다. 없으면 None."""
    text = strip_comments(strip_heredocs(command.replace("\r\n", "\n")))
    spans = quote_spans(text)
    commits = [m for m in COMMIT.finditer(text) if runs_as_shell(text, m.start(1), spans)]
    if not commits:
        return None
    first_commit = commits[0].start(1)
    for m in VERIFY.finditer(text):
        if m.start(1) < first_commit and runs_as_shell(text, m.start(1), spans):
            return m.group(1).strip(), commits[0].group(1).strip()
    return None


RM = re.compile(CMDPOS + r"(?:command[ \t]+)?(rm|rmdir)[ \t]+")
ANY_CMD = re.compile(CMDPOS + r"(?:command[ \t]+)?([\w./~$\"{][^\s;&|()=]*)(?=[\s;&|)]|$)")
SHELL_C = re.compile(r"\b(?:bash|sh|zsh|dash|ksh)[ \t]+(?:-\S+[ \t]+)*-[A-Za-z]*c[ \t]*$")
VAR_VAR = re.compile(r"\$(?:\{(\w+)\}|(\w+))/+\$(?:\{(\w+)[^}]*\}|(\w+))")
FUNC = re.compile(r"(?:^|[\s;&|(){}])(?:[\w-]+[ \t]*\(\)|function[ \t]+[\w-]+(?:[ \t]*\(\))?)\s*\{")
POSITIONAL = re.compile(r"\$\{?[@*1-9]")
DYN_CMD = re.compile(r"(?:^|(?<=[\n;&|({])|(?<=\bthen)|(?<=\bdo)|(?<=\belse))[ \t]*(\"?\$\{?[@*\w])")
EVAL_SUB = re.compile(CMDPOS + r"(eval[ \t]+\"?\$\()")
ZSH_FLAG = re.compile(r"\$\{(?:\([A-Za-z@]|\$\{)")
CD = re.compile(CMDPOS + r"(cd)[ \t]+[^\s;&|)]")
REL_ALL = re.compile(r"[\w.][^\s$~]*/\*$")


def inside(spans, pos):
    return any(s < pos < e for s, e in spans)


def words_from(text, i):
    """i 부터 그 명령이 끝날 때까지의 낱말들. 낱말의 따옴표는 남긴다."""
    words, cur, q = [], "", None
    while i < len(text):
        c = text[i]
        if c == "\\" and q != "'":
            cur += "" if text[i:i + 2] == "\\\n" else text[i:i + 2]
            i += 2
            continue
        if q:
            q = None if c == q else q
        elif c in "'\"":
            q = c
        elif c in "\n;&|)" or c in " \t":
            if cur:
                words.append(cur)
            cur = ""
            if c not in " \t":
                break
            i += 1
            continue
        cur += c
        i += 1
    if cur:
        words.append(cur)
    return words


def rm_words(text, spans):
    """따옴표 밖에 있는 rm·rmdir 마다 (위치, 그 인자 낱말들)."""
    for m in RM.finditer(text):
        if not inside(spans, m.start(1)):
            yield m.start(1), words_from(text, m.end())


def command_words(text, spans):
    """따옴표 밖의 명령마다 (위치, 명령 이름부터의 낱말들). 다른 도구로 지우는 것을 찾을 때 쓴다."""
    for m in ANY_CMD.finditer(text):
        if not inside(spans, m.start(1)):
            words = words_from(text, m.start(1))
            if words:
                yield m.start(1), words


def literal_var(name, text):
    """이 명령 안에서 글자로만 대입된 변수인가. 그러면 안전 검사가 값을 알아서 안 묻는다."""
    if re.search(r"\bfor[ \t]+%s\b|\bread\b[^;\n]*\b%s\b" % (name, name), text):
        return False
    vals = re.findall(r"(?:^|(?<=[\s;&|(]))%s=(\"[^\"]*\"|'[^']*'|[^\s;&|]*)" % name, text)
    return bool(vals) and all(v.strip("'\"") and "$" not in v and "`" not in v for v in vals)


ASSIGN = re.compile(r"(?:^|(?<=[\s;&|(]))([A-Za-z_]\w*)=((?:\"[^\"]*\"|'[^']*'|\$\([^()]*\)|[^\s;&|()\"'])*)")
LOOP_VAR = re.compile(r"\bfor[ \t]+(\w+)(?:[ \t]+in\b([^;\n]*))?|\bread\b([^;&|\n<]*)")
MKTEMP = re.compile(r"\$\(mktemp(?:[ \t]+-[dqu]+)*(?:[ \t]+/tmp/[\w./-]+)?\)$")
EXPAND = re.compile(r"\$\([^()]*\)|`[^`]*`|\$\{(\w+)(?::\?[^}]*)?\}|\$\{[^}]*\}|\$(\w+)|\$[@*#?!$-]")
TEMP_ROOTS = ("/tmp", "/var/tmp")
ANY = "\0"  # 값을 모르는 자리


def variables(text, base=None):
    """이 글에서 대입된 변수의 값. 두 번 넘게 다르게 대입됐거나 못 푸는 것은 ANY."""
    env = dict(base or {})
    seen = set()
    for m in ASSIGN.finditer(text):
        name, raw = m.group(1), m.group(2)
        val = "/tmp/mktemp.d" if MKTEMP.match(raw.strip('"')) else expand(raw, env)
        env[name] = ANY if name in seen and env.get(name) != val else val
        seen.add(name)
    for m in LOOP_VAR.finditer(text):
        for name in [m.group(1)] if m.group(1) else re.findall(r"(?<![-\w])[A-Za-z_]\w*", m.group(3) or ""):
            env[name] = ANY + "/.." if ".." in (m.group(2) or "") else ANY
    return env


def expand(word, env):
    if word[:1] == "'" and word[-1:] == "'":
        return word[1:-1]
    return EXPAND.sub(lambda m: env.get(m.group(1) or m.group(2) or "", ANY), word.replace('"', "").replace("'", ""))


def cwd_at(text, spans, pos, cwd, env):
    """pos 에서의 작업 폴더. 못 풀면 None."""
    if re.search(r"\b(?:pushd|popd)\b", text[:pos]):
        return None
    for m in CD.finditer(text, 0, pos):
        if inside(spans, m.start(1)):
            continue
        if text[:m.start(1)].rstrip(" \t").endswith("("):
            return None
        arg = re.match(r"cd[ \t]+(?:--[ \t]+)?((?:\"[^\"]*\"|'[^']*'|[^\s;&|)])+)", text[m.start(1):])
        to = expand(arg.group(1), env) if arg else ANY
        if ANY in to or to[:1] in ("-", "~") or not (to.startswith("/") or cwd):
            return None
        cwd = os.path.normpath(os.path.join(cwd or "/", to))
    return cwd


def is_temp(word, env, cwd):
    """지울 대상 낱말이 틀림없이 임시 폴더 안인가."""
    path = expand(word, env)
    if not path or path[0] in (ANY, "~") or (path[0] != "/" and not cwd):
        return False
    path = os.path.join(cwd or "/", path)
    cut = re.search(r"[\0*?\[{]", path)
    if cut and ".." in path[cut.start():]:
        return False
    # 모르는 이름이나 glob 이 끼면 그 앞의 폴더로 본다. /tmp/* 처럼 임시 폴더 바로 아래를 훑는 것은 남의 것이 섞인다
    known = os.path.normpath(path[:cut.start()].rpartition("/")[0] or "/") if cut else os.path.normpath(path)
    roots = set(TEMP_ROOTS) | {os.path.realpath(r) for r in TEMP_ROOTS}
    return all(any(p.startswith(r + "/") for r in roots) for p in (known, os.path.realpath(known)))


def loop_words(text):
    """for 가 글자로 적힌 목록을 도는 변수의 {이름: [값]}."""
    out = {}
    for m in LOOP_VAR.finditer(text):
        ws = (m.group(2) or "").split() if m.group(1) else []
        if ws and not re.search(r"[$`*?\[{]", m.group(2)):
            out[m.group(1)] = [w.strip("'\"") for w in ws]
    return out


def shell_units(text, spans, scripts, cwd, base=None):
    """명령과 그 안의 sh -c 스크립트마다 (글, 따옴표 자리, 변수 값, 시작할 때의 작업 폴더)."""
    outer_env = variables(text, base)
    units = [(text, spans, outer_env, cwd)]
    for start, double, body in scripts:
        units.append((body, quote_spans(body), variables(body, outer_env if double else None),
                      cwd_at(text, spans, start, cwd, outer_env)))
    return units


def rm_operands(text, spans, scripts, cwd, base=None):
    """명령에 든 rm·rmdir 의 대상마다 (rm 인가, 낱말, 변수 값, 그때의 작업 폴더, 도는 목록)."""
    for unit, sp, env, base in shell_units(text, spans, scripts, cwd, base):
        loops = loop_words(unit)
        for pos, words in rm_words(unit, sp):
            here = cwd_at(unit, sp, pos, base, env)
            skip = opts_done = False
            for w in words:
                if skip or re.match(r"\d*[<>]", w):
                    skip = not skip and bool(re.match(r"\d*[<>]+$", w))
                    continue
                if w == "--" or (w[0] == "-" and not opts_done):
                    opts_done = opts_done or w == "--"
                    continue
                yield not unit.startswith("rmdir", pos), w, env, here, loops


def only_temp(text, spans, scripts, cwd):
    """명령에 든 rm 의 대상이 전부 임시 폴더 안인가. 하나라도 못 풀면 False."""
    if not all(is_temp(w, env, here) for _, w, env, here, _ in rm_operands(text, spans, scripts, cwd)):
        return False
    # 따옴표 안(ssh 로 넘기는 것 등)에 풀지 않은 rm 이 더 있으면 모르는 것이다
    count = len(list(rm_words(text, spans))) + sum(len(list(rm_words(b, quote_spans(b)))) for _, _, b in scripts)
    return count >= len(RM.findall(text))


def temp_paths(text, spans, scripts, cwd, base=None):
    """rm 이 임시 폴더에서 지울 경로들. 모르는 자리는 * 로 둔다."""
    out = []
    roots = tuple(r + "/" for r in TEMP_ROOTS)
    for is_rm, w, env, here, loops in rm_operands(text, spans, scripts, cwd, base):
        if not is_rm:
            continue  # rmdir 은 빈 폴더만 지운다
        envs = [env]
        for name, vals in loops.items():
            if re.search(r"\$\{?%s\b" % name, w):
                envs = [dict(e, **{name: v}) for e in envs for v in vals][:200]
        for e in envs:
            path = expand(w, e)
            if not path or path[0] in (ANY, "~") or (path[0] != "/" and not here):
                continue
            path = os.path.normpath(os.path.join(here or "/", path)).replace(ANY, "*")
            if path.startswith(roots):
                out.append(path)
    return out


def split_scripts(command):
    """명령을 (따옴표 밖 글, 따옴표 자리, sh -c 스크립트들) 로 나눈다."""
    text = strip_comments(strip_heredocs(command.replace("\r\n", "\n"), keep_shell=False))
    spans = quote_spans(text)
    scripts = []
    for s, e in spans:
        if SHELL_C.search(text[max(0, s - 200):s]):
            body = text[s + 1:e]
            double = text[s] == '"'
            scripts.append((s, double, re.sub(r"\\([\"$`\\])", r"\1", body) if double else body))
    return text, spans, scripts


def rm_prompt(command, cwd=None):
    """안전 검사가 사용자에게 물을 모양이고 지울 것이 전부 임시 폴더 안이면 Claude 에게 줄 말을 낸다. 아니면 None."""
    text, spans, scripts = split_scripts(command)
    hit = asking_shape(text, spans, [b for _, _, b in scripts])
    return hit if hit and only_temp(text, spans, scripts, cwd) else None


def asking_shape(text, spans, scripts):
    """안전 검사가 사용자에게 물을 모양이면 (무엇, 고치는 법). 아니면 None."""
    m = next((m for m in ZSH_FLAG.finditer(text)
              if not any(s < m.start() < e and text[s] == "'" for s, e in spans)), None)
    if m:
        return ("zsh 에만 있는 `%s...}` 문법" % m.group(0),
                "줄마다 돌 때는 `while IFS= read -r l; do ...; done < <파일>` 로 쓰세요.")
    outer = list(rm_words(text, spans))
    for unit, rms in [(text, outer)] + [(b, list(rm_words(b, quote_spans(b)))) for b in scripts]:
        for _, words in rms:
            for w in words:
                v = VAR_VAR.match(w.replace('"', ""))
                if v and not all(literal_var(n, unit) for n in v.groups() if n):
                    a = v.group(1) or v.group(2)
                    return ("지울 대상 `%s`" % w[:80],
                            "첫 변수를 `${%s:?}` 로 쓰면(`\"${%s:?}/...\"`) 묻지 않습니다. 변수가 비면 멈추므로 더 안전하기도 합니다." % (a, a)
                            if not a.isdigit() else "절대 경로를 그대로 적거나 이름 있는 변수에 담아 `${이름:?}` 로 쓰세요.")
    if not outer:
        return None
    cds = [m.start(1) for m in CD.finditer(text)
           if not inside(spans, m.start(1)) and not text[:m.start(1)].rstrip(" \t").endswith("(")]
    for pos, words in outer:
        w = next((w for w in words if REL_ALL.match(w)), None)
        if w and cds and cds[0] < pos:
            return ("`cd` 뒤에 상대 경로로 지우는 `%s`" % w[:80],
                    "`cd` 에 기대지 말고 절대 경로로 쓰세요(`/절대/경로/%s`). 이름이 정해진 파일이면 하나씩 적거나 접두사를 붙입니다." % w[:80])
    for b in scripts:
        if not (FUNC.search(b) and POSITIONAL.search(b)):
            continue
        bs = quote_spans(b)
        if any(not inside(bs, m.start(1)) for r in (DYN_CMD, EVAL_SUB) for m in r.finditer(b)):
            return ("`sh -c` 안에 함수와, 돌려 봐야 아는 명령(`\"$@\"`, `$1`, `$cmd`, `eval \"$(...)\"`)이 있는데 같은 호출에 `rm` 이 있는 것",
                    "그 스크립트를 스크래치패드 파일로 써서 `bash <파일>` 로 돌리세요. "
                    "`rm` 은 그 파일에 넣지 말고 지금처럼 밖에, 무엇을 지우는지 보이게 둡니다.")
    return None


def review_temp(cmd, d):
    """임시 폴더에서 지우려는 것을 본다. (남길 것 [(경로, 이유)], 모델에게 물어볼 것, 세션). 못 가리면 빈 것."""
    try:
        sys.dont_write_bytecode = True
        import temp_delete
        text, spans, scripts = split_scripts(cmd)
        # 원격·컨테이너 안에서 지우는 경로는 이 PC 의 것이 아니다
        scripts = [s for s in scripts if not temp_delete.REMOTE.search(text[:s[0]])]
        paths = [(p, "") for p in temp_paths(text, spans, scripts, d.get("cwd"))] if "rm" in cmd else []
        try:
            paths += temp_delete.paths(sys.modules[__name__], cmd, d.get("cwd"))
        except Exception:
            pass  # 다른 지우기를 못 풀어도 rm 은 본다
        if not paths:
            return [], [], None
        import temp_value
        return temp_value.review(paths, d.get("transcript_path"), d.get("tool_use_id"))
    except Exception:
        return [], [], None


def deny(msg):
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse",
                                             "permissionDecision": "deny",
                                             "permissionDecisionReason": msg}}, ensure_ascii=False))


def deny_kept(keep):
    shown = ", ".join("`%s` (%s)" % k for k in keep[:5]) + (" 외 %d개" % (len(keep) - 5) if len(keep) > 5 else "")
    deny("[until-guard] 실행하지 않았습니다. 이 명령이 지우는 것 중에 다시 필요할 만한 것이 들어 있습니다: %s. "
         "이것은 남기고 나머지만 지우세요. 돌리려던 스크립트가 지우는 것이면 출력 위치를 새 폴더로 바꿔 돌립니다. "
         "사용자에게 지울지 묻느라 멈추지 말고, 끝 보고에 남긴 경로와 이유를 한 줄로 적습니다"
         "(팀원이면 결과에 적어 팀장에게 넘깁니다). 사용자가 지우라고 하면 그때 지웁니다. "
         "옮기거나 비우거나 다른 명령으로 지워서 피하지 않습니다. 도는 프로세스가 쓰는 중이면 내가 띄운 것인지 보고, 내 것이면 끝낸 뒤 지웁니다."
         % shown)


def main():
    d = json.load(sys.stdin)
    if d.get("tool_name") != "Bash":
        return
    cmd = (d.get("tool_input") or {}).get("command") or ""
    if "commit" in cmd:
        hit = verify_then_commit(cmd)
        if hit:
            msg = (
                "[until-guard] 검증(`%s`)과 `%s` 을 한 호출에 넣어 실행하지 않았습니다. "
                "`(...; echo rc=$?) && git commit` 이나 `make | tail && git commit` 은 검증이 실패해도 커밋되고, "
                "&& 로 이어도 검증 출력을 보지 않고 커밋하게 됩니다 (CLAUDE.md git 쓰기 절 \"검증이 끝나야 커밋한다\"). "
                "검증만 먼저 돌려 출력과 종료 코드를 보고, 통과했으면 다음 호출에서 git add·commit 하세요."
                % hit
            )
            print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse",
                                                     "permissionDecision": "deny",
                                                     "permissionDecisionReason": msg}}, ensure_ascii=False))
            return
    keep, unsure, session = review_temp(cmd, d)
    if keep:
        deny_kept(keep)
        return
    hit = rm_prompt(cmd, d.get("cwd")) if "rm" in cmd or "${(" in cmd or "${${" in cmd else None
    if hit:
        msg = (
            "[until-guard] 실행하지 않았습니다. %s 때문에 Claude Code 의 rm 안전 검사가 사용자에게 승인을 묻습니다. "
            "지우는 것이 이번 작업에서 시험하려고 잠깐 만든 것이면 사용자에게 넘기지 말고 모양만 바꿔 다시 내세요. %s 지우는 대상은 늘리지 않습니다. "
            "임시 폴더 안이어도 다시 쓸 결과·로그·빌드 결과거나, 다시 만드는 데 오래 걸리거나, 누가 만들었는지 모르면 지우지 말고 남겨 두거나 사용자에게 물으세요 (CLAUDE.md 범위 준수 절)."
            % hit
        )
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse",
                                                 "permissionDecision": "deny",
                                                 "permissionDecisionReason": msg}}, ensure_ascii=False))
        return
    loops = uncapped_loops(cmd) if "until" in cmd or "while" in cmd else []
    if not loops:
        # 모델에게 묻는 것은 몇 초 걸려서 다른 검사를 다 지난 뒤에 한다
        if unsure:
            import temp_value
            keep = temp_value.judge(unsure, session)
            if keep:
                deny_kept(keep)
        return
    head = re.sub(r"\s+", " ", loops[0])
    if len(head) > 100:
        head = head[:100] + "..."
    msg = (
        "[until-guard] 횟수 상한이 없는 대기 루프라 실행하지 않았습니다: `%s`. "
        "기다리던 대상이 죽거나 조건이 영영 안 맞으면 이 루프는 세션이 끝날 때까지 남습니다 (CLAUDE.md 원격 명령 절). "
        "상한을 넣어 다시 내세요. 예: `n=0; until <조건> || [ $n -ge 60 ]; do n=$((n+1)); sleep 5; done; [ $n -ge 60 ] && echo 기다림 상한`. "
        "루프 전체를 `timeout 600 bash -c '...'` 로 감싸도 됩니다. 조건 안의 timeout 은 한 번 시도의 상한이라 루프 상한이 아닙니다. "
        "5분 넘게 기다릴 것이면 run_in_background 로 띄우고 Monitor 로 봅니다 (waiting.md)."
        % head
    )
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse",
                                             "permissionDecision": "deny",
                                             "permissionDecisionReason": msg}}, ensure_ascii=False))


if __name__ == "__main__":
    # Windows 에서 출력이 파이프·파일로 가면 기본 인코딩(cp949)으로 나간다. 받는 쪽은 UTF-8 로 읽는다
    try:
        sys.stdout.reconfigure(encoding="utf-8")
    except Exception:
        pass
    try:
        main()
    except Exception:
        pass
    sys.exit(0)

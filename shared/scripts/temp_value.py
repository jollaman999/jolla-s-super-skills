# until-guard.py 가 부르는 모듈. 임시 폴더에서 지우려는 것이 다시 필요할 만한 것인지 실제 파일을 보고 가린다.
#
# 임시 폴더 안이라는 것만으로는 버리는 것인지 알 수 없다. 오래 돌린 측정 기록, 커밋 안 한 worktree, 다른 세션의 작업도 /tmp 에 있다.
# 사용자가 바란 것: 시험하려고 잠깐 만든 것은 묻지 말고 지우되, 다시 작업할 때 필요한 것까지 지우는 일은 없어야 한다.
#
# 남기는 것 (하나라도 맞으면):
#   - 지금 도는 프로세스가 그 안에서 돌거나 그 파일을 열고 있다
#   - 다른 세션의 폴더거나, 이 세션이 시작하기 전에 생겼거나, 이 세션 기록에 이름이 안 나온다
#   - git worktree 나 remote 가 있는 clone 인데 커밋 안 한 변경이나 어느 브랜치·remote 에도 없는 커밋이 있다
#   - 10분 넘게 쓰인 결과 파일 (로그, csv, json ...). 다시 만들려면 그만큼 걸린다
#   - 5MB 넘는 영상·디스크 이미지, 백업·DB 덤프
#   - 사용자에게 답으로 알려 준 경로
# 사용자가 마지막 메시지에서 지우라고 했으면 지운다. 남의 것은 이름까지 말했을 때만이다.
# 못 보는 것: 위 신호가 없는 결과물(짧게 만든 표·그림을 사용자에게 알리지도 않은 것), find -delete 처럼 rm 이 아닌 지우기.
import glob
import importlib.machinery
import importlib.util
import json
import os
import re
import subprocess
import time

LONG = 600  # 초
BIG = 5 << 20
MAX_FILES = 20000
MAX_SECONDS = 4
RESULT = re.compile(r"\.(?:log|out|err|jsonl?|ndjson|csv|tsv|txt|xml|html?|prof|pcap)$", re.I)
MEDIA = re.compile(r"\.(?:mp4|mov|webm|mkv|qcow2|img|iso|vmdk|vdi|vhdx?|ova|safetensors|ckpt|gguf)$", re.I)
BACKUP = re.compile(r"\.(?:sql|dump|bak)(?:\.\w+)?$|(?:^|[._-])(?:backup|rollback)(?:[._-]|$)", re.I)
SESSION_DIR = re.compile(r"/tmp/claude-\d+/(?:s/\d+|[^/\"\\ ]+/[0-9a-f]{8}-[0-9a-f-]{27})")
SAY_DELETE = re.compile(r"지워(?!지|진|질|졌)|지우(?:고|라|자|세요|면\s*돼)|삭제(?:해|하고|하자|ㄱ)|정리(?:해|하고|하자)|치워|날려|\b(?:delete|remove|clean\s*up)\b", re.I)
SAY_NO = re.compile(r"지\s*마|지\s*말|말고|말아|안\s*[돼되]|않|남겨|남기|놔\s*[둬두]|don'?t|keep", re.I)
YES = re.compile(r"^\s*(?:ㅇ+|ㄱ+|네|넵|예|응|어|그래|좋아|오케이|해|해줘|진행해?|ok(?:ay)?|yes|y|go)[\s.!~]*$", re.I)


def load_default_guard():
    p = os.path.join(os.path.dirname(os.path.realpath(__file__)), "default-guard.py")
    loader = importlib.machinery.SourceFileLoader("default_guard", p)
    m = importlib.util.module_from_spec(importlib.util.spec_from_loader("default_guard", loader))
    loader.exec_module(m)
    return m


def birth_times(paths):
    """파일이 생긴 시각. stat -c %W 가 없거나 모르면 빠진다."""
    out = {}
    for i in range(0, len(paths), 500):
        try:
            r = subprocess.run(["stat", "-c", "%W %n", "--"] + paths[i:i + 500], capture_output=True, text=True, timeout=3)
        except (OSError, subprocess.SubprocessError):
            return out
        for ln in r.stdout.splitlines():
            w, _, n = ln.partition(" ")
            if w.isdigit() and int(w) > 0:
                out[n] = int(w)
    return out


def ago(sec):
    return "%d분" % (sec // 60) if sec < 7200 else "%d시간" % (sec // 3600)


class Session:
    """세션 기록에서 읽는 것. 기록이 없으면 전부 모르는 것으로 둔다."""

    def __init__(self, transcript, tool_use_id=None):
        self.start = None
        self.own = None
        self.blob = b""
        self.main = transcript or ""
        self.guard = None
        paths = [self.main]
        m = re.search(r"^(.*)[\\/]subagents[\\/]agent-[^\\/]+\.jsonl$", self.main)
        if m:
            self.main = m.group(1) + ".jsonl"
            paths.append(self.main)
        lines = []
        for p in paths:
            try:
                with open(p, "rb") as f:
                    lines += f.read().split(b"\n")
            except OSError:
                pass
        if tool_use_id:
            t = tool_use_id.encode()
            lines = [ln for ln in lines if t not in ln]
        self.lines = lines
        self.blob = b"\n".join(lines)
        stamps = [s.decode() for ln in lines[:50] for s in re.findall(rb'"timestamp":\s*"([^"]+)"', ln)[:1]]
        if stamps:
            try:
                import datetime
                self.start = datetime.datetime.fromisoformat(min(stamps).replace("Z", "+00:00")).timestamp()
            except ValueError:
                pass
        count = {}
        for s in SESSION_DIR.findall(self.blob.decode("utf-8", "replace")):
            count[s] = count.get(s, 0) + 1
        # 다른 세션의 경로도 기록에 나올 수 있다. 세션 id 가 든 것과 가장 많이 나온 것만 내 폴더로 본다
        sid = os.path.basename(self.main)[:-6]
        self.own = {s for s in count if sid and sid in s}
        # 세션 폴더는 스크래치패드(s/번호)와 작업 출력 폴더 둘이다. 따로 고르지 않으면 긴 세션에서 자기 스크래치패드를 남의 것으로 본다
        pads = [s for s in count if re.search(r"/s/\d+$", s)]
        if pads or (count and not self.own):
            self.own.add(max(pads or count, key=count.get))

    def mentions(self, path):
        """이 경로나 그것을 품은 폴더가 기록에 나오나. 내가 만든 폴더 안에 프로그램이 만든 것은 이름이 안 나온다."""
        root = next(r for r in ("/var/tmp/", "/tmp/", "/") if path.startswith(r))
        parts = path[len(root):].split("/")
        return any(re.search(rb"(?<![\w.-])" + re.escape(p.encode()) + rb"(?![\w-])", self.blob)
                   for p in (parts[0], parts[-1]))

    def told_user(self, path):
        """Claude 가 사용자에게 쓴 글에 이 경로(나 그 안의 경로)가 나왔나."""
        key = path.encode()
        for ln in self.lines:
            if key not in ln or b'"assistant"' not in ln or b'"isSidechain":true' in ln:
                continue
            try:
                e = json.loads(ln)
            except ValueError:
                continue
            c = (e.get("message") or {}).get("content")
            for x in c if isinstance(c, list) else []:
                if x.get("type") == "text" and re.search(re.escape(path) + r"(?![\w.-]*[\w-])", x.get("text", "")):
                    return True
        return False

    def asked_to_delete(self, path, by_name):
        if self.guard is None:
            self.guard = load_default_guard()
        ex = self.guard.exchanges(self.main)
        if not ex:
            return False
        said, msg = ex[-1]
        name = os.path.basename(path)
        if YES.match(msg):
            return name in said and bool(re.search(r"지우|지울|삭제|delete|remove", said))
        return bool(SAY_DELETE.search(msg)) and not SAY_NO.search(msg) and (not by_name or name in msg)


def running_in(path):
    """path 안에서 돌거나 그 안의 파일을 연 프로세스 (pid, 이름). 이 훅의 조상은 뺀다."""
    mine, p = set(), os.getpid()
    while p > 1:
        mine.add(p)
        try:
            with open("/proc/%d/stat" % p) as f:
                p = int(f.read().rpartition(")")[2].split()[1])
        except (OSError, ValueError, IndexError):
            break
    try:
        pids = [int(d) for d in os.listdir("/proc") if d.isdigit()]
    except OSError:
        return None
    for pid in pids:
        if pid in mine:
            continue
        links = ["/proc/%d/cwd" % pid]
        try:
            links += ["/proc/%d/fd/%s" % (pid, n) for n in os.listdir("/proc/%d/fd" % pid)]
        except OSError:
            continue
        for ln in links:
            try:
                t = os.readlink(ln)
            except OSError:
                continue
            if t == path or t.startswith(path + "/"):
                try:
                    with open("/proc/%d/comm" % pid) as f:
                        return pid, f.read().strip()
                except OSError:
                    return pid, "?"
    return None


def git(d, *args):
    try:
        r = subprocess.run(["git", "-C", d, *args], capture_output=True, text=True, timeout=3)
    except (OSError, subprocess.SubprocessError):
        return None
    return r.stdout.strip() if r.returncode == 0 else None


def unsaved_git(d):
    """잃으면 되살릴 수 없는 변경이 있으면 그 말."""
    if not os.path.isfile(os.path.join(d, ".git")) and not git(d, "remote"):
        return None  # 시험하려고 git init 한 폴더
    dirty = [ln for ln in (git(d, "status", "--porcelain") or "").splitlines() if "__pycache__" not in ln]
    if dirty:
        return "커밋 안 한 변경 %d개가 있는 git 폴더" % len(dirty)
    refs = ["--not", "--remotes"] if os.path.isdir(os.path.join(d, ".git")) else ["--not", "--branches", "--remotes"]
    heads = ["HEAD", "--branches"] if refs[1] == "--remotes" else ["HEAD"]
    n = git(d, "rev-list", "--count", *heads, *refs)
    return "다른 데 없는 커밋 %s개가 있는 git 폴더" % n if n and n != "0" else None


def content_reason(path, deadline):
    """파일을 훑어 다시 만들기 어려운 것이 있으면 그 말."""
    files = []
    if os.path.isfile(path):
        files = [path]
    else:
        for root, dirs, names in os.walk(path):
            if ".git" in dirs or ".git" in names:
                why = unsaved_git(root)
                if why:
                    return why + (" `%s`" % os.path.relpath(root, path) if root != path else "")
            dirs[:] = [d for d in dirs if d not in (".git", "node_modules", "__pycache__")]
            files += [os.path.join(root, n) for n in names]
            if len(files) > MAX_FILES or time.time() > deadline:
                break
    slow = []
    for f in files:
        try:
            st = os.lstat(f)
        except OSError:
            continue
        name = os.path.basename(f)
        if BACKUP.search(name) and st.st_size:
            return "백업·덤프 `%s`" % name
        if MEDIA.search(name) and st.st_size > BIG:
            return "영상·디스크 이미지 `%s` (%dMB)" % (name, st.st_size >> 20)
        if RESULT.search(name) and st.st_size:
            slow.append((f, st.st_mtime))
    born = birth_times([f for f, _ in slow])
    span, f = max(((m - born[f], f) for f, m in slow if f in born), default=(0, ""))
    return "%s 동안 쓰인 결과 `%s`" % (ago(span), os.path.basename(f)) if span >= LONG else None


def keep_reason(path, session, deadline):
    """남겨야 할 이유. 지워도 되면 None."""
    if os.path.islink(path) or not os.path.exists(path):
        return None
    real = os.path.realpath(path)
    who = running_in(real)
    if who:
        return "도는 프로세스 %d(%s)가 쓰는 중" % who
    if session.blob:
        m = SESSION_DIR.match(path)
        other = None
        if m:
            other = "다른 세션의 폴더" if m.group(0) not in session.own else None
        else:
            born = birth_times([path]).get(path)
            if born and session.start and born < session.start - 60:
                other = "이 세션 전에 생긴 것"
            elif not session.mentions(path):
                other = "이 세션 기록에 없는 것"
        if other:
            return None if session.asked_to_delete(path, True) else other
    why = content_reason(real, deadline) or ("사용자에게 알려 준 경로" if session.blob and session.told_user(path) else None)
    return why if why and not (session.blob and session.asked_to_delete(path, False)) else None


def valuable(paths, transcript, tool_use_id=None):
    """지우려는 경로들 중 남겨야 할 것의 [(경로, 이유)]. 경로에 glob 이 있으면 펼친다."""
    real = []
    for p in paths:
        real += sorted(glob.glob(p))[:200] if re.search(r"[*?\[]", p) else [p]
    real = [p for p in dict.fromkeys(real) if os.path.lexists(p)]
    if not real:
        return []
    deadline = time.time() + MAX_SECONDS
    s = Session(transcript, tool_use_id)
    out = []
    for p in real:
        why = keep_reason(p, s, deadline)
        if why:
            out.append((p, why))
    return out

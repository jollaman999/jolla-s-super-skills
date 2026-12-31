# until-guard.py 가 부르는 모듈. rm 이 아닌 방법으로 임시 폴더에서 지우는 경로를 찾는다. 무엇을 남길지는 temp_value.py 가 정한다.
#
# 3주치 기록(Bash 29만 번)에서 rm 다음으로 많은 것이 git worktree remove 590번(그중 518번이 --force)이었다.
# find -delete, xargs rm, 파이썬 삭제는 드물지만 rm 을 막으면 옮겨 갈 자리라 같이 본다.
#
# 보는 것:
#   git worktree remove / git clean (실제로 git clean -n 을 돌려 지울 것을 받는다)
#   find ... -delete, -exec rm, | xargs rm (안전한 조건만 있으면 같은 조건으로 find 를 돌려 지울 것을 받는다)
#   ls·cat·echo·printf ... | xargs rm, unlink, shred -u, truncate -s 0, cp /dev/null, `: > 파일`, 로컬 rsync --delete
#   python (-c, heredoc, 파일) 의 os.remove·os.unlink·shutil.rmtree·Path.unlink·subprocess rm. 값은 ast 로 따라가 푼다
#   node·perl 은 글자로 적힌 경로만
#   돌리는 셸 스크립트 파일 안의 rm 과 위의 것들 (같은 명령에서 heredoc 으로 막 쓴 파일도)
# 못 보는 것: 값을 못 푸는 경로, 컴파일된 프로그램·make·npm 이 안에서 지우는 것, 다른 파일로 덮어쓰기, 원격·컨테이너 안.
import ast
import fnmatch
import os
import re
import subprocess
import warnings

ANY = "\0"
HOLE = "__UG_ANY__"  # 파이썬 소스에는 \0 을 못 넣는다
MAX = 200
# --force 없는 git worktree remove. 커밋 안 한 변경이 있으면 git 이 거절하므로 그것은 안 본다. 같은 명령에서 먼저 커밋하는 일이 잦다
GIT_GUARDS = "\0git"
MAX_SCRIPT = 200000
REMOTE = re.compile(r"\b(?:ssh|docker|podman|nerdctl|kubectl|incus|lxc|machinectl|wsl(?:\.exe)?)\b[^\n;|&]*$")
PY = re.compile(r"(?:\S*/)?python[\d.]*$")
SH = re.compile(r"(?:\S*/)?(?:bash|sh|zsh|dash|ksh)$")
HINT = re.compile(r"\brm\b|-delete\b|\bunlink|\bshred\b|\btruncate\b|\bclean\b|\bworktree\b|rmtree|os\.remove|/dev/null"
                  r"|--del|(?:^|[\n;&|(])\s*:?\s*>|\b(?:ba|z|da|k)?sh\b|python|\bnode\b|\bperl\b")
FIND_OK = {"-name", "-iname", "-path", "-ipath", "-wholename", "-regex", "-iregex", "-type", "-mmin", "-mtime", "-cmin", "-ctime",
           "-amin", "-atime", "-newer", "-size", "-maxdepth", "-mindepth", "-empty", "-not", "-o", "-or", "-a", "-and", "-prune",
           "-print", "-print0", "-user", "-group", "-perm", "-links", "-xdev", "-mount", "-depth", "-newermt", "-true", "-false"}
EMPTY = re.compile(r"(?:^|(?<=[\n;&|({]))[ \t]*(?::|true)?[ \t]*>\|?[ \t]*((?:\"[^\"]*\"|'[^']*'|[^\s;&|)<>\"'])+)[ \t]*(?=$|[\n;&|)}])")
SCRIPT_DIR = re.compile(r"\$\(\s*cd\s[^()]*\$\(\s*dirname[^()]*\)[^()]*\)|\$\(\s*dirname\s[^()]*(?:\$0|BASH_SOURCE)[^()]*\)")


def run(args, cwd=None):
    try:
        r = subprocess.run(args, cwd=cwd, capture_output=True, text=True, errors="replace", timeout=3, env=dict(os.environ, LC_ALL="C"))
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    return r.stdout if r.returncode == 0 else None


class Finder:
    """ug 는 until-guard 모듈. 변수 풀기와 낱말 나누기를 그쪽 것으로 쓴다."""

    def __init__(self, ug):
        self.ug = ug
        self.out = []     # (경로, 그것을 지우는 스크립트 파일의 이름. 명령에서 바로 지우면 "")
        self.files = {}   # 이 명령이 heredoc 으로 쓰는 파일
        self.seen = set()

    def add(self, path, cwd, inner):
        if not path or path[0] in (ANY, "~") or (path[0] != "/" and not cwd):
            return
        path = os.path.normpath(os.path.join(cwd or "/", path)).replace(ANY, "*")
        if path.startswith(tuple(r + "/" for r in self.ug.TEMP_ROOTS)) and len(self.out) < 5 * MAX:
            self.out.append((path, inner))

    # ---- 셸
    def shell(self, command, cwd, inner="", args=None, depth=0):
        ug = self.ug
        base = {}
        if args is not None and not ug.FUNC.search(command):
            base = {str(i + 1): a for i, a in enumerate(args)}
        text, spans, scripts = ug.split_scripts(command)
        scripts = [s for s in scripts if not REMOTE.search(text[:s[0]])]
        self.heredocs(command, text, spans, cwd, inner, base, depth)
        if inner:
            for p in ug.temp_paths(text, spans, scripts, cwd, base):
                self.add(p, cwd, inner)
        for unit, sp, env, here in ug.shell_units(text, spans, scripts, cwd, base):
            for m in EMPTY.finditer(unit):
                if not ug.inside(sp, m.start(1)):
                    self.add(ug.expand(m.group(1), env), ug.cwd_at(unit, sp, m.start(1), here, env), inner)
            for pos, words in ug.command_words(unit, sp):
                at = ug.cwd_at(unit, sp, pos, here, env)
                envs = [env]
                for name, vals in ug.loop_words(unit).items():
                    if any(re.search(r"\$\{?%s\b" % name, w) for w in words):
                        envs = [dict(e, **{name: v}) for e in envs for v in vals][:MAX]
                for e in envs:
                    self.simple([ug.expand(w, e).replace("\\", "") for w in words], words, unit, pos, at, e, inner, depth)

    @staticmethod
    def live_arms(text, args):
        """case 의 갈래 중 이번 인자로 안 가는 것을 뺀 글. 가는 갈래는 줄을 바꿔 명령 자리로 만든다."""
        def one(m):
            out, left = [], set(args or [""])
            for a in re.finditer(r"(?:^|;;&?|\n)[ \t]*\(?([\w*?|\"' .\[\]-]+)\)(.*?)(?=;;|$)", m.group(2), re.S):
                pats = [p.strip(" \"'\t") for p in a.group(1).split("|")]
                hit = {x for x in left if any(fnmatch.fnmatchcase(x, p) for p in pats)}
                left -= hit
                if hit:
                    out.append(a.group(2))
            return "\n" + "\n".join(out) + "\n"
        return re.sub(r"\bcase\b([^\n]*?)\bin\b(.*?)\besac\b", one, text, flags=re.S)

    def simple(self, w, raw, text, pos, cwd, env, inner, depth):
        """낱말로 나눈 명령 하나. w 는 변수를 푼 것, raw 는 그대로."""
        name, a = os.path.basename(w[0]), w[1:]
        if name == "git":
            self.git(a, cwd, inner)
        elif name == "find":
            self.find(a, text[pos:], cwd, inner)
        elif name in ("ls", "cat", "echo", "printf") and re.match(r"[^\n;&]*\|\s*xargs\b[^\n;|&]*\b(?:rm|unlink|shred)\b", text[pos:]):
            for x in [x for x in a if x[:1] != "-"]:
                if name == "cat":
                    for ln in (self.read(x, cwd) or "").splitlines()[:MAX]:
                        self.add(ln.strip(), cwd, inner)
                elif name == "ls" and cwd and os.path.isdir(os.path.join(cwd, x)):
                    self.add(x + "/*", cwd, inner)
                elif "%" not in x:
                    self.add(x, cwd, inner)
        elif name == "unlink" or (name == "shred" and any(re.match(r"-\w*u|--remove", x) for x in a)):
            for x in a:
                if x[:1] != "-":
                    self.add(x, cwd, inner)
        elif name == "truncate" and re.search(r"(?:-s|--size)[ =]?0\b", " ".join(a)):
            self.add(a[-1], cwd, inner)
        elif name == "cp" and "/dev/null" in a[:-1]:
            self.add(a[-1], cwd, inner)
        elif name == "rsync" and any(x.startswith("--del") for x in a) and "-n" not in a and "--dry-run" not in a:
            self.rsync(a, cwd, inner)
        elif PY.match(w[0]):
            self.python_cmd(a, raw[1:], text, cwd, env, inner)
        elif name in ("node", "perl") and any(x in ("-e", "-E") for x in a):
            i = next(i for i, x in enumerate(a) if x in ("-e", "-E"))
            self.literal_code("".join(a[i + 1:i + 2]), cwd, inner)
        elif depth < 2:
            if SH.match(w[0]) or w[0] in (".", "source"):
                while a and a[0][:1] == "-" and "c" not in a[0]:
                    a = a[1:]
                if not a or a[0][:1] == "-":
                    return
                w, a = a, a[1:]
            elif not (w[0].endswith(".sh") or (w[0][:1] in "/." and "/" in w[0])):
                return
            else:
                w = w[:1]
            body = self.read(w[0], cwd)
            if body is None or (w[0], tuple(a)) in self.seen or not HINT.search(body):
                return
            self.seen.add((w[0], tuple(a)))
            if re.match(r"#!.*python", body):
                self.python(body, [w[0]] + a, cwd, env, inner or os.path.basename(w[0]))
            elif w[0].endswith(".sh") or re.match(r"#!.*sh\b", body) or SH.match(raw[0]):
                full = os.path.join(cwd or "/", w[0])
                body = SCRIPT_DIR.sub(lambda m: os.path.dirname(full), body)
                body = self.live_arms(body, a)
                has_func = self.ug.FUNC.search(body)
                body = re.sub(r"\$\{(\w+):?-([^{}`]*)\}", lambda m: "${%s}" % m.group(1) if has_func and m.group(1).isdigit()
                              else a[int(m.group(1)) - 1] if m.group(1).isdigit() and 0 < int(m.group(1)) <= len(a) else m.group(2), body)
                self.shell(body, cwd, inner or os.path.basename(w[0]), a, depth + 1)

    def read(self, path, cwd):
        if not path or ANY in path or (path[0] != "/" and not cwd):
            return None
        full = os.path.normpath(os.path.join(cwd or "/", path))
        if full in self.files:
            return self.files[full]
        try:
            if not os.path.isfile(full) or os.path.getsize(full) > MAX_SCRIPT:
                return None
            with open(full, encoding="utf-8") as f:
                return f.read()
        except (OSError, UnicodeDecodeError):
            return None

    def git(self, a, cwd, inner):
        while a and a[0][:1] == "-":
            if a[0] in ("-C", "-c") and len(a) > 1:
                if a[0] == "-C":
                    cwd = os.path.join(cwd or "/", a[1]) if a[1][:1] == "/" or cwd else None
                    cwd = None if cwd and ANY in cwd else cwd
                a = a[1:]
            a = a[1:]
        if a[:2] == ["worktree", "remove"]:
            force = any(x == "--force" or re.match(r"-f+$", x) for x in a[2:])
            for x in a[2:]:
                if x[:1] != "-":
                    self.add(x, cwd, inner or ("" if force else GIT_GUARDS))
        elif a[:1] == ["clean"] and cwd and os.path.isdir(cwd):
            if os.path.realpath(cwd).startswith(tuple(r + "/" for r in self.ug.TEMP_ROOTS)) and not any(ANY in x for x in a):
                for ln in (run(["git", "-C", cwd, "-c", "core.quotePath=false", "clean", "-n"]
                              # -q 면 지울 것을 안 알려 준다
                              + [re.sub(r"^(-\w*?)q", r"\1", x) for x in a[1:] if x not in ("-q", "--quiet")]) or "").splitlines()[:MAX]:
                    if ln.startswith("Would remove "):
                        self.add(ln[13:].strip('"'), cwd, inner)

    def find(self, a, rest, cwd, inner):
        cut = next((i for i, x in enumerate(a) if x == "-delete" or (x in ("-exec", "-execdir", "-ok", "-okdir")
                    and re.search(r"(?:^|[\s/])(?:rm|unlink|shred)\b", " ".join(a[i + 1:i + 4])))), None)
        if cut is None:
            if not re.match(r"[^\n;&]*\|[^\n;&]*\bxargs\b[^\n;|&]*\b(?:rm|unlink|shred)\b", rest):
                return
            cut = len(a)
        a = [x for x in a[:cut]]
        n = next((i for i, x in enumerate(a) if x[:1] == "-" or x in ("(", "!")), len(a))
        tops, expr = a[:n] or ["."], a[n:]
        known = cwd or all(t[:1] == "/" for t in tops)
        if known and not any(ANY in x for x in a) and all(x in FIND_OK for x in expr if re.match(r"-[a-z]", x)):
            out = run(["find"] + tops + (["("] + expr + [")"] if expr else []) + ["-print0"], cwd or "/")
            if out is not None:
                got = [x for x in out.split("\0") if x]
                # 폴더를 지우면 그 안의 것은 따로 안 본다
                top = [x for x in got if os.path.dirname(x) not in set(got)] if len(got) < 5000 else []
                if top and len(top) <= MAX:
                    for x in top:
                        self.add(x, cwd, inner)
                    return
                if not got:
                    return
        for t in tops:
            self.add(t, cwd, inner)

    def rsync(self, a, cwd, inner):
        skip, plain, exclude, it = ("-e", "--rsh", "-f", "--filter", "--files-from", "--exclude-from"), [], [], iter(a)
        for x in it:
            if x == "--exclude":
                exclude.append(next(it, ""))
            elif x.startswith("--exclude="):
                exclude.append(x[10:])
            elif x in skip:
                next(it, None)
            elif x[:1] != "-":
                plain.append(x)
        if len(plain) != 2 or any(":" in x or ANY in x or (x[:1] != "/" and not cwd) for x in plain):
            return
        src, dst = (os.path.join(cwd or "/", x) for x in plain)
        if not src.endswith("/"):
            dst = os.path.join(dst, os.path.basename(src))
        names = {e.strip("/") for e in exclude}
        for root, dirs, files in os.walk(dst):
            rel = os.path.relpath(root, dst)
            for n in sorted(dirs + files):
                if n in names:
                    continue
                if not os.path.lexists(os.path.join(src, rel, n)):
                    self.add(os.path.join(root, n), cwd, inner)
            dirs[:] = [d for d in dirs if d not in names and os.path.lexists(os.path.join(src, rel, d))]

    # ---- heredoc
    def heredocs(self, command, text, spans, cwd, inner, base, depth):
        """파일로 쓰는 본문은 적어 두고, 파이썬이 받는 본문은 본다."""
        ug, lines, i = self.ug, command.replace("\r\n", "\n").split("\n"), 0
        env = ug.variables(text, base)
        while i < len(lines):
            line = lines[i]
            i += 1
            for m in ug.HEREDOC.finditer(line):
                body = []
                while i < len(lines) and (lines[i].lstrip("\t") if m.group(1) else lines[i]) != m.group(3):
                    body.append(lines[i])
                    i += 1
                i += 1
                code = "\n".join(body) + "\n"
                if not m.group(2):
                    code = ug.EXPAND.sub(lambda x: env.get(x.group(1) or x.group(2) or "", ANY), code)
                pos = text.find(line)
                at = ug.cwd_at(text, spans, pos if pos >= 0 else len(text), cwd, env)
                to = re.search(r"(?:>\|?|\btee(?:[ \t]+-a)?)[ \t]*((?:\"[^\"]*\"|'[^']*'|[^\s;&|<>\"'])+)", line)
                py = re.search(r"(?:^|[\s;&|(])((?:\S*/)?python[\d.]*)((?:[ \t]+[^\s;&|<>]+)*)[ \t]*$", line[:m.start()])
                if py and not REMOTE.search(line[:py.start(1)]):
                    args = [ug.expand(x, env) for x in py.group(2).split()]
                    while args and re.match(r"-\w", args[0]):
                        args = args[1:]
                    if not args or args[0] == "-":
                        self.python(code, args or ["-"], at, env, inner)
                elif to:
                    p = ug.expand(to.group(1), env)
                    if ANY not in p and (p[:1] == "/" or at):
                        self.files[os.path.normpath(os.path.join(at or "/", p))] = code

    # ---- 파이썬
    def python_cmd(self, a, raw, text, cwd, env, inner):
        for i, x in enumerate(a):
            if x == "-c" or re.match(r"-[A-Za-z]*c$", x):
                code = raw[i + 1] if i + 1 < len(raw) else ""
                if code[:1] == "'":
                    code = code[1:-1]
                else:
                    code = self.ug.EXPAND.sub(lambda m: env.get(m.group(1) or m.group(2) or "", ANY), re.sub(r'\\(["\\$`])', r"\1", code.strip('"')))
                return self.python(code, ["-c"] + a[i + 2:], cwd, env, inner)
            if x in ("-m", "-"):
                return
            if x[:1] != "-":
                body = self.read(x, cwd)
                if body and HINT.search(body):
                    self.python(body, a[i:], cwd, env, inner or os.path.basename(x))
                return

    def python(self, code, argv, cwd, env, inner):
        if not re.search(r"rmtree|unlink|remove|\brm\b", code):
            return
        try:
            with warnings.catch_warnings():
                warnings.simplefilter("ignore")
                tree = ast.parse(code.replace(ANY, HOLE))
        except (SyntaxError, ValueError, RecursionError):
            return self.literal_code(code, cwd, inner)
        Py(self, argv, cwd, env, inner).block(tree.body)

    def literal_code(self, code, cwd, inner):
        for m in re.finditer(r"(?:\b(?:rm|unlink|rmdir)(?:Sync)?|rmtree|os\.remove)[ \t]*\(?[ \t]*(['\"`])([^'\"`\n$]+)\1", code):
            self.add(m.group(2), cwd, inner)


class Py:
    """파이썬 코드에서 지우는 경로를 푼다. 값은 있을 수 있는 글자들의 목록이고, 모르면 [ANY]."""

    def __init__(self, finder, argv, cwd, shell_env, inner):
        self.f, self.argv, self.cwd, self.sh, self.inner = finder, argv, cwd, shell_env, inner
        self.env = {"__file__": [os.path.join(cwd or "", argv[0])]} if argv else {}

    def block(self, body):
        for n in body:
            self.visit(n)

    def visit(self, n):
        if isinstance(n, (ast.Assign, ast.AnnAssign)) and n.value is not None:
            for t in n.targets if isinstance(n, ast.Assign) else [n.target]:
                self.bind(t, n.value)
        elif isinstance(n, ast.For):
            self.loop(n.target, n.iter)
        elif isinstance(n, (ast.ListComp, ast.SetComp, ast.GeneratorExp, ast.DictComp)):
            for g in n.generators:
                self.loop(g.target, g.iter)
        elif isinstance(n, ast.withitem) and isinstance(n.optional_vars, ast.Name):
            self.env[n.optional_vars.id] = [ANY]
        elif isinstance(n, ast.Call):
            self.call(n)
        for c in ast.iter_child_nodes(n):
            self.visit(c)

    def bind(self, t, value):
        if isinstance(t, ast.Name):
            got = self.ev(value)
            old = self.env.get(t.id)
            self.env[t.id] = list(dict.fromkeys((old or []) + got))[:MAX] if old else got
        elif isinstance(t, (ast.Tuple, ast.List)):
            vals = [self.ev(v) for v in value.elts] if isinstance(value, (ast.Tuple, ast.List)) else [[v] for v in self.many(value)]
            for i, x in enumerate(t.elts):
                if isinstance(x, ast.Name):
                    self.env[x.id] = vals[i] if len(vals) == len(t.elts) else [ANY]

    def loop(self, t, it):
        if isinstance(t, ast.Name):
            self.env[t.id] = self.many(it)
        elif isinstance(t, ast.Tuple):
            walk = isinstance(it, ast.Call) and self.name(it.func) == "os.walk" and it.args
            for i, x in enumerate(t.elts):
                if isinstance(x, ast.Name):
                    self.env[x.id] = self.ev(it.args[0]) if walk and i == 0 else [ANY]

    @staticmethod
    def name(f):
        parts = []
        while isinstance(f, ast.Attribute):
            parts.append(f.attr)
            f = f.value
        return ".".join([f.id] + parts[::-1]) if isinstance(f, ast.Name) else ""

    def many(self, n):
        """도는 대상이 내는 값들."""
        if isinstance(n, (ast.List, ast.Tuple, ast.Set)):
            return [v for e in n.elts for v in self.ev(e)][:MAX] or [ANY]
        if isinstance(n, ast.Call):
            f = self.name(n.func)
            if f in ("sorted", "list", "set", "reversed", "tuple") and n.args:
                return self.many(n.args[0])
            if f in ("glob.glob", "glob.iglob", "glob") and n.args:
                return self.ev(n.args[0])
            if isinstance(n.func, ast.Attribute) and n.func.attr in ("glob", "rglob", "iterdir"):
                tail = self.ev(n.args[0]) if n.args else ["*"]
                return [b + "/" + t for b in self.ev(n.func.value) for t in tail]
        if isinstance(n, ast.Subscript) and self.name(n.value) == "sys.argv" and isinstance(n.slice, ast.Slice):
            lo, hi = (getattr(x, "value", None) if x else None for x in (n.slice.lower, n.slice.upper))
            return self.argv[lo:hi] or [ANY]
        if isinstance(n, ast.Name):
            return self.env.get(n.id, [ANY])
        return [ANY]

    def join(self, *parts, sep=""):
        out = [""]
        for i, p in enumerate(parts):
            out = [(b if sep and i and b.endswith("/") else (b + sep if i else b)) + v if not (sep and v[:1] == "/") else v
                   for b in out for v in p][:MAX]
        return out

    def ev(self, n):
        if isinstance(n, ast.Constant):
            return [n.value.replace(HOLE, ANY)] if isinstance(n.value, str) else [str(n.value)]
        if isinstance(n, ast.Name):
            return self.env.get(n.id, [ANY])
        if isinstance(n, ast.JoinedStr):
            return self.join(*[self.ev(v.value) if isinstance(v, ast.FormattedValue) else self.ev(v) for v in n.values])
        if isinstance(n, ast.BinOp) and isinstance(n.op, (ast.Add, ast.Div)):
            return self.join(self.ev(n.left), self.ev(n.right), sep="/" if isinstance(n.op, ast.Div) else "")
        if isinstance(n, (ast.List, ast.Tuple)):
            return self.many(n)
        if isinstance(n, ast.IfExp):
            return self.ev(n.body) + self.ev(n.orelse)
        if isinstance(n, ast.Subscript):
            base = self.name(n.value)
            i = getattr(n.slice, "value", None)
            if base == "sys.argv" and isinstance(i, int):
                return [self.argv[i]] if -len(self.argv) <= i < len(self.argv) else [ANY]
            if base == "sys.argv":
                return self.many(n)
            if base == "os.environ":
                return [self.sh.get(i, ANY)]
        if isinstance(n, ast.Attribute) and n.attr == "parent":
            return [os.path.dirname(v) if ANY not in v else ANY for v in self.ev(n.value)]
        if isinstance(n, ast.Call):
            f = self.name(n.func)
            last = f.rpartition(".")[2] or getattr(n.func, "attr", "")
            if f == "os.path.join" or last in ("Path", "PurePath", "joinpath"):
                head = [self.ev(n.func.value)] if last == "joinpath" else []
                return self.join(*head, *[self.ev(x) for x in n.args], sep="/")
            if f in ("str", "os.fspath") or last in ("abspath", "realpath", "normpath", "expanduser"):
                return self.ev(n.args[0]) if n.args else [ANY]
            if last in ("resolve", "absolute", "as_posix") and isinstance(n.func, ast.Attribute):
                return self.ev(n.func.value)
            if last == "dirname" and n.args:
                return [os.path.dirname(v) if ANY not in v else ANY for v in self.ev(n.args[0])]
            if f in ("os.getcwd", "Path.cwd") and self.cwd:
                return [self.cwd]
            if f in ("os.environ.get", "os.getenv") and n.args:
                v = self.sh.get(getattr(n.args[0], "value", None))
                return [v] if v else self.ev(n.args[1]) if len(n.args) > 1 else [ANY]
            if last in ("glob", "iglob", "rglob", "iterdir", "sorted", "list"):
                return self.many(n)
        return [ANY]

    def call(self, n):
        f = self.name(n.func)
        attr = f.rpartition(".")[2] or getattr(n.func, "attr", "")
        targets = []
        if f == "os.chdir" and n.args:
            to = self.ev(n.args[0])[0]
            self.cwd = None if ANY in to else os.path.join(self.cwd or "/", to)
        elif f in ("os.remove", "os.unlink", "shutil.rmtree", "rmtree", "unlink", "remove") and n.args:
            targets = self.ev(n.args[0])
        elif attr == "unlink" and isinstance(n.func, ast.Attribute) and not f.startswith("os."):
            targets = self.ev(n.func.value)
        elif f == "os.system" or f.startswith("subprocess."):
            arg = n.args[0] if n.args else None
            if isinstance(arg, (ast.List, ast.Tuple)) and arg.elts:
                words = [self.ev(e) for e in arg.elts]
                if words[0] == ["rm"]:
                    targets = [v for w in words[1:] for v in w if v[:1] != "-"]
            elif arg is not None:
                for s in self.ev(arg):
                    if re.search(r"\brm\b", s) and ANY not in s:
                        text, spans, scripts = self.f.ug.split_scripts(s)
                        for p in self.f.ug.temp_paths(text, spans, scripts, self.cwd):
                            self.f.add(p, self.cwd, self.inner)
        for t in targets:
            self.f.add(t, self.cwd, self.inner)


def paths(ug, command, cwd):
    """[(경로, 그것을 지우는 스크립트 파일의 이름이나 "")]. 경로의 모르는 자리는 *."""
    if not HINT.search(command):
        return []
    f = Finder(ug)
    f.shell(command, cwd)
    return list(dict.fromkeys(f.out))

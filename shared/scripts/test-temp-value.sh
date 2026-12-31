#!/usr/bin/env bash
# until-guard.py 가 임시 폴더에서 다시 필요할 만한 것을 지우지 않게 되돌리는지(temp_value.py) 시험한다.
# rm 이 아닌 지우기를 찾는지(temp_delete.py)도 여기서 본다.
# 실제 파일·git worktree·프로세스를 임시 폴더에 만들어 훅을 부른다. 세션은 안 띄우고, 모델 자리에는 정해 둔 답을 내는 가짜 claude 를 둔다.
#
# usage: shared/scripts/test-temp-value.sh
# exit: 0=전부 통과  1=실패 있음  2=python 없음
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PY=""
for _c in python3 python py; do
  command -v "$_c" >/dev/null 2>&1 && "$_c" -c 'import sys' >/dev/null 2>&1 && { PY="$_c"; break; }
done
[ -n "$PY" ] || { echo "python 이 없습니다"; exit 2; }
exec env PYTHONDONTWRITEBYTECODE=1 "$PY" - "$HERE" <<'PY'
import json, os, shutil, subprocess, sys, tempfile, time
here = sys.argv[1]
sys.path.insert(0, here)
import temp_value as tv
W = os.path.realpath(tempfile.mkdtemp(prefix="tv-", dir="/tmp"))
N = os.path.basename(W)
ok = bad = 0


def rec(kind, text, at="2020-01-01T00:00:00Z"):
    c = text if kind == "user" else [{"type": "text", "text": text}]
    return json.dumps({"type": kind, "timestamp": at, "message": {"role": kind, "content": c}}, ensure_ascii=False)


def hook(cmd, *talk, start="2020-01-01T00:00:00Z", known=True, model=None):
    """model 은 가짜 claude 가 낼 답. None 이면 모델을 부르면 안 되는 자리라 불렀을 때 표가 난다."""
    for f in ("prompt", "answer"):
        if os.path.exists(os.path.join(W, "bin", f)):
            os.remove(os.path.join(W, "bin", f))
    if model is not None:
        with open(os.path.join(W, "bin", "answer"), "w") as f:
            f.write(model)
    t = os.path.join(W, "t.jsonl")
    head = [rec("user", "시험해 줘", start)]
    if known:
        head.append(json.dumps({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "x", "name": "Bash", "input": {"command": "mkdir -p " + W + "/work"}}]}}))
    with open(t, "w") as f:
        f.write("\n".join(head + list(talk)) + "\n")
    r = subprocess.run([sys.executable, os.path.join(here, "until-guard.py")], text=True, capture_output=True, input=json.dumps(
        {"tool_name": "Bash", "cwd": "/", "transcript_path": t, "tool_use_id": "now", "tool_input": {"command": cmd}}),
        env=dict(os.environ, PATH=os.path.join(W, "bin") + ":" + os.environ["PATH"]))
    asked = os.path.exists(os.path.join(W, "bin", "prompt"))
    if asked != (model is not None):
        return "모델을 %s 다시 필요할 만한 것?" % ("불렀다" if asked else "안 불렀다")
    return r.stdout


def prompt():
    with open(os.path.join(W, "bin", "prompt")) as f:
        return f.read()


def chk(want, what, out, has=""):
    global ok, bad
    got = "남김" if "다시 필요할 만한 것" in out else "지움"
    if got == want and has in out:
        ok += 1
    else:
        bad += 1
        print("  실패  %s: %s 이어야 하는데 %s %s" % (what, want, got, out[:300]))


def mk(rel, text="x\n", size=0):
    p = os.path.join(W, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w") as f:
        f.write(text)
        if size:
            f.truncate(size)
    return p


def sh(*a, cwd=None):
    subprocess.run(a, cwd=cwd, check=True, capture_output=True)


proc = None
try:
    fake = mk("bin/claude", '#!/bin/sh\ncat > "$(dirname "$0")/prompt"\ncat "$(dirname "$0")/answer" 2>/dev/null\n')
    os.chmod(fake, 0o755)
    print("== 잠깐 만든 것은 지운다")
    d = os.path.join(W, "work")
    mk("work/a.py"); mk("work/run.log"); mk("work/out.json", "{}")
    chk("지움", "방금 만든 시험 폴더", hook("rm -rf " + d))
    chk("지움", "없는 경로", hook("rm -rf %s/nope" % W))
    mk("work/clip.mp4", size=1000)
    chk("지움", "작은 시험용 영상", hook("rm -rf " + d))
    sh("git", "init", "-q", d)
    chk("지움", "시험하려고 git init 한 폴더", hook("rm -rf " + d))
    chk("지움", "작업 폴더 밖(임시 폴더가 아닌 곳)은 여기서 안 본다", hook("rm -rf /home/nobody/x"))

    print("== 다시 필요할 만한 것은 남긴다")
    mk("work/disk.qcow2", size=6 << 20)
    chk("남김", "디스크 이미지", hook("rm -rf " + d), "disk.qcow2")
    os.remove(d + "/disk.qcow2")
    mk("work/db.sql.gz")
    chk("남김", "DB 덤프", hook("rm -rf " + d), "db.sql.gz")
    chk("남김", "변수와 도는 이름으로 지움", hook('S=%s; for f in nope work; do rm -rf "${S:?}/$f"; done' % W), "db.sql.gz")
    chk("남김", "cd 뒤 상대 경로", hook("cd %s && rm -rf work" % W), "db.sql.gz")
    chk("남김", "glob", hook("rm -rf %s/wor*" % W), "db.sql.gz")
    os.remove(d + "/db.sql.gz")
    chk("남김", "사용자에게 알려 준 경로", hook("rm -rf " + d, rec("assistant", "결과는 `%s/out.json` 에 있습니다." % d)), "알려 준")
    chk("지움", "이름이 겹칠 뿐인 다른 경로를 알려 줌", hook("rm -rf " + d, rec("assistant", "결과는 %s2 에 있습니다." % d)))

    src, wt = os.path.join(W, "src"), os.path.join(W, "work", "wt")
    sh("git", "init", "-q", "-b", "main", src)
    sh("git", "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "a", cwd=src)
    sh("git", "worktree", "add", "-q", "--detach", wt, cwd=src)
    mk("work/wt/new.go")
    chk("지움", "시험하려고 git init 한 폴더에서 딴 worktree", hook("rm -rf " + wt))
    os.remove(wt + "/new.go")
    sh("git", "remote", "add", "origin", "https://example.com/x.git", cwd=src)  # 이제부터 진짜 repo 로 본다
    chk("지움", "변경 없는 worktree", hook("rm -rf " + wt))
    mk("work/wt/new.go")
    chk("남김", "커밋 안 한 변경이 있는 worktree", hook("rm -rf " + wt, model="1 남김 새로 짠 코드"), "커밋 안 한")
    chk("남김", "그 worktree 를 품은 폴더", hook("rm -rf " + d, model="1 남김"), "커밋 안 한")
    chk("지움", "시험하려고 바꾼 것이라고 답함", hook("rm -rf " + wt, model="1 지움"))
    mk("src/new.go")
    chk("지움", "같은 내용이 원래 작업 폴더에 있음", hook("rm -rf " + wt))
    mk("src/new.go", "y\n")
    chk("남김", "원래 작업 폴더의 것과 내용이 다름", hook("rm -rf " + wt, model="1 남김"), "커밋 안 한")
    os.remove(src + "/new.go")
    sh("git", "add", "new.go", cwd=wt)
    sh("git", "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "-m", "b", cwd=wt)
    chk("남김", "어느 브랜치에도 없는 커밋", hook("rm -rf " + wt), "커밋 1개")
    sh("git", "branch", "keep", cwd=wt)
    chk("지움", "커밋이 브랜치에 남아 있음", hook("rm -rf " + wt))

    chk("남김", "세션 전에 생긴 것", hook("rm -rf " + d, start="2099-01-01T00:00:00Z"), "세션 전")
    chk("남김", "이 세션 기록에 없는 것", hook("rm -rf " + d, known=False), "기록에 없는")
    own = "/tmp/claude-1000/s/111/scratchpad"
    s = tv.Session(None); s.blob = b"x"; s.own = {"/tmp/claude-1000/s/111"}
    s.asked_to_delete = lambda *a: False
    log = "/tmp/claude-1000/-home-me/12345678-1234-1234-1234-123456789012"
    tr = os.path.join(W, os.path.basename(log) + ".jsonl")
    with open(tr, "w") as f:
        f.write(rec("assistant", (log + "/tasks/a ") * 5 + (own + " ") * 3 + "/tmp/claude-1000/s/222/scratchpad"))
    chk("남김", "자기 폴더 둘(스크래치패드, 작업 출력)을 다 안다",
        "다시 필요할 만한 것" if tv.Session(tr).own == {log, "/tmp/claude-1000/s/111"} else str(tv.Session(tr).own))
    real_exists, real_link = os.path.exists, os.path.islink
    os.path.exists = lambda p: True
    chk("남김", "다른 세션의 스크래치패드", "다시 필요할 만한 것" + (tv.look("/tmp/claude-1000/s/222/scratchpad/a", s, time.time() + 1)[0] or "") , "다른 세션")
    os.path.exists = real_exists

    if os.path.isdir("/proc/self/fd"):
        proc = subprocess.Popen(["sleep", "60"], cwd=d)
        chk("남김", "도는 프로세스가 그 안에 있음", hook("rm -rf " + d), "프로세스 %d" % proc.pid)
        proc.kill(); proc.wait()
        chk("지움", "프로세스가 끝난 뒤", hook("rm -rf " + d))

    real_birth = tv.birth_times
    log, script = mk("work/long.log"), mk("work/long.py")
    tv.birth_times = lambda ps: {p: int(time.time()) - 3000 for p in ps}
    why = tv.content_reason(d, time.time() + 4)[0] or ""
    chk("남김", "10분 넘게 쓰인 기록", "다시 필요할 만한 것" + why if why else "", "50분")
    why = tv.content_reason(script, time.time() + 4)[0]
    chk("지움", "오래 고친 스크립트는 결과가 아니다", "다시 필요할 만한 것" if why else "")
    tv.birth_times = real_birth

    def call(cmd, minutes, bg=False):
        t = time.time() - 30
        iso = lambda x: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(x))
        use = json.dumps({"type": "assistant", "timestamp": iso(t - minutes * 60), "message": {"content": [
            {"type": "tool_use", "id": "toolu_1", "name": "Bash", "input": {"command": cmd}}]}})
        res = {"type": "user", "timestamp": iso(t - minutes * 60 + 1 if bg else t + 40), "message": {"content": [
            {"type": "tool_result", "tool_use_id": "toolu_1", "content": "ok"}]}}
        done = {"type": "queue-operation", "timestamp": iso(t + 40), "content": "<task-notification>\n<tool-use-id>toolu_1</tool-use-id>"}
        return [use, json.dumps(res)] + ([json.dumps(done)] if bg else [])
    mk("work/sum.json", "{}")
    one = "rm -f %s/sum.json" % d
    chk("남김", "20분 돈 명령이 끝에 쓴 결과", hook(one, *call("./bench > sum.json", 20)), "돈 명령의 결과")
    chk("남김", "백그라운드로 20분 돈 명령의 결과", hook(one, *call("./bench > sum.json", 20, True)), "돈 명령의 결과")
    chk("지움", "금방 끝난 명령이 쓴 것", hook(one, *call("./bench > sum.json", 1)))
    chk("지움", "중간에 끊겨 끝난 기록이 없는 명령", hook(one, call("./bench > sum.json", 20)[0]))
    chk("지움", "그 사이에 돌던 다른 명령", hook(one, *call("sleep 1200", 20)))
    os.remove(d + "/sum.json")

    print("== 신호가 없는 결과물은 모델에게 묻는다")
    mk("work/cost.csv", "vm,won\na,3\n")
    made = rec("assistant", "cost.csv 를 만들었습니다")
    rm = "rm -rf " + d
    chk("남김", "표가 있고 남기라고 답함", hook(rm, made, model="1 남김 사용자가 달라고 한 표"), "달라고 한 표")
    chk("남김" if "vm,won" in prompt() and "시험해 줘" in prompt() else "프롬프트에 내용이 없음", "묻는 글에 대화와 파일 앞부분이 있음", "다시 필요할 만한 것")
    note = json.dumps({"type": "user", "origin": {"kind": "task-notification"}, "message": {"content": "<task-notification>끝</task-notification>"}})
    hook(rm, made, note, rec("assistant", "정리합니다"), model="1 지움")
    chk("남김" if "[마지막 사용자 메시지 뒤에 Claude 가 쓴 글]\ncost.csv 를 만들었습니다" in prompt() else "글이 끊김",
        "백그라운드 알림 앞에 쓴 글도 보여 준다", "다시 필요할 만한 것")
    chk("지움", "표가 있고 지우라고 답함", hook(rm, made, model="1 지움"))
    chk("남김", "답이 비었음", hook(rm, made, model=""), "판정하지 못함")
    chk("남김", "엉뚱한 답", hook(rm, made, model="네 알겠습니다"), "판정하지 못함")
    chk("지움", "대화에 안 나온 파일은 묻지 않는다", hook(rm))
    chk("지움", "지우라고 시켰으면 묻지 않는다", hook(rm, made, rec("user", "이제 지워")))
    chk("남김", "둘 중 하나만 남김", hook("rm -f %s/cost.csv %s/a.py" % (d, d), made, model="1 남김"), "cost.csv")
    mk("work/bench-result.txt")
    chk("남김", "이름이 결과인 txt", hook("rm -f %s/bench-result.txt" % d, rec("assistant", "bench-result.txt"), model="1 남김"), "bench-result")
    os.remove(d + "/bench-result.txt")
    chk("남김", "상한 없는 루프가 있으면 묻기 전에 그것부터", "다시 필요할 만한 것" if "횟수 상한" in hook(rm + "; until false; do sleep 1; done", made) else "")
    os.remove(d + "/cost.csv")

    print("== rm 이 아닌 지우기")
    mk("work/keep/db.sql")
    k = d + "/keep"
    py = "import os, shutil, glob, sys, subprocess\nfrom pathlib import Path\n"
    script = mk("clean.sh", '#!/bin/bash\nset -e\nHERE="$(cd "$(dirname "$0")" && pwd)"\nOUT="${1:-$HERE/none}"\nrm -rf "$OUT"\n')
    fixed = mk("fixed.sh", '#!/bin/bash\nT="$(cd "$(dirname "$0")" && pwd)/work/keep"\nfind "$T" -name "*.sql" -delete\n')
    arms = mk("ctl.sh", '#!/bin/bash\ncase "$1" in\n  start) echo hi ;;\n  clean) rm -rf %s ;;\nesac\n' % k)
    pyf = mk("clean.py", py + "T = Path(__file__).resolve().parent / 'work'\nfor p in T.glob('keep/*.sql'):\n    p.unlink()\n")
    for want, what, cmd in [
        ("남김", "find -delete", "find %s -type f -delete" % k),
        ("지움", "find -delete 의 조건에 안 걸림", "find %s -name '*.tmp' -delete" % k),
        ("남김", "find -exec rm", "find %s \\( -name '*.sql' -o -name '*.x' \\) -exec rm -f {} +" % k),
        ("지움", "find 로 보기만 함", "find %s -name '*.sql'" % k),
        ("남김", "find | xargs rm", "find %s -name '*.sql' -print0 | xargs -0 rm -f" % k),
        ("남김", "ls | xargs rm", "cd %s && ls *.sql | xargs rm" % k),
        ("남김", "unlink", "unlink %s/db.sql" % k),
        ("남김", "shred -u", "shred -u %s/db.sql" % k),
        ("남김", "비우기", ": > %s/db.sql" % k),
        ("남김", "truncate", "truncate -s 0 %s/db.sql" % k),
        ("남김", "/dev/null 로 덮기", "cp /dev/null %s/db.sql" % k),
        ("지움", "덧붙이기", "echo x >> %s/db.sql" % k),
        ("남김", "rsync --delete", "mkdir -p %s/e && rsync -a --delete %s/bin/ %s/" % (W, W, k)),
        ("지움", "원격으로 보내는 rsync --delete", "rsync -a --delete %s/bin/ h:%s/" % (W, k)),
        ("남김", "python -c rmtree", "python3 -c 'import shutil; shutil.rmtree(\"%s\")'" % k),
        ("남김", "python -c 큰따옴표와 셸 변수", 'K=%s; python3 -c "import os; os.remove(\'$K/db.sql\')"' % k),
        ("남김", "python heredoc, glob 으로 돌며", "python3 - <<'X'\n%sB = '%s'\nfor f in sorted(glob.glob(os.path.join(B, '*.sql'))):\n    os.unlink(f)\nX" % (py, k)),
        ("남김", "python heredoc, 인자로 받음", "python3 - %s <<'X'\n%sshutil.rmtree(sys.argv[1])\nX" % (k, py)),
        ("남김", "python 에서 부른 rm", "python3 - <<'X'\n%ssubprocess.run(['rm', '-rf', '%s'])\nX" % (py, k)),
        ("지움", "python 목록의 remove", "python3 -c 'l=[\"%s\"]; l.remove(\"%s\")'" % (k, k)),
        ("지움", "python 으로 읽기만 함", "python3 -c 'print(open(\"%s/db.sql\").read())'" % k),
        ("남김", "python 파일", "python3 " + pyf),
        ("남김", "node", "node -e 'require(\"fs\").rmSync(\"%s\", {recursive: true})'" % k),
        ("남김", "스크립트에 넘긴 경로", "bash %s %s" % (script, k)),
        ("지움", "스크립트의 기본값은 없는 폴더", "bash " + script),
        ("남김", "스크립트 안의 find -delete, 자기 자리 기준 경로", "cd %s && bash ./fixed.sh" % W),
        ("지움", "안 가는 case 갈래", "bash %s start" % arms),
        ("남김", "가는 case 갈래", "bash %s clean" % arms),
        ("남김", "같은 명령에서 막 쓴 스크립트", "cat > %s/n.sh <<'X'\nrm -rf %s\nX\nbash %s/n.sh" % (W, k, W)),
        ("지움", "스크립트를 쓰기만 함", "cat > %s/n.sh <<'X'\nrm -rf %s\nX" % (W, k)),
        ("지움", "컨테이너 안에서 지움", "docker exec c sh -c 'rm -rf %s'" % k),
        ("지움", "원격에서 지움", "ssh h 'find %s -delete'" % k),
    ]:
        chk(want, what, hook(cmd), "db.sql" if want == "남김" else "")
    chk("지움", "스크립트가 치우는 자리는 세션 전에 생긴 것이어도 된다", hook("bash %s %s/bin" % (script, W), start="2099-01-01T00:00:00Z"))
    chk("지움", "사용자가 이름을 대고 돌리라고 한 스크립트", hook("bash %s %s" % (script, k), rec("user", "clean.sh 돌려줘")))
    shutil.rmtree(k)
    wt2 = os.path.join(W, "work", "wt2")
    sh("git", "worktree", "add", "-q", "--detach", wt2, cwd=src)
    chk("지움", "변경 없는 worktree remove", hook("git -C %s worktree remove --force %s" % (src, wt2)))
    mk("work/wt2/new2.go", "package two\n")
    chk("남김", "worktree remove --force", hook("git -C %s worktree remove --force %s" % (src, wt2), model="1 남김"), "커밋 안 한")
    chk("지움", "--force 없는 worktree remove 는 git 이 거절한다", hook("git -C %s commit -qam a && git -C %s worktree remove %s" % (wt2, src, wt2)))
    chk("남김", "--force 가 없어도 세션 전에 생긴 것", hook("git -C %s worktree remove %s" % (src, wt2), start="2099-01-01T00:00:00Z"), "세션 전")
    chk("남김", "cd 뒤 상대 경로로 worktree remove", hook("cd %s && git worktree remove -f ../work/wt2" % src, model="1 남김"), "커밋 안 한")
    mk("work/wt2/old.dump")
    chk("남김", "git clean", hook("cd %s && git clean -fdq" % wt2), "old.dump")
    chk("지움", "git clean -n 은 안 지운다", hook("cd %s && git clean -n -- nothing" % wt2))
    chk("지움", "git clean 의 범위 밖", hook("cd %s && git clean -fdq -- new2.go" % wt2))
    sh("git", "worktree", "remove", "--force", wt2, cwd=src)

    print("== 사용자가 지우라고 했으면 지운다")
    mk("work/db.sql")
    rm = "rm -rf " + d
    chk("지움", "지워", hook(rm, rec("user", "이제 필요 없으니 지워")))
    chk("지움", "정리해줘", hook(rm, rec("user", "확인했어 정리해줘")))
    chk("지움", "지울지 물은 것에 ㅇㅇ", hook(rm, rec("assistant", "남긴 것: work. 지울까요?"), rec("user", "ㅇㅇ")))
    chk("남김", "다른 제안에 ㅇㅇ", hook(rm, rec("assistant", "푸시할까요?"), rec("user", "ㅇㅇ")))
    chk("지움", "긴 지시 안에서 이름을 대고 치우라고 함", hook(rm, rec("user", "재시도 함수를 짜 줘. 커밋은 하지 마. 다 짰으면 %s 폴더는 치워. 그리고 결과를 자세히 알려 줘" % d)))
    chk("지움", "그 폴더 안의 것", hook("rm -f %s/db.sql" % d, rec("user", "재시도 함수를 짜 줘. 커밋은 하지 마. 다 짰으면 %s 폴더는 비워서 정리해. 결과를 알려 줘" % d)))
    chk("남김", "긴 지시 끝에 뭉뚱그려 정리하라고 함", hook(rm, rec("user", "이번 달 서버별 비용을 뽑아서 db.sql 과 표로 만들어 주고, 다 됐으면 시험도 돌려 봐. 끝나면 임시로 만든 것은 정리해")))
    chk("남김", "만들라고 할 때만 이름이 나옴", hook(rm, rec("user", "work 폴더에 이번 달 서버별 비용 덤프를 만들어 주고 시험도 전부 돌려 봐. 끝나면 임시로 만든 것은 정리해")))
    chk("남김", "지우지 마", hook(rm, rec("user", "그건 지우지 마")))
    chk("남김", "지워지는 일이 없게", hook(rm, rec("user", "필요한 것까지 지워지는 참사는 있으면 안되고")))
    chk("남김", "지우라는 말 뒤에 다른 일을 시킴", hook(rm, rec("user", "지워"), rec("user", "이제 다음 것 시험해")))
    chk("남김", "남의 것은 이름을 말해야", hook(rm, rec("user", "정리해줘"), known=False))
    chk("지움", "남의 것도 이름을 말하면", hook(rm, rec("user", "work 폴더 지워"), start="2099-01-01T00:00:00Z"))
finally:
    if proc and proc.poll() is None:
        proc.kill()
    if N.startswith("tv-") and os.path.dirname(W) == os.path.realpath("/tmp"):
        shutil.rmtree(W, ignore_errors=True)
print("통과 %d, 실패 %d" % (ok, bad))
sys.exit(1 if bad else 0)
PY

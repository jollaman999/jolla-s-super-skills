#!/usr/bin/env bash
# until-guard.py 가 임시 폴더에서 다시 필요할 만한 것을 지우지 않게 되돌리는지(temp_value.py) 시험한다.
# 실제 파일·git worktree·프로세스를 임시 폴더에 만들어 훅을 부른다. 세션은 안 띄운다.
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


def hook(cmd, *talk, start="2020-01-01T00:00:00Z", known=True):
    t = os.path.join(W, "t.jsonl")
    head = [rec("user", "시험해 줘", start)]
    if known:
        head.append(json.dumps({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "x", "name": "Bash", "input": {"command": "mkdir -p " + W + "/work"}}]}}))
    with open(t, "w") as f:
        f.write("\n".join(head + list(talk)) + "\n")
    r = subprocess.run([sys.executable, os.path.join(here, "until-guard.py")], text=True, capture_output=True, input=json.dumps(
        {"tool_name": "Bash", "cwd": "/", "transcript_path": t, "tool_use_id": "now", "tool_input": {"command": cmd}}))
    return r.stdout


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
    chk("지움", "변경 없는 worktree", hook("rm -rf " + wt))
    mk("work/wt/new.go")
    chk("남김", "커밋 안 한 변경이 있는 worktree", hook("rm -rf " + wt), "커밋 안 한")
    chk("남김", "그 worktree 를 품은 폴더", hook("rm -rf " + d), "커밋 안 한")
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
    chk("남김", "다른 세션의 스크래치패드", "다시 필요할 만한 것" + (tv.keep_reason("/tmp/claude-1000/s/222/scratchpad/a", s, time.time() + 1) or "") , "다른 세션")
    os.path.exists = real_exists

    if os.path.isdir("/proc/self/fd"):
        proc = subprocess.Popen(["sleep", "60"], cwd=d)
        chk("남김", "도는 프로세스가 그 안에 있음", hook("rm -rf " + d), "프로세스 %d" % proc.pid)
        proc.kill(); proc.wait()
        chk("지움", "프로세스가 끝난 뒤", hook("rm -rf " + d))

    real_birth = tv.birth_times
    log, script = mk("work/long.log"), mk("work/long.py")
    tv.birth_times = lambda ps: {p: int(time.time()) - 3000 for p in ps}
    why = tv.content_reason(d, time.time() + 4) or ""
    chk("남김", "10분 넘게 쓰인 기록", "다시 필요할 만한 것" + why if why else "", "50분")
    why = tv.content_reason(script, time.time() + 4)
    chk("지움", "오래 고친 스크립트는 결과가 아니다", "다시 필요할 만한 것" if why else "")
    tv.birth_times = real_birth

    print("== 사용자가 지우라고 했으면 지운다")
    mk("work/db.sql")
    rm = "rm -rf " + d
    chk("지움", "지워", hook(rm, rec("user", "이제 필요 없으니 지워")))
    chk("지움", "정리해줘", hook(rm, rec("user", "확인했어 정리해줘")))
    chk("지움", "지울지 물은 것에 ㅇㅇ", hook(rm, rec("assistant", "남긴 것: work. 지울까요?"), rec("user", "ㅇㅇ")))
    chk("남김", "다른 제안에 ㅇㅇ", hook(rm, rec("assistant", "푸시할까요?"), rec("user", "ㅇㅇ")))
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

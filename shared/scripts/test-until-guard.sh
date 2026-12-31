#!/usr/bin/env bash
# until-guard.py 의 판정을 시험한다. 세션을 안 띄우므로 1초 안에 끝난다.
#
# 시험 명령은 지난 세션에서 실제로 나간 명령의 모양을 그대로 쓴다. 경로·호스트·계정만 일반 이름으로 바꿨다.
# "(문법 변형)" 이 붙은 것은 실제 기록에 없던 쓰는 방식(do 를 다음 줄에, bash -c 안에)을 판정기가 따라가는지 보는 것이다.
#
# usage: shared/scripts/test-until-guard.sh
# exit: 0=전부 통과  1=실패 있음  2=python 없음
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
G="$HERE/until-guard.py"
# 이름만 보고 고르지 않는다. Windows 에는 실행하면 rc=49 로 끝나는 Store 가짜 python3 가 PATH 앞에 있을 수 있다.
PY=""
for _c in python3 python py; do
  command -v "$_c" >/dev/null 2>&1 && "$_c" -c 'import sys' >/dev/null 2>&1 && { PY="$_c"; break; }
done
[ -n "$PY" ] || { echo "python 이 없습니다"; exit 2; }

PASS=0; FAIL=0

# chk <deny|allow> <설명> [도구이름]   명령은 stdin 으로 받는다
chk() {
  local want="$1" what="$2" tool="${3:-Bash}" cmd out got
  cmd=$(cat)
  out=$(printf '%s' "$cmd" | "$PY" -c '
import json, sys
print(json.dumps({"tool_name": sys.argv[1], "tool_input": {"command": sys.stdin.read()}}))' "$tool" | "$PY" "$G")
  local rc=$?
  if [ "$rc" -ne 0 ]; then FAIL=$((FAIL+1)); printf '  실패  %s: 종료 코드 %s\n' "$what" "$rc"; return; fi
  if printf '%s' "$out" | grep -q '"permissionDecision": "deny"'; then got=deny; else got=allow; fi
  if [ "$got" = "$want" ]; then PASS=$((PASS+1))
  else FAIL=$((FAIL+1)); printf '  실패  %s: %s 여야 하는데 %s\n' "$what" "$want" "$got"; fi
}

echo "== 막아야 하는 것"
chk deny "조건 안의 timeout 은 루프 상한이 아니다" <<'CMD'
until timeout 20 ssh -n -o BatchMode=yes deploy@host.invalid 'test -s ~/work/out.pdf'; do sleep 20; done
CMD
chk deny "while ! 대신 쓴 while 폴링 (pgrep -f 가 자기 자신을 잡아 영영 안 끝나는 모양)" <<'CMD'
while pgrep -f "migrate.sh csp (gcp|nhn) --yes" >/dev/null; do sleep 30; done
CMD
chk deny "프로세스가 끝나기를 기다림" <<'CMD'
until ! kill -0 50350 2>/dev/null; do sleep 5; done
CMD
chk deny "출력 파일에 끝 표시가 나오기를 기다림" <<'CMD'
f=/tmp/w/tasks/b38.output; until grep -q '^exit=' "$f"; do sleep 5; done; cat "$f"; echo ===
CMD
chk deny "조건이 둘인 until" <<'CMD'
until [ -s /tmp/w/tasks/b2.output ] && grep -q real /tmp/w/tasks/b2.output; do sleep 15; done; cat /tmp/w/tasks/b2.output
CMD
chk deny "(문법 변형) do 가 다음 줄" <<'CMD'
until curl -sf http://127.0.0.1:8080/health
do
  sleep 2
done
CMD
chk deny "(문법 변형) timeout 없는 bash -c 안" <<'CMD'
bash -c 'until [ -f /tmp/w/done ]; do sleep 1; done'
CMD
chk deny "(문법 변형) timeout 없는 ssh 에 넘긴 셸 heredoc" <<'CMD'
ssh deploy@host.invalid bash <<'EOF'
until systemctl is-active --quiet app; do sleep 3; done
EOF
CMD

chk deny "(문법 변형) timeout 없는 ssh 원격 명령 안" <<'CMD'
ssh -n deploy@host.invalid 'until systemctl is-active --quiet app; do sleep 3; done'
CMD

echo "== 통과시켜야 하는 것"
chk allow "카운터와 break" <<'CMD'
cd /tmp/w/t28; n=0; until [ -e done-fin.txt ]; do n=$((n+1)); [ $n -ge 16 ] && break; sleep 10; done; ls | grep -c fin
CMD
chk allow "조건 안의 카운터" <<'CMD'
F=/tmp/w/tasks/b3.output; until grep -q '^B: ' $F || [ $((i+=1)) -gt 70 ]; do sleep 3; done; sleep 4; cat $F
CMD
chk allow "루프 전체를 timeout bash -c 로 감쌈" <<'CMD'
timeout 175 bash -c 'until [ -s /tmp/w/tasks/bv.output ]; do sleep 10; done'; cat /tmp/w/tasks/bv.output
CMD
chk allow "timeout ssh 안의 카운터 루프" <<'CMD'
timeout 110 ssh -n -o BatchMode=yes deploy@host.invalid 'i=0; until grep -q BUILD_EXIT ~/work/build.log || [ $i -ge 10 ]; do sleep 10; i=$((i+1)); done; tail -2 ~/work/build.log'
CMD
chk allow "파일로 쓰는 heredoc 본문은 실행이 아니다" <<'CMD'
cat > /tmp/w/wait.sh <<'EOF'
#!/usr/bin/env bash
until [ -f "$1" ]; do sleep 1; done
EOF
chmod +x /tmp/w/wait.sh
CMD
chk allow "주석 안의 until" <<'CMD'
# poll until the document paints its first fill, then compare
for f in a b; do echo "$f"; done
CMD
chk allow "명령 옵션 --until" <<'CMD'
timeout 120 ssh -n deploy@host.invalid 'docker logs --since "2026-11-04T11:19:15" --until "2026-11-04T11:19:35" app 2>&1 | head -40'
CMD
chk allow "(문법 변형) 입력을 읽는 while 은 입력이 끝나면 끝난다" <<'CMD'
while read -r h; do timeout 10 ssh -n "$h" uptime; sleep 1; done < hosts.txt
CMD
chk allow "(문법 변형) timeout bash 에 넘긴 heredoc" <<'CMD'
timeout 300 bash <<'EOF'
until [ -f /tmp/w/ready ]; do sleep 2; done
EOF
CMD
chk allow "변수에 담기만 한 문자열은 실행이 아니다" <<'CMD'
CMDLINE='(sleep 15; echo READY > flag) & until [ -f flag ]; do sleep 1; done; cat flag'; printf '%s\n' "$CMDLINE" > /tmp/w/prompt.txt
CMD
chk allow "(문법 변형) echo 로 찍는 문자열" <<'CMD'
echo "예: until [ -f done ]; do sleep 1; done 처럼 쓰지 말 것"
CMD
chk allow "Bash 가 아닌 도구는 안 본다" Monitor <<'CMD'
until grep -q DONE /tmp/w/log; do sleep 5; done
CMD

echo "== 검증과 커밋을 한 호출에: 막아야 하는 것"
chk deny "echo rc 가 실패를 삼키고 커밋" <<'CMD'
cd /home/u/work/app && (go test ./internal/... 2>&1 | tail -5; echo rc=$?) && git add internal/api/x.go && git commit -q -m "fix: 응답 필드" && git log --oneline -1
CMD
chk deny "make 출력을 tail 로 받은 뒤 커밋" <<'CMD'
make test 2>&1 | tail -20 && git commit -am "fix: 빌드"
CMD
chk deny "bash -n 결과와 상관없이 커밋" <<'CMD'
bash -n scripts/run.sh; git add scripts/run.sh && git commit -m "fix: 경로"
CMD
chk deny "&& 로 이어도 출력을 보지 않고 커밋" <<'CMD'
go build ./... && go vet ./... && git -C /home/u/work/app commit -q -m "build: 정리"
CMD
chk deny "timeout 으로 감싼 pytest 뒤 커밋" <<'CMD'
timeout 600 pytest -q tests/ ; git commit -m "test: 보강"
CMD

echo "== 검증과 커밋을 한 호출에: 통과시켜야 하는 것"
chk allow "add 와 commit 만" <<'CMD'
git add a.go b.go && git diff --cached --stat && git commit -q -m "fix: 이름" && git log --oneline -1
CMD
chk allow "커밋 메시지 heredoc 안의 make" <<'CMD'
git commit -F - <<'EOF'
build: make test 를 CI 에 넣는다
EOF
CMD
chk allow "검증만" <<'CMD'
go test ./... 2>&1 | tail -5; echo rc=${pipestatus[1]}
CMD
chk allow "커밋 뒤에 검증 (커밋을 막는 실패가 아니다)" <<'CMD'
git commit -q -m "docs: 문구" && bash shared/scripts/test-lang-guard.sh
CMD
chk allow "echo 로 찍는 문자열 안의 검증과 커밋" <<'CMD'
echo "go test 뒤에 git commit 을 붙이지 말 것"
CMD

echo "== 사용자에게 승인을 묻게 될 rm: 막아야 하는 것 (Claude Code 2.1.358 실측)"
chk deny "이어 쓴 두 변수" <<'CMD'
S=/tmp/w; for f in a b; do rm -f -- "$S/$f"; done
CMD
chk deny "따옴표 없는 두 변수" <<'CMD'
S=/tmp/w; for f in a b; do rm -rf $S/$f; done
CMD
chk deny "변수마다 따옴표" <<'CMD'
S=/tmp/w; for f in a b; do rm -f -- "$S"/"$f"; done
CMD
chk deny "중괄호와 확장자" <<'CMD'
S=/tmp/w; for f in a b; do rm "${S}/${f}.log"; done
CMD
chk deny "둘째 변수에만 :? (첫 변수가 비면 / 부터라 묻는다)" <<'CMD'
S=/tmp/w; for f in a b; do rm -f -- "$S/${f:?}"; done
CMD
chk deny "mktemp 폴더" <<'CMD'
T=$(mktemp -d); f=a; rm -f -- "$T/$f"
CMD
chk deny "while read" <<'CMD'
S=/tmp/w; ls | while IFS= read -r f; do rm -f -- "$S/$f"; done
CMD
chk deny "rmdir" <<'CMD'
S=/tmp/w; for d in a b; do rmdir "$S/$d"; done
CMD
chk deny "bash -c 안의 두 변수" <<'CMD'
bash -c 'S=/tmp/w; for f in a; do rm -f -- "$S/$f"; done'
CMD
chk deny "인자를 명령으로 실행하는 함수, rm 은 밖" <<'CMD'
bash -c 't(){ "$@"; }; t echo hi'; rm -f -- /tmp/w/a
CMD
chk deny "rm 이 앞에 있음" <<'CMD'
rm -f -- /tmp/w/a; timeout 9 bash -lc 't(){ "$@"; }; t echo hi'
CMD
chk deny "큰따옴표로 넘긴 스크립트" <<'CMD'
bash -c "t(){ \"\$@\"; }; t echo hi"; rm /tmp/w/a
CMD
chk deny "\$1 을 명령으로" <<'CMD'
sh -c 't(){ $1 hi; }; t echo'; rm /tmp/w/a
CMD
chk deny "명령 치환 안에서 실행" <<'CMD'
bash -c 't(){ o=$("$@"); echo "$o"; }; t echo hi'; rm /tmp/w/a
CMD
chk deny "실제로 물었던 것: 함수와 eval, 뒤에 rm·rmdir" <<'CMD'
cd /tmp/w/kit; bash -c 'vm(){ shift; printf "%s\n" "$1"; }; eval "$(grep "^ a=\$(vm run" t.sh | sed "s/x\$/)/")"; echo "$a"' ; mkdir -p q && cd q; echo 6 > u.at; rm u.at; cd ..; rmdir q
CMD
chk deny "zsh 문법, rm 없음" <<'CMD'
x=$(ls); for l in ${(f)x}; do echo $l; done
CMD
chk deny "zsh 겹친 확장" <<'CMD'
f=/a/b; echo ${${f:h}:t}
CMD
chk deny "cd 뒤 상대 경로 폴더/*" <<'CMD'
cd /tmp/w; rm -f r/*
CMD
chk deny "변수로 cd 한 뒤 폴더/*" <<'CMD'
D=/tmp/w; cd "${D:?}" && rm -f r/* ; mkdir -p r
CMD

echo "== 사용자에게 승인을 묻게 될 rm: 통과시켜야 하는 것"
chk allow "첫 변수에 :?" <<'CMD'
S=/tmp/w; for f in a b; do rm -f -- "${S:?}/$f"; done
CMD
chk allow "변수 뒤에 글자가 낌" <<'CMD'
S=/tmp/w; for f in a b; do rm -f -- "$S/x-$f"; done
CMD
chk allow "둘 다 글자로 대입" <<'CMD'
S=/tmp/w; f=a; rm -f -- "$S/$f"
CMD
chk allow "변수 하나" <<'CMD'
for f in a b; do rm -f -- "$f"; done; rm -f -- "$S/a"
CMD
chk allow "앞이 절대 경로" <<'CMD'
for f in a b; do rm -f -- "/tmp/$S/$f"; done
CMD
chk allow "cd 뒤 절대 경로/*" <<'CMD'
cd /tmp/w; rm -f /tmp/w/r/*
CMD
chk allow "cd 뒤 접두사가 있는 glob" <<'CMD'
cd /tmp/w && rm -f -- r/run1-*
CMD
chk allow "괄호 안의 cd" <<'CMD'
(cd /tmp/w; rm -f r/*)
CMD
chk allow "rm 뒤의 cd" <<'CMD'
rm -f r/*; cd /tmp/w; ls
CMD
chk allow "zsh 수식자와 배열" <<'CMD'
f=/a/b; echo ${f:h} ${f[1,2]} ${f%%/*}; rm -f -- /tmp/w/a
CMD
chk allow "git rm" <<'CMD'
for f in a b; do git rm "$S/$f"; done
CMD
chk allow "rm 이 아닌 명령의 두 변수" <<'CMD'
for f in a b; do cp "$S/$f" /tmp/w/; done; rm -f -- /tmp/w/a
CMD
chk allow "ssh 로 넘기는 문자열" <<'CMD'
timeout 9 ssh -n h 'for f in a; do rm -f -- "$S/$f"; done'
CMD
chk allow "파일로 써서 실행" <<'CMD'
cat > /tmp/w/t.sh <<'X'
t(){ "$@"; }; t echo hi
X
bash /tmp/w/t.sh; rm -f -- /tmp/w/t.sh
CMD
chk allow "인자를 찍기만 하는 함수" <<'CMD'
bash -c 't(){ echo "$1"; }; t hi'; rm /tmp/w/a
CMD
chk allow "rm 이 없음" <<'CMD'
bash -c 't(){ "$@"; }; t echo hi'
CMD
chk allow "rm 이 스크립트 안에만 (사용자가 보고 정한다)" <<'CMD'
bash -c 't(){ "$@"; }; t echo hi; rm -f a'
CMD
chk allow "bash -c 없이 함수" <<'CMD'
t(){ "$@"; }; t echo hi; rm /tmp/w/a
CMD
chk allow "파이썬 heredoc 안의 글자" <<'CMD'
python3 - <<'PY'
print('rm -f "$S/$f" ${(f)x}')
PY
CMD
chk allow "작은따옴표 안의 zsh 문법" <<'CMD'
grep -n '${(f)x}' CLAUDE.md
CMD
chk allow "echo 로 찍는 rm" <<'CMD'
echo "rm -f $S/$f"
CMD

echo "== 임시 폴더가 아니거나 어디인지 모르면 사용자에게 묻게 둔다"
chk allow "작업 폴더의 결과물" <<'CMD'
S=/home/u/project/results; for f in a b; do rm -rf "$S/$f"; done
CMD
chk allow "작업 폴더에서 폴더/*" <<'CMD'
cd /home/u/project; rm -rf results/*
CMD
chk allow "어디인지 모르는 변수" <<'CMD'
for f in a b; do rm -f -- "$OUT/$f"; done
CMD
chk allow "함수 인자로 받은 폴더" <<'CMD'
c(){ for f in a b; do rm -rf "$1/$f"; done; }; c /tmp/w
CMD
chk allow "HOME 아래" <<'CMD'
for f in a b; do rm -f -- "$HOME/$f"; done
CMD
chk allow "임시 파일과 작업 파일을 같이" <<'CMD'
S=/tmp/w; for f in a b; do rm -f -- "$S/$f"; done; rm -f /home/u/project/out.csv
CMD
chk allow "임시 폴더에서 ../ 로 나감" <<'CMD'
S=/tmp/w/../../home/u; for f in a b; do rm -rf "$S/$f"; done
CMD
chk allow "도는 이름에 .. 이 있음" <<'CMD'
S=/tmp/w; for f in a ../../home; do rm -rf "$S/$f"; done
CMD
chk allow "/tmp 바로 아래를 훑음" <<'CMD'
S=/tmp; for f in $(ls /tmp); do rm -rf "$S/$f"; done
CMD
chk allow "변수를 두 번 다르게 대입" <<'CMD'
S=/tmp/w; S=/home/u/p; for f in a b; do rm -rf "$S/$f"; done
CMD
chk allow "인자를 실행하는 함수 뒤에 작업 파일을 지움" <<'CMD'
bash -c 't(){ "$@"; }; t make'; rm -rf /home/u/project/dist
CMD
chk allow "인자를 실행하는 함수 뒤에 상대 경로, 폴더를 모름" <<'CMD'
bash -c 't(){ "$@"; }; t make'; rm -rf dist
CMD
chk allow "zsh 문법과 작업 파일 지움" <<'CMD'
for l in ${(f)x}; do echo $l; done; rm -rf /home/u/project/dist
CMD
chk deny "임시 폴더 안에서 cd 와 상대 경로" <<'CMD'
cd /tmp/w && bash -c 't(){ "$@"; }; t echo hi'; rm -f -- u.out 2>/dev/null; cd ..; rmdir w2
CMD
chk deny "다른 변수로 만든 임시 경로" <<'CMD'
B=/tmp/w; S=$B/run1; for f in a b; do rm -f -- "$S/$f"; done
CMD

echo "== 깨진 입력"
out=$(printf 'not json' | "$PY" "$G"); rc=$?
if [ "$rc" -eq 0 ] && [ -z "$out" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "  실패  깨진 입력은 아무것도 안 내고 0 으로 끝나야 한다 (rc=$rc)"; fi

echo "통과 $PASS, 실패 $FAIL"
[ "$FAIL" -eq 0 ]

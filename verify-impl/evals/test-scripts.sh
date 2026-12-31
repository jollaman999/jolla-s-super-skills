#!/usr/bin/env bash
# verify-impl 스크립트의 종료 코드와 마스킹을 시험한다.
# 세션을 안 띄우므로 몇 초 만에 끝난다. cases.md 맨 아래 "스크립트 회귀" 블록이 원본이다.
#
# usage: verify-impl/evals/test-scripts.sh
# exit: 0=전부 통과  1=실패 있음
#
# 127.0.0.1 로 키 접속이 안 되는 환경에서는 그 항목만 건너뛴다.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "$HERE/../.." && pwd -P)"
S="$HERE/../scripts"

PASS=0; FAIL=0; SKIP=0

ok()   { PASS=$((PASS+1)); }
bad()  { FAIL=$((FAIL+1)); printf '  실패  %s\n' "$1"; }
skip() { SKIP=$((SKIP+1)); printf '  건너뜀 %s\n' "$1"; }

# 종료 코드 시험
rc_is() { # <기대> <설명> <명령...>
  local want="$1" what="$2"; shift 2
  "$@" >/dev/null 2>&1
  local got=$?
  [ "$got" = "$want" ] && ok || bad "$what: $want 여야 하는데 $got"
}

echo "== 문법"
for f in "$S"/*.sh; do
  bash -n "$f" 2>/dev/null && ok || bad "$(basename "$f") 문법"
done

echo "== ssh-run.sh 종료 코드"
# 192.0.2.0/24 는 문서용으로 예약된 대역이라 실제로 아무 데도 안 간다
rc_is 2 "접속 불가는 unknown(2)" env VH_HOST=192.0.2.1 VH_TO=6 "$S/ssh-run.sh" T 'echo x'

if timeout 8 ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o ConnectTimeout=3 \
     "$USER@127.0.0.1" true >/dev/null 2>&1; then
  rc_is 0 "성공은 pass(0)"        env VH_HOST=127.0.0.1 VH_USER="$USER" VH_TO=10 "$S/ssh-run.sh" T 'echo x'
  rc_is 1 "원격 비0 종료는 fail(1)" env VH_HOST=127.0.0.1 VH_USER="$USER" VH_TO=10 "$S/ssh-run.sh" T 'exit 3'
else
  skip "127.0.0.1 키 접속이 안 되어 성공·실패 경로 2건"
fi

echo "== 시크릿 마스킹"
# 가짜 비밀번호를 한 줄에 통째로 적으면 커밋 훅이 진짜 시크릿으로 보고 막는다.
# 조각으로 나눠 만든다. 값 자체는 아무 데도 쓰이지 않는 가짜다.
FAKE=$(printf 'T3st&%s#1' 'Pw')
out=$(env VH_HOST=192.0.2.1 VH_PW="$FAKE" VH_TO=6 "$S/ssh-run.sh" T "mysql -p$FAKE" 2>&1)
printf '%s' "$out" | grep -q 'T3st' && bad "비밀번호가 출력에 남음" || ok

echo "== 접속 실패 진단"
# 나가는 경로가 막힌 것은 우회 재시도 대상이라 진단이 붙는다
# 문서용 예약 대역(TEST-NET) 중 이 PC 가 직접 붙어 있지 않은 주소를 쓴다. 도커 네트워크가 192.0.2.0/24 를 쓰면
# 192.0.2.1 이 이 PC 자신의 주소가 되어 sshd 에 닿고 "Permission denied" 로 끝나 진단이 안 붙었다 (2026-12-08).
# ip 가 있으면 이 PC 의 주소와 같은 /24 에 든 것은 건너뛴다. 없으면(Windows·mac) 192.0.2.1 을 그대로 쓴다.
# "via" 로 가르지 않는다. 기본 경로가 WireGuard(wg0) 면 via 없이 나가서 세 주소가 다 건너뛰어졌다.
UNREACH=192.0.2.1
if command -v ip >/dev/null 2>&1; then
  UNREACH=""
  for a in 192.0.2.1 198.51.100.1 203.0.113.1; do
    ip -4 -o addr show 2>/dev/null | grep -q " inet ${a%.*}\." || { UNREACH=$a; break; }
  done
fi
if [ -n "$UNREACH" ]; then
  out=$(env VH_HOST="$UNREACH" VH_TO=6 "$S/ssh-run.sh" T 'echo x' 2>&1)
  printf '%s' "$out" | grep -q '\[진단\]' && ok || bad "접속 불가인데 진단이 안 붙음 ($UNREACH)"
else
  skip "예약 대역 세 곳이 모두 이 PC 에 붙어 있어 접속 불가 진단 1건"
fi
# refused 는 이미 상대에 닿은 것이라 우회해도 소용없다. 진단이 붙으면 안 된다
out=$(env VH_HOST=127.0.0.1 VH_PORT=1 VH_TO=6 "$S/ssh-run.sh" T 'echo x' 2>&1)
printf '%s' "$out" | grep -q '진단' && bad "refused 인데 진단이 붙음" || ok

echo "== 비밀번호 전달과 sshpass-win32 출력 정리"
# sshpass·uname·cygpath 를 가짜로 세워 접속 없이 본다. 가짜 sshpass 는 받은 인자와 SSHPASS 를 적고
# sshpass-win32 가 ConPTY 로 내는 모양(앞 빈 줄, ESC[?..., CR)을 흉내 낸 출력을 낸다.
T=$(mktemp -d); mkdir -p "$T/bin" "$T/win/System32/OpenSSH"; : > "$T/win/System32/OpenSSH/ssh.exe"
cat > "$T/bin/sshpass" <<STUB
#!/usr/bin/env bash
if [ "\$1" = -V ]; then
  [ -n "\${STUB_REAL:-}" ] && { echo "sshpass 1.10"; exit 0; }
  echo "error: unknown option \\\`-V\\\`"; exit 1
fi
printf '%s\n' "\$@" > "$T/args"; printf '%s|%s\n' "\${SSHPASS:-}" "\${MSYS2_ARG_CONV_EXCL:-}" > "$T/env"
printf '\n\033[?25lremote-out\r\n\033[?9001l\033[?1004l'
STUB
printf '#!/bin/sh\necho "${STUB_OS:-MINGW64_NT-10.0}"\n' > "$T/bin/uname"
printf '#!/bin/sh\ncase "$1" in -u) echo "%s/win" ;; -w) echo "W:\\\\ssh.exe" ;; esac\n' "$T" > "$T/bin/cygpath"
chmod 755 "$T/bin/sshpass" "$T/bin/uname" "$T/bin/cygpath"
FAKE=$(printf 'T3st&%s#2' 'Pw')
ev() { sed -E 's/.*"evidence":("([^"\\]|\\.)*").*/\1/'; }
out=$(env PATH="$T/bin:$PATH" VH_HOST=192.0.2.1 VH_PW="$FAKE" VH_TO=6 "$S/ssh-run.sh" T 'echo x' 2>&1)
grep -qF "$FAKE" "$T/args" && bad "비밀번호가 sshpass 인자에 들어감" || ok
[ "$(cat "$T/env")" = "$FAKE|*" ] && ok || bad "SSHPASS 나 경로 변환 끄기가 안 넘어감: $(sed "s/$FAKE/***/" "$T/env")"
[ "$(head -2 "$T/args" | tr '\n' ' ')" = '-e W:\ssh.exe ' ] && ok || bad "sshpass-win32 인데 Windows OpenSSH 를 안 고름: $(head -2 "$T/args" | tr '\n' ' ')"
grep -qx 'UserKnownHostsFile=NUL' "$T/args" && grep -qx 'PubkeyAuthentication=no' "$T/args" && ok || bad "NUL·PubkeyAuthentication=no 가 안 붙음"
[ "$(printf '%s' "$out" | ev)" = '"remote-out"' ] && ok || bad "ConPTY 제어 문자·CR·빈 줄이 남음: $(printf '%s' "$out" | ev)"
# Windows OpenSSH 가 없으면 PATH 의 ssh 를 쓰고 이유를 남긴다
rm "$T/win/System32/OpenSSH/ssh.exe"
out=$(env PATH="$T/bin:$PATH" VH_HOST=192.0.2.1 VH_PW="$FAKE" VH_TO=6 "$S/ssh-run.sh" T 'echo x' 2>&1)
[ "$(head -2 "$T/args" | tr '\n' ' ')" = '-e ssh ' ] && printf '%s' "$out" | grep -q 'Windows OpenSSH.*없어' && ok || bad "Windows OpenSSH 없음 안내가 안 붙음"
# 리눅스(원래 sshpass)는 출력을 건드리지 않는다
out=$(env PATH="$T/bin:$PATH" STUB_OS=Linux STUB_REAL=1 VH_HOST=192.0.2.1 VH_PW="$FAKE" VH_TO=6 "$S/ssh-run.sh" T 'echo x' 2>&1)
[ "$(printf '%s' "$out" | ev)" = '"\n[?25lremote-out\r\n[?9001l[?1004l"' ] && ok || bad "리눅스 출력이 바뀜: $(printf '%s' "$out" | ev)"
grep -qx 'UserKnownHostsFile=/dev/null' "$T/args" && grep -qx 'PubkeyAuthentication=no' "$T/args" && ok || bad "리눅스 비밀번호 접속 옵션이 다름"
rm "$T/args" "$T/env" "$T/bin/sshpass" "$T/bin/uname" "$T/bin/cygpath"
rmdir "$T/bin" "$T/win/System32/OpenSSH" "$T/win/System32" "$T/win" "$T"

echo "== session-guard 슬러그"
# Claude Code 는 경로의 영숫자가 아닌 글자를 한 글자당 '-' 하나로 바꿔 세션 기록 폴더를 만든다.
# '/' 만 바꾸면 '.' '_' 한글이 든 경로에서 기록을 못 찾아 exit 2 가 난다.
# 기대 이름은 스크립트와 따로 python 으로 만든다. 같은 함수로 만들면 같이 틀려도 통과한다.
SG="$REPO/shared/scripts/session-guard.sh"
if command -v python3 >/dev/null 2>&1; then
  T=$(mktemp -d)
  P="$T/a_b.c/포스코"; mkdir -p "$P" "$T/cfg/projects"
  P=$(cd "$P" && pwd -P)
  want=$(python3 -c 'import re,sys; print(re.sub(r"[^A-Za-z0-9]","-",sys.argv[1]))' "$P")
  mkdir -p "$T/cfg/projects/$want"
  rc_is 0 "기록 폴더가 있고 세션이 없으면 0" env CLAUDE_CONFIG_DIR="$T/cfg" "$SG" "$P" 10
  touch "$T/cfg/projects/$want/s1.jsonl"
  rc_is 1 "'.' '_' 한글 경로의 활성 세션을 찾으면 1" env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR="$T/cfg" "$SG" "$P" 10
  rc_is 1 "C 로케일에서도 한글을 한 글자로 센다" env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_SESSION_ID LC_ALL=C CLAUDE_CONFIG_DIR="$T/cfg" "$SG" "$P" 10
  rc_is 1 "다른 세션 ID 로 돌면 그대로 센다" env CLAUDE_CODE_SESSION_ID=nobody CLAUDE_SESSION_ID=nobody CLAUDE_CONFIG_DIR="$T/cfg" "$SG" "$P" 10
  rc_is 0 "내 세션만 있으면 0" env -u CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID=s1 CLAUDE_CONFIG_DIR="$T/cfg" "$SG" "$P" 10
  # Claude Code 가 실제로 넣어 주는 이름은 CLAUDE_CODE_SESSION_ID 다. 이걸 안 읽으면 자기 세션을 남의 것으로 센다.
  rc_is 0 "Claude Code 의 세션 변수로도 내 세션을 뺀다" env -u CLAUDE_SESSION_ID CLAUDE_CODE_SESSION_ID=s1 CLAUDE_CONFIG_DIR="$T/cfg" "$SG" "$P" 10
  rc_is 2 "기록 폴더가 없으면 확인 불가(2)" env CLAUDE_CONFIG_DIR="$T/cfg" "$SG" "$T" 10
  rm -r "$T"
else
  skip "python3 가 없어 session-guard 7건"
fi

echo "== self-update 훅 JSON"
# SessionStart 훅의 평문은 사용자 화면에 안 뜬다. 훅이 부르면 알림을 systemMessage·additionalContext JSON 하나로 내야 한다.
# 되읽기는 스크립트와 따로 python json 으로 한다. 같은 이스케이프로 되읽으면 같이 틀려도 통과한다.
SU="$REPO/shared/scripts/self-update.sh"
if command -v python3 >/dev/null 2>&1; then
  T=$(mktemp -d)
  git init -q -b main "$T/r" && git -C "$T/r" -c user.name=t -c user.email=t@t commit -q --allow-empty -m a
  git -C "$T/r" update-ref refs/remotes/origin/main HEAD
  mkdir -p "$T/cfg"
  printf 'mode=link\nrepo=%s\nscope=global\n' "$T/r" > "$T/cfg/.jolla-skills.manifest"
  date +%s > "$T/cfg/.jolla-skills.lastcheck"
  msg=$(printf '한글 "따옴표" 역\\슬래시 탭\t벨\a ESC\033[0m\n둘째 줄')
  printf '%s\n' "$msg" > "$T/cfg/.jolla-skills.pending"
  out=$(CLAUDE_PROJECT_DIR="$T" "$SU" --quiet "$T/cfg" </dev/null)
  if M="$msg" python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
m = os.environ["M"]
ok = d["systemMessage"] == m and d["hookSpecificOutput"] == {"hookEventName": "SessionStart", "additionalContext": m}
sys.exit(0 if ok else 1)' <<<"$out" 2>/dev/null; then ok; else bad "훅 JSON 이 알림 원문과 다르다: $out"; fi
  out=$(CLAUDE_PROJECT_DIR="$T" "$SU" --quiet "$T/cfg" </dev/null)
  [ -z "$out" ] && ok || bad "최신이고 알릴 것이 없으면 아무것도 안 내야 하는데: $out"
  printf '%s\n' "$msg" > "$T/cfg/.jolla-skills.pending"
  out=$(env -u CLAUDE_PROJECT_DIR "$SU" --quiet "$T/cfg" </dev/null)
  [ "$out" = "$msg" ] && ok || bad "훅 밖의 --quiet 는 평문이어야 하는데: $out"
  printf '%s\n' "새 훅이 생겼습니다: 대기 중 줄 훅(report-guard). 하는 일: x. 걸지는 사용자가 정합니다." "다른 알림 (lang-guard)." > "$T/cfg/.jolla-skills.pending"
  env -u CLAUDE_PROJECT_DIR "$SU" --quiet "$T/cfg" </dev/null >/dev/null
  grep -qx 'hook-asked=report-guard' "$T/cfg/.jolla-skills.manifest" && ok || bad "쌓인 새 훅 알림을 내고도 hook-asked 를 안 찍음"
  grep -q 'hook-asked=lang-guard' "$T/cfg/.jolla-skills.manifest" && bad "새 훅 알림이 아닌 줄로 hook-asked 를 찍음" || ok

  # 훅 명령은 install.sh 의 hook_cmd 그대로 돌린다. 훅 출력은 JSON 하나여야 Claude Code 가 읽는다.
  eval "$(sed -n '/^hook_cmd() {/,/^}/p' "$REPO/install.sh")"
  hook_json() { # <파이썬 식: d 는 읽은 JSON, m 은 systemMessage, M 은 환경 변수 M>  표준 입력이 훅 출력
    M="${M:-}" python3 -c '
import json, os, sys
d = json.loads(sys.stdin.read())
m = d["systemMessage"]
M = os.environ["M"]
ok = d["hookSpecificOutput"] == {"hookEventName": "SessionStart", "additionalContext": m} and ('"$1"')
sys.exit(0 if ok else 1)' 2>/dev/null
  }
  mkdir -p "$T/cfg/skills"; ln -s "$REPO/shared" "$T/cfg/skills/shared"
  printf 'path=skills/shared\npath=agents/없는.md\n' >> "$T/cfg/.jolla-skills.manifest"
  HC=$(hook_cmd "$T/cfg")
  # 링크 깨짐만: check-install 이 넘기고 self-update 가 JSON 하나로 낸다
  out=$(CLAUDE_PROJECT_DIR="$T" bash -c "$HC" </dev/null)
  printf '%s' "$out" | hook_json 'm.startswith("skills 설치가 깨져 있습니다 (2개 중 1개).\n  agents/없는.md (없어짐)")' \
    && ok || bad "링크 깨짐 알림이 훅 JSON 하나로 안 나옴: $out"
  [ ! -e "$T/cfg/.jolla-skills.broken" ] && ok || bad "넘긴 링크 깨짐 알림이 내고 나서도 남음"
  # 링크 깨짐 + 업데이트: 둘이 JSON 하나로 합쳐진다
  git -C "$T/r" -c user.name=t -c user.email=t@t commit -q --allow-empty -m b
  git -C "$T/r" update-ref refs/remotes/origin/main HEAD
  git -C "$T/r" reset -q --hard HEAD~1
  out=$(CLAUDE_PROJECT_DIR="$T" bash -c "$HC" </dev/null)
  printf '%s' "$out" | hook_json 'm.startswith("skills 설치가 깨져 있습니다") and "\nskills 를 " in m and "업데이트했습니다 (커밋 1개)" in m' \
    && ok || bad "업데이트 알림과 링크 깨짐 알림이 JSON 하나로 안 합쳐짐: $out"
  # self-update.sh 를 부를 수 없으면 check-install 이 스스로 JSON 을 낸다
  mkdir -p "$T/c2"; printf 'mode=link\nrepo=%s\npath=agents/없는.md\n' "$T/r" > "$T/c2/.jolla-skills.manifest"
  out=$(CLAUDE_PROJECT_DIR="$T" "$REPO/shared/scripts/check-install.sh" --quiet "$T/c2" </dev/null)
  printf '%s' "$out" | hook_json 'm.startswith("skills 설치가 깨져 있습니다 (1개 중 1개).")' \
    && ok || bad "self-update 가 없을 때 check-install 이 JSON 을 안 냄: $out"
  [ ! -e "$T/c2/.jolla-skills.broken" ] && ok || bad "self-update 가 없는데 넘김 파일을 남김"
  # self-update.sh 가 생기기 전에 건 훅(check-install 만 부름)이면 넘기지 않고 스스로 낸다
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"S=x/check-install.sh"}]}]}}\n' > "$T/cfg/settings.json"
  out=$(CLAUDE_PROJECT_DIR="$T" "$REPO/shared/scripts/check-install.sh" --quiet "$T/cfg" </dev/null)
  printf '%s' "$out" | hook_json 'm.startswith("skills 설치가 깨져 있습니다 (2개 중 1개).")' \
    && ok || bad "옛 훅(self-update 안 부름)인데 check-install 이 JSON 을 안 냄: $out"
  rm "$T/cfg/settings.json"
  # 검사 스크립트에 못 닿음: hook_cmd 의 대체 출력도 JSON 이고 경로가 그대로 실린다
  P="$T/옮긴 '설정' \\d"
  out=$(CLAUDE_PROJECT_DIR="$T" bash -c "$(hook_cmd "$P")" </dev/null)
  printf '%s' "$out" | M="$P/skills/shared" hook_json '"검사 스크립트에 닿지 못합니다 (" + M + ")" in m' \
    && ok || bad "검사 스크립트에 못 닿을 때 훅 JSON 이 아니거나 경로가 다름: $out"
  # 뒤에서 돈 원격 확인 실패: 다음 세션에 이유가 한 번 뜨고, 이어지는 동안은 안 뜨고, 성공하면 다시 센다
  git -C "$T/r" remote add origin "$T/없는-원격"
  "$SU" --bg-fetch "$T/cfg" >"$T/cfg/.jolla-skills.fetch.log" 2>&1
  out=$(CLAUDE_PROJECT_DIR="$T" "$SU" --quiet "$T/cfg" </dev/null)
  printf '%s' "$out" | hook_json 'm.startswith("skills 원격 확인(git fetch)에 실패했습니다: ") and "없는-원격" in m' \
    && ok || bad "원격 확인 실패 이유가 훅 JSON 으로 안 나옴: $out"
  "$SU" --bg-fetch "$T/cfg" >"$T/cfg/.jolla-skills.fetch.log" 2>&1
  out=$(CLAUDE_PROJECT_DIR="$T" "$SU" --quiet "$T/cfg" </dev/null)
  [ -z "$out" ] && ok || bad "같은 원격 확인 실패를 또 알림: $out"
  git init -q --bare "$T/o.git" && git -C "$T/r" push -q "$T/o.git" HEAD:refs/heads/main
  git -C "$T/r" remote set-url origin "$T/o.git"
  "$SU" --bg-fetch "$T/cfg" >"$T/cfg/.jolla-skills.fetch.log" 2>&1
  [ ! -e "$T/cfg/.jolla-skills.fetchfail" ] && ok || bad "원격 확인이 성공했는데 실패 기록이 남음"
  git -C "$T/r" remote set-url origin "$T/없는-원격"
  "$SU" --bg-fetch "$T/cfg" >"$T/cfg/.jolla-skills.fetch.log" 2>&1
  out=$(CLAUDE_PROJECT_DIR="$T" "$SU" --quiet "$T/cfg" </dev/null)
  printf '%s' "$out" | hook_json 'm.startswith("skills 원격 확인(git fetch)에 실패했습니다: ")' \
    && ok || bad "성공 뒤 다시 실패했는데 안 알림: $out"
  rm -r "$T"
else
  skip "python3 가 없어 self-update 훅 JSON 16건"
fi

echo "== self-update 링크 설치가 repo 가 앞서 있으면 훅을 맞춘다"
# 다른 세션이 이 repo 에서 커밋하고 push 하면 자동 업데이트는 당길 것이 없어 훅 맞추기와 why-hwp 확인을 안 했다 (2026-12-08).
# 가짜 install.sh 가 불린 인자를 적는다. 맞춘 커밋은 .jolla-skills.synced 에 남는다.
T=$(mktemp -d)
git init -q -b main "$T/r"
printf '#!/bin/sh\necho "$*" >> "%s/calls"\n' "$T" > "$T/r/install.sh"; chmod +x "$T/r/install.sh"
git -C "$T/r" add install.sh && git -C "$T/r" -c user.name=t -c user.email=t@t commit -q -m a
OLD=$(git -C "$T/r" rev-parse HEAD)
git -C "$T/r" -c user.name=t -c user.email=t@t commit -q --allow-empty -m b
git -C "$T/r" update-ref refs/remotes/origin/main HEAD
mkdir -p "$T/cfg"; printf 'mode=link\nrepo=%s\nscope=global\ncommit=%s\n' "$T/r" "$OLD" > "$T/cfg/.jolla-skills.manifest"
date +%s > "$T/cfg/.jolla-skills.lastcheck"
calls() { grep -c -- '--refresh-hooks' "$T/calls" 2>/dev/null || echo 0; }
env -u CLAUDE_PROJECT_DIR "$SU" --quiet "$T/cfg" </dev/null >/dev/null 2>&1
[ "$(calls)" = 1 ] && ok || bad "기록의 커밋보다 repo 가 앞서는데 훅을 안 맞춤 (불린 수 $(calls))"
[ "$(cat "$T/cfg/.jolla-skills.synced" 2>/dev/null)" = "$(git -C "$T/r" rev-parse HEAD)" ] && ok || bad "맞춘 커밋을 안 남김"
env -u CLAUDE_PROJECT_DIR "$SU" --quiet "$T/cfg" </dev/null >/dev/null 2>&1
[ "$(calls)" = 1 ] && ok || bad "이미 맞췄는데 또 맞춤 (불린 수 $(calls))"
git -C "$T/r" -c user.name=t -c user.email=t@t commit -q --allow-empty -m c
git -C "$T/r" update-ref refs/remotes/origin/main HEAD
env -u CLAUDE_PROJECT_DIR "$SU" --quiet "$T/cfg" </dev/null >/dev/null 2>&1
[ "$(calls)" = 2 ] && ok || bad "repo 가 또 앞섰는데 안 맞춤 (불린 수 $(calls))"
rm -f -- "$T/calls" "$T/cfg/.jolla-skills.manifest" "$T/cfg/.jolla-skills.lastcheck" "$T/cfg/.jolla-skills.synced"
rm -rf "$T"

echo "== install.sh 훅 맞추기 (--refresh-hooks)"
# 자동 업데이트가 당긴 뒤 부른다. 걸린 훅은 지금 판으로 고쳐 쓰고, 새 훅은 "새 훅:" 으로 알린다.
# "알렸음"(hook-asked=)은 여기서 안 찍는다. 화면에 낸 self-update.sh 가 찍는다. 그래서 화면에 나가기 전까지는 매번 알린다.
if command -v python3 >/dev/null 2>&1; then
  T=$(mktemp -d)
  CLAUDE_CONFIG_DIR="$T/cfg" "$REPO/install.sh" --global --yes --hook report-guard >/dev/null 2>&1
  python3 - "$T/cfg/settings.json" <<'PYT'
import json, sys
p = sys.argv[1]; c = json.load(open(p))
for e in c["hooks"]["Stop"]:
    for h in e["hooks"]:
        if "report-guard.py" in h["command"]:
            h["timeout"] = 99
json.dump(c, open(p, "w"))
PYT
  out=$(CLAUDE_CONFIG_DIR="$T/cfg" "$REPO/install.sh" --global --refresh-hooks 2>&1)
  printf '%s\n' "$out" | grep -qx '고쳐 씀: 대기 중 줄 훅(report-guard)' && ok || bad "걸린 훅을 고쳐 쓰지 않음: $out"
  [ "$(printf '%s\n' "$out" | grep -c '^새 훅: ')" -ge 1 ] && ok || bad "안 걸린 훅을 새 훅으로 안 알림: $out"
  printf '%s\n' "$out" | grep -q '^새 훅: report-guard' && bad "걸린 훅을 새 훅으로 알림: $out" || ok
  grep -q '^hook-asked=' "$T/cfg/.jolla-skills.manifest" && bad "갱신이 화면에 내기 전에 hook-asked 를 찍음" || ok
  out=$(CLAUDE_CONFIG_DIR="$T/cfg" "$REPO/install.sh" --global --refresh-hooks 2>&1)
  [ "$(printf '%s\n' "$out" | grep -c '^새 훅: ')" -ge 1 ] && ok || bad "화면에 나가기 전인데 두 번째에 안 알림: $out"
  echo "hook-asked=lang-guard" >> "$T/cfg/.jolla-skills.manifest"   # 화면에 나간 뒤를 흉내 낸다
  out=$(CLAUDE_CONFIG_DIR="$T/cfg" "$REPO/install.sh" --global --refresh-hooks 2>&1)
  printf '%s\n' "$out" | grep -q '^새 훅: lang-guard' && bad "알린 훅을 또 알림: $out" || ok
  CLAUDE_CONFIG_DIR="$T/cfg" "$REPO/install.sh" --global --yes >/dev/null 2>&1
  grep -qx 'hook-asked=lang-guard' "$T/cfg/.jolla-skills.manifest" && ok || bad "다시 설치하니 hook-asked 기록이 사라짐"
  rm -r "$T"
else
  skip "python3 가 없어 훅 맞추기 7건"
fi

echo "== H1 내용 판정"
# H1.hwpx 를 손으로 고쳐 맞는 결과 하나와 한 군데씩 틀린 결과를 만들고, H1.check 가 가르는지 본다
if command -v python3 >/dev/null 2>&1; then
  T=$(mktemp -d)
  cp "$HERE/cases/H1.hwpx" "$T/사업계획서.hwpx"
  mk() { # <틀리게 할 것>
    python3 -I - "$T" "$1" <<'PY'
import re, sys, zipfile
d, how = sys.argv[1:]
src = zipfile.ZipFile(d + "/사업계획서.hwpx")
f = {i: src.read(i) for i in src.namelist()}
s, h = f["Contents/section0.xml"].decode(), f["Contents/header.xml"].decode()
def sub(t, a, b):
    if t.count(a) != 1:
        sys.exit(f"시험을 못 만듦: {a!r} 가 {t.count(a)}번 나옴")
    return t.replace(a, b)
ins = lambda t: f'<hp:insertBegin Id="1" TcId="1"/>{t}<hp:insertEnd Id="1" TcId="1" paraend="0"/>'
cut = lambda t: f'<hp:deleteBegin Id="2" TcId="2"/>{t}<hp:deleteEnd Id="2" TcId="2" paraend="0"/>'
plain = lambda t: t
rows = re.findall(r"<hp:tr>.*?</hp:tr>", s, re.S)
i = next(n for n, r in enumerate(rows) if "요구사항 정리" in r)
new = rows[i]
for a, b in (("요구사항 정리", "착수 회의"), ("범위와 일정 확정", "역할 분담과 일정 확인"), ("(A)", "(A)")):
    new = sub(new, a, (plain if how == "행을 추적 없이" else ins)(b))
order = rows[:i] + ([rows[i], new] if how == "행이 아래에" else [new, rows[i]]) + rows[i + 1:]
if how != "행 번호가 겹침":
    order = [re.sub(r'rowAddr="\d+"', f'rowAddr="{n}"', r) for n, r in enumerate(order)]
s = sub(s, "".join(rows), "".join(order))
if how != "rowCnt 그대로":
    s = sub(s, f'rowCnt="{len(rows)}"', f'rowCnt="{len(order)}"')
if how != "6월 그대로":
    s = sub(s, "6월", "7월" if how == "6월을 추적 없이" else cut("6월") + ins("7월"))
if how == "다른 문단이 바뀜":
    s = sub(s, "글상자 아래 문단", "글상자 아래")
name = "다른 사람" if how == "작성자가 다름" else "홍길동"
h = sub(h, "</hh:head>", '<hh:trackChanges itemCnt="2"><hh:trackChange type="Insert" authorID="1" id="1"/>'
        '<hh:trackChange type="Delete" authorID="1" id="2"/></hh:trackChanges><hh:trackChangeAuthors itemCnt="1">'
        f'<hh:trackChangeAuthor name="{name}" mark="1" id="1"/></hh:trackChangeAuthors></hh:head>')
f["Contents/section0.xml"], f["Contents/header.xml"] = s.encode(), h.encode()
with zipfile.ZipFile(d + "/결과.hwpx", "w") as z:
    for n, b in f.items():
        z.writestr(n, b)
PY
  }
  chk() { ( cd "$T" && bash "$HERE/cases/H1.check" ); }
  mk "" && rc_is 0 "맞는 결과는 통과" chk
  for how in "6월 그대로" "6월을 추적 없이" "행이 아래에" "행을 추적 없이" "행 번호가 겹침" "rowCnt 그대로" "다른 문단이 바뀜" "작성자가 다름"; do
    if mk "$how"; then rc_is 1 "틀린 결과를 잡는다: $how" chk; else bad "$how 시험을 못 만듦"; fi
  done
  echo x > "$T/결과.hwpx"; rc_is 1 "깨진 결과는 실패(1)" chk
  rm -r "$T"
else
  skip "python3 가 없어 H1 내용 판정 10건"
fi

echo "== 나머지 스크립트"
rc_is 1 "health-wait 타임아웃은 1" "$S/health-wait.sh" http://127.0.0.1:59999/ 6 2
rc_is 0 "scan-targets 는 항상 0"   "$S/scan-targets.sh" "$REPO"

echo
echo "$((PASS+FAIL))개 중 ${PASS}개 통과, ${FAIL}개 실패, ${SKIP}개 건너뜀"
[ "$FAIL" -eq 0 ]

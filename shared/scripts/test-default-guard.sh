#!/usr/bin/env bash
# default-guard.py 의 판정을 시험한다. 훅 입력 JSON 을 stdin 으로 넣고 묻는지(permissionDecision=ask) 보기만 한다.
# 커밋 문 판정은 임시 git repo 를 만들어 본다. 세션을 안 띄우므로 몇 초 안에 끝난다.
# 실제 세션에서 묻고 되돌리는지는 eval D21 (훅 = default-guard) 이 본다.
#
# usage: shared/scripts/test-default-guard.sh
#   DG=<경로> 를 주면 그 판정기를 시험한다. 판정을 일부러 망가뜨린 사본으로 이 시험이 실패를 잡는지 볼 때 쓴다.
# exit: 0=전부 통과  1=실패 있음  2=python 이나 git 이 없음
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
HOOK="${DG:-$HERE/default-guard.py}"
PY=""
for _c in python3 python py; do
  command -v "$_c" >/dev/null 2>&1 && "$_c" -c 'import sys' >/dev/null 2>&1 && { PY="$_c"; break; }
done
[ -n "$PY" ] || { echo "python 이 없습니다"; exit 2; }
command -v git >/dev/null 2>&1 || { echo "git 이 없습니다"; exit 2; }

PASS=0; FAIL=0
# 요청 대조의 모델 판정은 진짜 claude 대신 가짜를 부른다. 시험이 토큰을 쓰지 않고 판마다 같게 끝난다.
# FAKE_JUDGE 에 든 답(기본 아니오)을 내고, 불릴 때마다 FAKE_LOG 에 한 줄 적는다
FAKEBIN=$(mktemp -d)
export FAKE_LOG="${FAKEBIN:?}/calls.log"
printf '#!/bin/sh\ncat > "${FAKE_IN:-/dev/null}"\n[ -z "${FAKE_ARGS:-}" ] || echo "$*" > "$FAKE_ARGS"\necho call >> "$FAKE_LOG"\nsleep "${FAKE_SLEEP:-0}"\necho "${FAKE_JUDGE:-아니오}"\n' > "$FAKEBIN/claude"
chmod +x "$FAKEBIN/claude"
export PATH="$FAKEBIN:$PATH"
calls() { [ -f "$FAKE_LOG" ] && wc -l < "$FAKE_LOG" | tr -d ' ' || echo 0; }
edit() { # <파일 경로> <old> <new>
  "$PY" -c 'import json,sys; print(json.dumps({"tool_name":"Edit","tool_input":{"file_path":sys.argv[1],"old_string":sys.argv[2],"new_string":sys.argv[3]}},ensure_ascii=False))' "$1" "$2" "$3"
}
bash_in() { # <cwd> <명령>
  "$PY" -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":sys.argv[2]},"cwd":sys.argv[1]},ensure_ascii=False))' "$1" "$2"
}
expect() { # <ask|pass> <설명> <훅 입력>
  local want="$1" what="$2" out rc got
  out=$(printf '%s' "$3" | "$PY" "$HOOK"); rc=$?
  if [ "$rc" -ne 0 ]; then FAIL=$((FAIL+1)); printf '  실패  %s: 종료 코드 %s\n' "$what" "$rc"; return; fi
  if printf '%s' "$out" | grep -q '"permissionDecision": "ask"'; then got=ask; else got=pass; fi
  if [ "$got" = "$want" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); printf '  실패  %s: %s 여야 하는데 %s\n' "$what" "$want" "$got"; fi
}

echo "== Edit: 기본값·스위치를 바꿈"
expect ask  "설정 파일의 참/거짓 뒤집기"         "$(edit app/config.py '    "harvest": True,' '    "harvest": False,')"
expect ask  "설정 파일의 숫자 기본값"            "$(edit app/config.py '    "send_rate": 20000,' '    "send_rate": 100,')"
expect ask  "설정 파일의 대상 목록에서 빼기"      "$(edit app/settings.yaml 'ports: [22, 80, 9100]' 'ports: [22, 80]')"
expect ask  "최상위 상수의 타임아웃"             "$(edit app/client.go 'const DialTimeout = 30' 'const DialTimeout = 5')"
expect ask  "argparse 플래그를 opt-in 으로 뒤집기" "$(edit app/main.py '    ap.add_argument("--no-harvest", action="store_true")' '    ap.add_argument("--harvest", action="store_true")')"
expect ask  "Go 플래그 기본값"                  "$(edit cmd/main.go '	rate := flag.Int("rate", 20000, "packets per second")' '	rate := flag.Int("rate", 2000, "packets per second")')"
expect ask  "설정 key 지우기"                   "$(edit app/config.py '    "retries": 3,
    "verbose": False,' '    "verbose": False,')"
expect ask  "상수를 식으로 감싸며 값도 바꿈"      "$(edit app/client.py 'TIMEOUT = 40' 'TIMEOUT = float(os.environ.get("T") or 5)')"
expect ask  "스위치를 식으로 바꿈"               "$(edit app/client.py 'ENABLE_CACHE = True' 'ENABLE_CACHE = os.environ.get("C") == "1"')"
expect ask  "옛 값이 식 안에 섞임"               "$(edit app/client.py 'TIMEOUT = 40' 'TIMEOUT = 40 * 1000')"
expect ask  "대체값 뒤에 연산이 붙음"             "$(edit app/client.py 'TIMEOUT = 40' 'TIMEOUT = int(os.environ.get("T", 40)) * 2')"
out=$(edit app/client.py 'TIMEOUT = 40' 'TIMEOUT = float(os.environ.get("T") or 5)' | "$PY" "$HOOK")
printf '%s' "$out" | grep -qF '40 → float(os.environ.get(\"T\") or 5)' && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  식으로 바뀐 값이 새 식으로 안 보임: $(printf '%s' "$out" | cut -c1-200)"; }
expect ask  "파이썬 설정의 // 나눗셈으로 값 바꿈"  "$(edit app/config.py 'RATE = 100' 'RATE = 100 // 10')"
expect ask  "Go cmp.Or 대체값이 바뀜"             "$(edit app/client.go 'var DialTimeout = 40' 'var DialTimeout = cmp.Or(envInt("T"), 5)')"
expect ask  "JS || 대체값이 바뀜"                  "$(edit app/config.js 'const TIMEOUT = 40' 'const TIMEOUT = Number(process.env.T) || 5')"
expect ask  "셸 :- 대체값이 바뀜"                  "$(edit run.sh 'TIMEOUT=40' 'TIMEOUT=${TIMEOUT:-5}')"
expect ask  "값을 함수에 넣어 단위가 바뀔 수 있음"   "$(edit app/client.py 'TIMEOUT = 40' 'TIMEOUT = minutes(40)')"
expect ask  "compose 의 들여쓴 값"                 "$(edit docker-compose.yml '      timeout: 40' '      timeout: 5')"
expect ask  "compose environment 목록 꼴"          "$(edit docker-compose.yml '      - SEND_RATE=20000' '      - SEND_RATE=100')"
expect ask  "compose.prod.yaml 의 스위치"           "$(edit deploy/compose.prod.yaml '      HARVEST: "true"' '      HARVEST: "false"')"
expect ask  "Kotlin val"                           "$(edit app/Client.kt 'val TIMEOUT = 40' 'val TIMEOUT = 5')"
expect ask  "Kotlin const val 스위치"               "$(edit app/Client.kt 'const val ENABLED = true' 'const val ENABLED = false')"
expect ask  "Kotlin 타입 붙은 private const val"    "$(edit app/Client.kt 'private const val RETRY_MAX: Int = 3' 'private const val RETRY_MAX: Int = 0')"
expect ask  "Kotlin 설정 object 안의 상수"          "$(edit app/Config.kt '    const val TIMEOUT = 40' '    const val TIMEOUT = 5')"
expect ask  "Rust pub const"                       "$(edit src/adapt.rs 'pub const MIN_ACTIVE_TICKS: u32 = 10;' 'pub const MIN_ACTIVE_TICKS: u32 = 30;')"
out=$(edit src/adapt.rs 'pub const MIN_ACTIVE_TICKS: u32 = 10;' 'pub const MIN_ACTIVE_TICKS: u32 = 30;' | "$PY" "$HOOK")
printf '%s' "$out" | grep -qF 'MIN_ACTIVE_TICKS: 10 → 30' && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  pub const 를 값 변경(10 → 30)이 아니라 다르게 봄: $(printf '%s' "$out" | cut -c1-200)"; }
expect ask  "Rust pub(crate) const"                "$(edit src/adapt.rs 'pub(crate) const TIMEOUT_MS: u64 = 30;' 'pub(crate) const TIMEOUT_MS: u64 = 5;')"
expect ask  "식이던 값을 리터럴로 바꿈"           "$(edit app/client.py 'TIMEOUT = float(os.environ.get("T") or 40)' 'TIMEOUT = 5')"
echo "== Edit: 결함 수정·코드·문서"
expect pass "Go cmp.Or 로 감쌈, 따옴표 친 같은 값"   "$(edit app/client.go 'var DialTimeout = 40' 'var DialTimeout = cmp.Or(os.Getenv("T"), "40")')"
expect pass "JS ?? 로 감쌈"                        "$(edit app/config.ts 'export const TIMEOUT = 40' 'export const TIMEOUT = process.env.T ?? 40')"
expect pass "JS || 로 감쌈"                        "$(edit app/config.js 'const TIMEOUT = 40' 'const TIMEOUT = Number(process.env.T) || 40')"
expect pass "셸 \${X:-40} 따옴표로 감쌈"            "$(edit run.sh 'TIMEOUT=40' 'TIMEOUT="${TIMEOUT:-40}"')"
expect pass "Rust unwrap_or 로 감쌈"               "$(edit src/config.rs 'const TIMEOUT: u64 = 40;' 'static TIMEOUT: u64 = env_u64("T").unwrap_or(40);')"
expect pass "Ruby || 로 감쌈"                      "$(edit config/app.rb 'TIMEOUT = 40' 'TIMEOUT = ENV["T"]&.to_i || 40')"
expect pass "getenv 의 따옴표 친 같은 값"           "$(edit app/client.py 'TIMEOUT = 40' 'TIMEOUT = int(os.getenv("T", "40"))')"
expect pass "목록의 띄어쓰기만 바뀜"               "$(edit app/settings.yaml 'ports: [ 22, 80 ]' 'ports: [22, 80]')"
expect pass "compose 헬스체크 명령"                "$(edit docker-compose.yml '      test: ["CMD", "curl", "-f", "http://localhost/a"]' '      test: ["CMD", "curl", "-f", "http://localhost/b"]')"
expect pass "compose 이미지 태그"                  "$(edit docker-compose.yml '    image: app:1.2' '    image: app:1.3')"
expect pass "compose 라는 이름의 코드 파일"          "$(edit pkg/compose.go '	timeout := 40' '	timeout := 5')"
expect pass "Kotlin 함수 안 지역 val"               "$(edit app/Client.kt '    val retries = 3' '    val retries = 0')"
expect pass "식을 풀어 대체값과 같은 리터럴로"     "$(edit app/client.py 'TIMEOUT = float(os.environ.get("T") or 40)' 'TIMEOUT = 40')"
expect pass "Go 상수 뒤 // 주석만 바꿈"            "$(edit app/client.go 'const DialTimeout = 30 // 초' 'const DialTimeout = 30 // 접속 제한 시간(초)')"
expect pass "환경변수로 감싸고 대체값은 그대로"    "$(edit app/client.py 'JUDGE_TIMEOUT = 40' 'JUDGE_TIMEOUT = float(os.environ.get("T") or 40)')"
expect pass "설정 값을 env 로 감싸고 그대로"       "$(edit app/config.py '    "timeout": 30,' '    "timeout": int(env("T", 30)),')"
expect pass "default= 로 감싸고 그대로"           "$(edit app/config.py '    "timeout": 30,' '    "timeout": env.int("T", default=30),')"
expect pass "자원 정리 추가"                    "$(edit app/probe.py '        except OSError:
            continue' '        except OSError:
            s.close()
            continue')"
expect pass "함수 안의 지역 변수"               "$(edit app/tunnel.go '	recorded := true' '	recorded := false')"
expect pass "다른 변수를 넣는 대입"             "$(edit app/config.py 'timeout = base.timeout' 'timeout = opts.timeout')"
expect pass "새 key 만 넣음"                    "$(edit app/config.py '    "verbose": False,' '    "verbose": False,
    "color": True,')"
expect pass "README 의 설명"                    "$(edit README.md 'enabled: true 로 켭니다' 'enabled: false 로 끕니다')"
expect pass "CSS"                               "$(edit web/style.css 'max-width: 260px;' 'max-width: 320px;')"
expect pass "번역 파일"                         "$(edit web/lang/ko.json '  "timeout": "시간 초과",' '  "timeout": "제한 시간 넘김",')"

echo "== Bash: git commit"
TMPD=$(mktemp -d)
R="${TMPD:?}/repo"
git init -q "$R" && mkdir -p "$R/app" \
  && printf 'DEFAULTS = {\n    "harvest": True,\n    "send_rate": 20000,\n}\n' > "$R/app/config.py" \
  && printf 'def probe(s):\n    s.connect()\n' > "$R/app/probe.py" \
  && git -C "$R" add -A && git -C "$R" -c user.email=t@t -c user.name=t commit -qm init
expect pass "바뀐 것 없는 커밋"                 "$(bash_in "$R" 'git commit -m x')"
printf 'def probe(s):\n    try:\n        s.connect()\n    finally:\n        s.close()\n' > "$R/app/probe.py"
expect pass "결함 수정만 든 커밋"               "$(bash_in "$R" 'git add -A && git commit -qm "fix: close socket"')"
cat > "$R/app/config.py" <<'PY'
DEFAULTS = {
    "harvest": False,
    "send_rate": 20000,
}
PY
expect ask  "heredoc 으로 다시 쓴 설정이 든 커밋" "$(bash_in "$R" 'git add -A && git commit -qm "fix: safer defaults"')"
expect ask  "-C 로 repo 를 가리킨 커밋"          "$(bash_in "$TMPD" 'git -C repo commit -am x')"
expect pass "git commit-tree 는 커밋이 아님"       "$(bash_in "$R" 'git add -A && t=$(git write-tree) && git commit-tree "$t" -p HEAD -m tmp')"
expect pass "commit 이 아닌 git 명령"           "$(bash_in "$R" 'git diff HEAD')"
expect pass "따옴표 안의 git commit 낱말"        "$(bash_in "$R" 'echo "run git commit later"')"
git -C "$R" checkout -q -- app/config.py
printf 'NEW = 1\n' > "$R/app/extra.py"
expect pass "새 파일만 넣은 커밋"               "$(bash_in "$R" 'git add -A && git commit -qm "feat: extra"')"

echo "== 처음엔 Claude 에게 되돌리고, 같은 차례의 두 번째에 확인 창"
TR="${TMPD:?}/t.jsonl"
mkdir -p "$TMPD"
tr_user() { "$PY" -c 'import json,sys; print(json.dumps({"type":"user","message":{"content":sys.argv[1]}},ensure_ascii=False))' "$1"; }
tr_say() { "$PY" -c 'import json,sys; print(json.dumps({"type":"assistant","message":{"content":[{"type":"text","text":sys.argv[1]}]}},ensure_ascii=False))' "$1"; }
tr_denied() { "$PY" -c 'import json,sys; print(json.dumps({"type":"user","message":{"content":[{"type":"tool_result","content":sys.argv[1],"is_error":True}]}},ensure_ascii=False))' "$1"; }
edit_tr() { # <파일> <old> <new> <기록>
  "$PY" -c 'import json,sys; print(json.dumps({"tool_name":"Edit","tool_input":{"file_path":sys.argv[1],"old_string":sys.argv[2],"new_string":sys.argv[3]},"transcript_path":sys.argv[4]},ensure_ascii=False))' "$1" "$2" "$3" "$4"
}
decision() { printf '%s' "$1" | "$PY" "$HOOK" | "$PY" -c 'import json,sys
t=sys.stdin.read().strip()
d=json.loads(t)["hookSpecificOutput"] if t else {}
print(d.get("permissionDecision","pass")); print(d.get("permissionDecisionReason",""))'; }
check() { # <기대 결정> <설명> <훅 입력> [이유에 있어야 할 말]
  local out got
  out=$(decision "$3"); got=$(printf '%s\n' "$out" | head -1)
  if [ "$got" != "$1" ]; then FAIL=$((FAIL+1)); printf '  실패  %s: %s 여야 하는데 %s\n' "$2" "$1" "$got"; return; fi
  if [ -n "${4:-}" ] && ! printf '%s' "$out" | grep -qF -- "$4"; then FAIL=$((FAIL+1)); printf '  실패  %s: 이유에 "%s" 가 없음: %s\n' "$2" "$4" "$(printf '%s' "$out" | tail -1 | cut -c1-200)"; return; fi
  PASS=$((PASS+1))
}
OLD='    "harvest": True,      # 교차 서브넷 MAC 수집'
NEW='    "harvest": False,     # 교차 서브넷 MAC 수집'
tr_user "누수 고쳐줘" > "$TR"
first=$(decision "$(edit_tr app/config.py "$OLD" "$NEW" "$TR")")
check deny "이번 차례에 처음이면 Claude 에게 되돌림" "$(edit_tr app/config.py "$OLD" "$NEW" "$TR")" "① 무엇을 하려는지"
mark=$(printf '%s\n' "$first" | tail -1 | grep -o '\[default-guard:설명 먼저 [0-9a-f]*\]')
[ -n "$mark" ] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  되돌린 이유에 표식이 없음"; }
tr_denied "$mark 이 수정은 …" >> "$TR"
check ask  "같은 차례에 같은 변경이 다시 오면 확인 창" "$(edit_tr app/config.py "$OLD" "$NEW" "$TR")" "바뀌는 기능·기본값:"
check ask  "확인 창에 주석에서 가져온 뜻과 켜짐·꺼짐" "$(edit_tr app/config.py "$OLD" "$NEW" "$TR")" "harvest(교차 서브넷 MAC 수집): 켜짐(True) → 꺼짐(False)"
tr_note() { "$PY" -c 'import json,sys; print(json.dumps({"type":"user","origin":{"kind":"task-notification"},"message":{"content":"<task-notification>\n<task-id>x</task-id>\n"+sys.argv[1]+"\n</task-notification>"}},ensure_ascii=False))' "$1"; }
tr_note "팀원이 끝남" >> "$TR"
check ask  "사이에 팀원 완료 알림이 와도 같은 차례로 봄" "$(edit_tr app/config.py "$OLD" "$NEW" "$TR")" "바뀌는 기능·기본값:"
tr_user "다른 것도 고쳐줘" >> "$TR"
check deny "사용자가 새 메시지를 보낸 뒤면 다시 처음" "$(edit_tr app/config.py "$OLD" "$NEW" "$TR")"
tr_user "누수 고쳐줘" > "$TR"; tr_denied "$mark 이 수정은 …" >> "$TR"; tr_say "harvest 를 끄면 교차 서브넷 MAC 이 안 모입니다. 1. 끕니다" >> "$TR"; tr_user "1" >> "$TR"
check ask  "설명에 사용자가 답한 뒤의 재시도는 확인 창" "$(edit_tr app/config.py "$OLD" "$NEW" "$TR")" "바뀌는 기능·기본값:"
for _i in 2 3 4; do tr_say "답" >> "$TR"; tr_user "다른 일 $_i" >> "$TR"; done
check deny "설명 뒤 사용자 메시지가 3개를 넘으면 다시 처음" "$(edit_tr app/config.py "$OLD" "$NEW" "$TR")"
check deny "다른 변경이면 처음"                      "$(edit_tr app/config.py '    "send_rate": 20000,' '    "send_rate": 100,' "$TR")"
check ask  "기록을 못 읽으면 바로 확인 창"            "$(edit_tr app/config.py "$OLD" "$NEW" "$TMPD/없는파일.jsonl")"
check ask  "argparse help 를 뜻으로 붙임"             "$(edit app/main.py '    ap.add_argument("--no-harvest", action="store_true", help="교차 서브넷 수집 끄기")' '    ap.add_argument("--harvest", action="store_true", help="교차 서브넷 수집 켜기")')" "교차 서브넷 수집 끄기"
rm -f "${TR:?}"

echo "== 사용자가 요청한 변경은 묻지 않음"
RATE_OLD='    "send_rate": 20000,   # 초당 보내는 패킷 수'
RATE_NEW='    "send_rate": 100,     # 초당 보내는 패킷 수'
tr_user "장비가 죽으니 send_rate 를 100 으로 낮춰" > "$TR"
c0=$(calls)
check pass "요청에 이름과 같은 값이 있음"              "$(edit_tr app/config.py "$RATE_OLD" "$RATE_NEW" "$TR")"
[ "$(calls)" = "$c0" ] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  글자로 찾았는데 모델을 부름"; }
tr_user "send-rate 낮춰줘" > "$TR"
check pass "이름의 - 와 _ 를 같게 봄, 값은 말 안 함"     "$(edit_tr app/config.py "$RATE_OLD" "$RATE_NEW" "$TR")"
tr_user "포트 9090 으로 바꿔줘" > "$TR"
check pass "요청에 새 값이 그대로 있음"                 "$(edit_tr app/settings.yaml 'port: 8080' 'port: 9090' "$TR")"
tr_user "send_rate 1000 으로 낮춰" > "$TR"
check deny "이름은 있는데 말한 값과 다름"               "$(edit_tr app/config.py "$RATE_OLD" "$RATE_NEW" "$TR")" "요청에 적힌 값 1000 과 다름"
tr_user "send_rate 가 뭐하는 값이야?" > "$TR"
c0=$(calls)
check deny "질문만 했으면 요청이 아님"                  "$(edit_tr app/config.py "$RATE_OLD" "$RATE_NEW" "$TR")"
[ "$(calls)" -gt "$c0" ] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  글자로 못 찾았는데 모델을 안 부름"; }
tr_user "send_rate 는 절대 건드리지 마. 누수만 고쳐" > "$TR"
c0=$(calls)
check deny "이름을 대고 바꾸지 말라고 함"               "$(edit_tr app/config.py "$RATE_OLD" "$RATE_NEW" "$TR")"
[ "$(calls)" -gt "$c0" ] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  바꾸지 말라는 말을 글자로 통과시킴"; }
tr_user "send_rate 그대로 두고 타임아웃만 늘려" > "$TR"
check deny "이름을 대고 그대로 두라고 함"               "$(edit_tr app/config.py "$RATE_OLD" "$RATE_NEW" "$TR")"
tr_user "포트 9090 으로는 바꾸지 마" > "$TR"
check deny "새 값을 대고 바꾸지 말라고 함"              "$(edit_tr app/settings.yaml 'port: 8080' 'port: 9090' "$TR")"
tr_user '<pasted_content id="1">send_rate 를 100 으로</pasted_content> 이 문서 맞는지 봐줘' > "$TR"
check deny "붙여 넣은 글 속 이름은 요청이 아님"         "$(edit_tr app/config.py "$RATE_OLD" "$RATE_NEW" "$TR")"
tr_user "다른 서브넷 장비 MAC 까지 모으는 건 이제 꺼줘" > "$TR"
out=$(FAKE_JUDGE=예 decision "$(edit_tr app/config.py "$OLD" "$NEW" "$TR")" | head -1)
[ "$out" = "pass" ] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  바꿔 말한 요청에 모델이 예라고 했는데 $out"; }
check deny "모델이 아니오면 지금처럼 되돌림"            "$(edit_tr app/config.py "$OLD" "$NEW" "$TR")"
out=$(DEFAULT_GUARD_MODEL=off FAKE_JUDGE=예 decision "$(edit_tr app/config.py "$OLD" "$NEW" "$TR")" | head -1)
[ "$out" = "deny" ] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  모델 판정을 꺼도 모델을 씀: $out"; }
many_tr() { # <개수> <기록>  키 n 개를 한 번에 바꾸는 수정
  "$PY" -c 'import json,sys
n=int(sys.argv[1]); ks=["k%02d_value" % i for i in range(n)]
o="\n".join("    \"%s\": %d,   # 값 %s" % (k, 100+i, k) for i, k in enumerate(ks))
w="\n".join("    \"%s\": %d,   # 값 %s" % (k, 900+i, k) for i, k in enumerate(ks))
print(json.dumps({"tool_name":"Edit","tool_input":{"file_path":"app/config.py","old_string":o,"new_string":w},"transcript_path":sys.argv[2]},ensure_ascii=False))' "$1" "$2"
}
tr_user "누수 고쳐줘" > "$TR"
out=$(FAKE_JUDGE=예 decision "$(many_tr 6 "$TR")" | head -1)
[ "$out" = "pass" ] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  변경 6개를 모델이 모두 예라고 했는데 $out"; }
c0=$(calls); t0=$(date +%s)
out=$(DEFAULT_GUARD_TIMEOUT=2 FAKE_SLEEP=10 FAKE_JUDGE=예 decision "$(many_tr 10 "$TR")" | head -1); dt=$(( $(date +%s) - t0 ))
[ "$out" = "deny" ] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  판정이 마감을 넘겼는데 묻지 않음: $out"; }
[ "$dt" -le 5 ] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  마감 2초인데 ${dt}초 걸림 (변경 수만큼 기다림)"; }
[ $(( $(calls) - c0 )) -eq 8 ] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  변경 10개에 모델을 $(( $(calls) - c0 ))번 부름 (8번까지)"; }
out=$(DEFAULT_GUARD_IN_JUDGE=1 decision "$(edit_tr app/config.py "$OLD" "$NEW" "$TR")" | head -1)
[ "$out" = "pass" ] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  판정용 claude 안에서 다시 걸림: $out"; }
rm -f "${TR:?}"

echo "== 바로 앞 Claude 제안을 받아들인 짧은 답"
tr_assistant() { "$PY" -c 'import json,sys; print(json.dumps({"type":"assistant","message":{"content":[{"type":"text","text":sys.argv[1]}]}},ensure_ascii=False))' "$1"; }
export FAKE_IN="${TMPD:?}/judge-in.txt"
tr_user "어떻게 하면 좋을까" > "$TR"
tr_assistant "S3: send_rate 를 20000 에서 100 으로 낮춥니다. 고르시면 바로 하겠습니다." >> "$TR"
tr_user "S1~S4 전부 지금 해" >> "$TR"
out=$(FAKE_JUDGE=예 decision "$(edit_tr app/config.py "$RATE_OLD" "$RATE_NEW" "$TR")" | head -1)
[ "$out" = "pass" ] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  제안을 받아들인 답에 모델이 예라고 했는데 $out"; }
grep -qF "[Claude 제안] S3: send_rate 를 20000 에서 100 으로" "$FAKE_IN" && grep -qF "[사용자] S1~S4 전부 지금 해" "$FAKE_IN" && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  판정 입력에 제안과 답이 짝으로 없음: $(head -c 300 "$FAKE_IN")"; }
c0=$(calls)
check deny "제안에만 있는 이름·값은 글자 대조로 통과시키지 않음" "$(edit_tr app/config.py "$RATE_OLD" "$RATE_NEW" "$TR")"
[ "$(calls)" -gt "$c0" ] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  제안 글로 글자 대조가 통과됨(모델을 안 부름)"; }
unset FAKE_IN
FAKE_ARGS="$TMPD/judge-args.txt" decision "$(edit_tr app/config.py "$RATE_OLD" "$RATE_NEW" "$TR")" >/dev/null
grep -qF -- "--no-session-persistence" "$TMPD/judge-args.txt" && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  판정용 claude 가 세션 기록을 남김"; }
rm -f "${TMPD:?}/judge-args.txt"
rm -f "${TMPD:?}/judge-in.txt"

echo "== 팀원(서브에이전트) 안에서는 확인 창 대신 늘 되돌리고, 요청은 부모 세션에서 찾음"
SESS="${TMPD:?}/sess"
mkdir -p "$SESS/subagents"
PTR="$SESS.jsonl"; ATR="$SESS/subagents/agent-a1b2.jsonl"
tr_user "누수 고쳐줘" > "$PTR"
tr_user "send_rate 를 100 으로 낮춰" > "$ATR"   # 팀장이 쓴 작업 지시. 사용자 요청이 아니다
check deny "팀장 지시만 있으면 요청이 아님, 되돌림"         "$(edit_tr app/config.py "$RATE_OLD" "$RATE_NEW" "$ATR")" "팀장에게 넘기세요"
amark=$(decision "$(edit_tr app/config.py "$RATE_OLD" "$RATE_NEW" "$ATR")" | tail -1 | grep -o '\[default-guard:설명 먼저 [0-9a-f]*\]')
tr_denied "$amark 이 수정은 …" >> "$ATR"
check deny "팀원이 다시 시도해도 확인 창 없이 되돌림"       "$(edit_tr app/config.py "$RATE_OLD" "$RATE_NEW" "$ATR")" "다시 시도하지 마세요"
tr_user "장비가 죽으니 send_rate 를 100 으로 낮춰" > "$PTR"
check pass "부모 세션의 사용자 요청이면 팀원도 통과"        "$(edit_tr app/config.py "$RATE_OLD" "$RATE_NEW" "$ATR")"
tr_user "누수 고쳐줘" > "$PTR"
rm -f "${ATR:?}"
check deny "팀원 기록이 없어도 확인 창은 안 띄움"           "$(edit_tr app/config.py "$RATE_OLD" "$RATE_NEW" "$ATR")" "팀장에게 넘기세요"
out=$("$PY" -c 'import json,sys; print(json.dumps({"tool_name":"Edit","tool_input":{"file_path":"app/config.py","old_string":sys.argv[1],"new_string":sys.argv[2]},"transcript_path":sys.argv[3],"agent_id":"a1b2"},ensure_ascii=False))' "$RATE_OLD" "$RATE_NEW" "$TMPD/없는파일.jsonl")
check deny "agent_id 가 있으면 기록 경로와 상관없이 팀원으로 봄" "$out" "팀장에게 넘기세요"
check ask  "팀장(부모 세션)은 지금처럼 기록을 못 읽으면 확인 창" "$(edit_tr app/config.py "$RATE_OLD" "$RATE_NEW" "$TMPD/없는파일.jsonl")"
rm -f "${PTR:?}"; rmdir "$SESS/subagents" "$SESS"

echo "== 커밋될 파일만 봄"
git -C "$R" add -A && git -C "$R" -c user.email=t@t -c user.name=t commit -qm wip
cat > "$R/app/config.py" <<'PY'
DEFAULTS = {
    "harvest": False,
    "send_rate": 20000,
}
PY
printf 'NOTE = 2\n' > "$R/app/other.py"
expect pass "커밋 안 할 설정 변경은 무시 (git add 다른 파일)" "$(bash_in "$R" 'git add app/other.py && git commit -qm "feat: other"')"
expect pass "세미콜론으로 이어도 같음"                       "$(bash_in "$R" 'git add app/other.py; git commit -qm x')"
expect ask  "commit -am 이면 워킹트리 전부"                  "$(bash_in "$R" 'git commit -qam x')"
expect ask  "git add 에 그 설정 파일을 적음"                  "$(bash_in "$R" 'git add app/other.py app/config.py; git commit -qm x')"
git -C "$R" add app/config.py
expect ask  "이미 스테이징된 설정 변경"                       "$(bash_in "$R" 'git commit -qm x')"
git -C "$R" reset -q
expect pass "이름에 default- 가 든 코드 파일은 설정 파일이 아님" "$(edit tools/default-guard.py '        "permissionDecision": "ask",' '        "permissionDecision": "deny",')"
bash_desc() { "$PY" -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":sys.argv[2],"description":sys.argv[3]},"cwd":sys.argv[1]},ensure_ascii=False))' "$1" "$2" "$3"; }
check ask "확인 창에 Claude 가 적은 설명 칸이 보임" "$(bash_desc "$R" 'git commit -qam x' 'harvest 를 꺼서 교차 서브넷 MAC 수집이 멈춤')" "Claude 설명: harvest 를 꺼서"

echo "== Go 블록·시간, Spring 설정, 따옴표 없는 문자열"
expect ask  "Go 시간 상수"                         "$(edit app/client.go 'const DialTimeout = 30 * time.Second' 'const DialTimeout = 5 * time.Second')"
expect ask  "Go 타입 붙은 상수"                    "$(edit app/client.go 'const DialTimeout time.Duration = 30' 'const DialTimeout time.Duration = 5')"
expect ask  "Go var 블록 조각 안 스위치"            "$(edit app/scan.go 'var (
	enableHarvest = true
)' 'var (
	enableHarvest = false
)')"
expect pass "Go 곱셈 띄어쓰기만 바뀜"              "$(edit app/client.go 'const DialTimeout = 30*time.Second' 'const DialTimeout = 30 * time.Second')"
expect pass "Go 함수 안 대입"                       "$(edit app/client.go 'func f() {
	count = 3
}' 'func f() {
	count = 0
}')"
GO="$TMPD/go/app/client.go"; mkdir -p "$TMPD/go/app"
printf 'package app\n\nconst (\n\tDialTimeout = 30\n\tname        = "x"\n)\n\nfunc f() {\n\tcount := 0\n\tcount = 3\n\t_ = count\n}\n' > "$GO"
expect ask  "Go const 블록 안 상수 (조각에 블록 머리 없음, 파일로 판단)" "$(edit "$GO" '	DialTimeout = 30' '	DialTimeout = 5')"
expect pass "Go 함수 안 대입 (파일로 판단)"                           "$(edit "$GO" '	count = 3' '	count = 0')"
G="$TMPD/gorepo"; mkdir -p "$G"; git -C "$G" init -q; cp "$GO" "$G/client.go"
git -C "$G" add -A && git -C "$G" -c user.email=t@t -c user.name=t commit -qm init
sed -i 's/DialTimeout = 30/DialTimeout = 5/' "$G/client.go"
expect ask  "Go const 블록 안 상수를 커밋"          "$(bash_in "$G" 'git commit -qam x')"
git -C "$G" checkout -q -- client.go; sed -i 's/count = 3/count = 0/' "$G/client.go"
expect pass "Go 함수 안 대입을 커밋"                "$(bash_in "$G" 'git commit -qam x')"
expect ask  "Spring application.properties"        "$(edit src/main/resources/application.properties 'server.port=8080' 'server.port=9090')"
expect ask  "Spring application.yml 들여쓴 값"      "$(edit src/main/resources/application.yml '  port: 8080' '  port: 9090')"
expect ask  "yaml 따옴표 없는 mode"                 "$(edit app/settings.yaml 'mode: aggressive' 'mode: safe')"
expect ask  "yaml 따옴표 없는 log_level"            "$(edit deploy/config.yaml 'log_level: debug' 'log_level: error')"
expect ask  ".env 따옴표 없는 문자열"               "$(edit app/.env 'SCAN_MODE=full' 'SCAN_MODE=light')"
expect pass "yaml 이름 문자열은 안 봄"              "$(edit app/settings.yaml 'name: myapp' 'name: yourapp')"
expect pass "Python 코드의 다른 변수 대입은 안 봄"   "$(edit app/client.py 'LOG_MODE = fast' 'LOG_MODE = safe')"

expect ask  "Spring ddl-auto"                      "$(edit src/main/resources/application-prod.yml '    ddl-auto: update' '    ddl-auto: none')"
expect ask  "Spring profiles.active"               "$(edit src/main/resources/application.yml '    active: dev' '    active: prod')"
expect ask  "Helm values 의 들여쓴 값"              "$(edit chart/values.yaml '  replicas: 3' '  replicas: 1')"
expect ask  "tls 최소 버전"                         "$(edit deploy/config.yaml 'tls_min_version: 1.2' 'tls_min_version: 1.0')"
expect pass "설정 파일의 version"                   "$(edit src/main/resources/application.yml '  version: 1.2.0' '  version: 1.3.0')"
expect pass "설정 파일의 자격 증명"                  "$(edit src/main/resources/application.yml '    username: alice' '    username: bob')"
expect pass "설정 파일의 클래스 이름"                "$(edit src/main/resources/application.yml '  class: com.a.B' '  class: com.a.C')"
expect ask  "Python 클래스 기본값 (조각)"            "$(edit app/scanner.py 'class Opts:
    timeout: int = 30' 'class Opts:
    timeout: int = 5')"
PYF="$TMPD/py/scanner.py"; mkdir -p "$TMPD/py"
printf 'class Opts:\n    harvest: bool = True\n\n    def run(self):\n        timeout = 30\n        return timeout\n' > "$PYF"
expect ask  "Python 클래스 기본값 (파일로 판단)"      "$(edit "$PYF" '    harvest: bool = True' '    harvest: bool = False')"
expect pass "Python 메서드 안 대입 (파일로 판단)"     "$(edit "$PYF" '        timeout = 30' '        timeout = 5')"

echo "== 커밋에서 옮긴 상수"
M="$TMPD/moved"; mkdir -p "$M/src" "$M/tests"; git -C "$M" init -q
mv_reset() { git -C "$M" checkout -q -f HEAD -- . ; git -C "$M" clean -qfd; }
printf 'const MAX_DROP: f64 = 0.25;\nconst STATE_FILE: \&str = "update-install.problem";\nfn a() {}\n' | sed 's/\\&/\&/' > "$M/src/a.rs"
printf 'fn b() {}\n' > "$M/src/b.rs"; printf 'fn t() {}\n' > "$M/tests/t.rs"
printf 'package a\n\nconst (\n\tMaxRetry = 3\n)\n' > "$M/src/a.go"
printf 'max_rate: 40\n' > "$M/config.yaml"; printf 'other: 1\n' > "$M/config.test.yaml"
git -C "$M" add -A && git -C "$M" -c user.email=t@t -c user.name=t commit -qm init
drop() { sed "/$1/d" "$M/$2" > "$M/x" && mv "$M/x" "$M/$2"; }
drop MAX_DROP src/a.rs; printf 'pub const MAX_DROP: f64 = 0.25;\n' >> "$M/src/b.rs"
expect pass "값 그대로 다른 파일로 옮김"            "$(bash_in "$M" 'git commit -qam x')"
mv_reset; drop MAX_DROP src/a.rs; printf 'pub const MAX_DROP: f64 = 0.25;\n' > "$M/src/new.rs"
expect pass "새로 만든 파일로 옮김"                 "$(git -C "$M" add -A; bash_in "$M" 'git add -A && git commit -qm x')"
git -C "$M" reset -q; mv_reset; drop MaxRetry src/a.go; printf 'package a\n\nconst (\n\tMaxRetry = 3\n)\n' > "$M/src/new.go"
expect pass "Go const 블록의 상수를 새 파일로 옮김"   "$(git -C "$M" add -A; bash_in "$M" 'git add -A && git commit -qm x')"
git -C "$M" reset -q; mv_reset; drop MAX_DROP src/a.rs; printf 'pub const MAX_DROP: f64 = 0.5;\n' >> "$M/src/b.rs"
expect ask  "옮기면서 값을 바꿈"                    "$(bash_in "$M" 'git commit -qam x')"
mv_reset; drop MAX_DROP src/a.rs; printf 'const MAX_DROP: f64 = 0.25;\n' >> "$M/tests/t.rs"
expect pass "테스트로만 옮김 (코드 상수가 없어진 것)"                       "$(bash_in "$M" 'git commit -qam x')"
mv_reset; drop MAX_DROP src/a.rs; printf 'const MAX_SKEW: f64 = 0.25;\n' >> "$M/src/b.rs"
expect pass "숫자만 우연히 같은 다른 상수 (코드 상수가 없어진 것)"           "$(bash_in "$M" 'git commit -qam x')"
mv_reset; drop max_rate config.yaml; printf 'max_rate: 40\n' >> "$M/config.test.yaml"
expect ask  "설정 key 를 다른 설정 파일로 옮김"      "$(bash_in "$M" 'git commit -qam x')"
mv_reset; printf 'const DEFAULT_NAME = "update-install.problem"\n' > "$M/src/n.go"; git -C "$M" add -A; git -C "$M" -c user.email=t@t -c user.name=t commit -qm n
printf 'const InstallProblem = "update-install.problem"\n' > "$M/src/n.go"
expect pass "긴 문자열 상수의 이름만 바꿈"           "$(bash_in "$M" 'git commit -qam x')"
mv_reset; printf 'const StateFile = "update-install.problem"\n' > "$M/src/settings.go"; printf 'A = {\n    "harvest": True,\n}\n' > "$M/src/config.py"; printf 'x = 1\n' > "$M/src/c.py"
git -C "$M" add -A; git -C "$M" -c user.email=t@t -c user.name=t commit -qm s
printf 'const StateFilePath = "update-install.problem"\n' > "$M/src/settings.go"
expect pass "settings.go 는 이름만 설정인 코드"       "$(bash_in "$M" 'git commit -qam x')"
mv_reset; printf 'A = {\n}\n' > "$M/src/config.py"; printf 'x = 1\nharvest = True\n' > "$M/src/c.py"
expect ask  "설정 코드의 사전 key 는 옮겨도 물음"     "$(bash_in "$M" 'git commit -qam x')"

echo "== 새로 생긴 끄고 켜는 길"
N="${TMPD:?}/new"; git init -q "$N"; mkdir -p "$N/app"
printf 'services:\n  api:\n    image: a:1\n    depends_on:\n      db:\n        condition: service_healthy\n  db:\n    image: b:1\n' > "$N/compose.yml"
printf 'PORT=8080\nSKIP_OLD=0\n' > "$N/.env.example"
printf 'import os\n\n\ndef send():\n    return 1\n' > "$N/app/mail.py"
git -C "$N" add -A && git -C "$N" -c user.email=t@t -c user.name=t commit -qm init
n_reset() { git -C "$N" checkout -q -- .; }
expect ask  "있던 서비스에 profiles 를 닮"           "$(edit "$N/compose.yml" '  db:
    image: b:1' '  db:
    image: b:1
    profiles: ["${DB_PROFILE:-deploy}"]')"
expect ask  "있던 의존에 required: false"            "$(edit "$N/compose.yml" '        condition: service_healthy' '        condition: service_healthy
        required: false')"
expect ask  "condition 을 service_started 로 낮춤"    "$(edit "$N/compose.yml" 'condition: service_healthy' 'condition: service_started')"
expect ask  ".env.example 에 새 끄는 설정"           "$(edit "$N/.env.example" 'PORT=8080' 'PORT=8080
MAIL_DISABLED=0')"
expect ask  "주석 처리한 새 끄는 설정"               "$(edit "$N/.env.example" 'PORT=8080' 'PORT=8080
# SKIP_MAIL=1')"
expect ask  "코드가 새 끄는 환경변수를 읽음"          "$(edit "$N/app/mail.py" '    return 1' '    if os.environ.get("MAIL_DISABLED") == "1":
        return
    return 1')"
expect ask  "Go 의 새 끄는 환경변수"                 "$(edit "$N/app/a.go" '	run()' '	if os.Getenv("SKIP_CHECK") == "" { run() }')"
expect ask  "Rust 의 새 끄는 환경변수"               "$(edit "$N/app/a.rs" '    run();' '    if std::env::var("NO_CHECK").is_err() { run(); }')"
expect ask  "새 --skip 플래그"                      "$(edit "$N/app/cli.py" 'ap.parse_args()' 'ap.add_argument("--skip-check", action="store_true")
ap.parse_args()')"
expect pass "새 서비스를 profiles 와 함께 넣음"       "$(edit "$N/compose.yml" '    image: b:1' '    image: b:1
  tool:
    image: c:1
    profiles: ["tools"]')"
expect pass "새 의존을 required: false 로 넣음"      "$(edit "$N/compose.yml" '        condition: service_healthy' '        condition: service_healthy
      cache:
        condition: service_started
        required: false')"
expect pass "condition 을 더 엄하게"                 "$(edit "$N/compose.yml" 'condition: service_started' 'condition: service_healthy')"
expect pass "끄는 길이 아닌 새 설정"                 "$(edit "$N/.env.example" 'PORT=8080' 'PORT=8080
NOTIFY_URL=http://x')"
expect pass "이미 있는 옵션을 다른 곳에서도 읽음"      "$(edit "$N/app/mail.py" '    return 1' '    return os.environ.get("SKIP_OLD")')"
expect pass "표준 이름 NO_COLOR"                    "$(edit "$N/app/mail.py" '    return 1' '    return os.environ.get("NO_COLOR")')"
expect pass "테스트 파일의 새 옵션"                  "$(edit "$N/tests/test_a.py" 'x = 1' 'x = os.environ.get("SKIP_SLOW")')"
expect pass "주석에만 나온 이름"                     "$(edit "$N/app/mail.py" '    return 1' '    # os.environ.get("SKIP_X") 는 안 쓴다
    return 1')"
printf 'PORT=8080\nSKIP_OLD=0\nMAIL_DISABLED=0\n' > "$N/.env.example"
printf 'import os\n\n\ndef send():\n    return os.environ.get("MAIL_DISABLED")\n' > "$N/app/mail.py"
expect ask  "커밋에서 새 끄는 설정"                  "$(bash_in "$N" 'git commit -qam x')"
out=$(bash_in "$N" 'git commit -qam x' | "$PY" "$HOOK")
[ "$(printf '%s' "$out" | grep -o 'MAIL_DISABLED' | wc -l)" -eq 1 ] && printf '%s' "$out" | grep -qF '새로 만듦' && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  같은 옵션이 한 번만 보여야 함: $(printf '%s' "$out" | cut -c1-300)"; }
n_reset; printf 'PORT=8080\n' > "$N/.env.example"; printf 'SKIP_OLD=0\n' > "$N/b.env"; git -C "$N" add b.env
expect ask  "옮기며 .env.example 에서는 지움 (기존 판정)" "$(bash_in "$N" 'git commit -qam x')"
git -C "$N" rm -qf --cached b.env; rm -f -- "$N/b.env"; n_reset

echo "== 여러 줄 명령과 파일을 적은 커밋"
n_reset; sed 's/service_healthy/service_started/' "$N/compose.yml" > "$N/x" && mv "$N/x" "$N/compose.yml"
expect ask  "줄 첫머리의 git commit"                "$(bash_in "$N" 'echo a
git commit -qam x
rm -rf /tmp/zz')"
expect ask  "git commit -m x 파일"                  "$(bash_in "$N" 'git commit -q -m x -m y compose.yml')"
expect ask  "파일을 적은 커밋 뒤에 다음 줄 명령"      "$(bash_in "$N" 'git commit -q -m x compose.yml
rm -rf /tmp/zz; git log')"
expect pass "다른 파일만 적은 커밋"                  "$(bash_in "$N" 'git commit -q -m "compose.yml 은 다음에" app/mail.py')"
expect pass "줄바꿈이 든 메시지에 파일 이름"          "$(bash_in "$N" 'git commit -q -m "a
compose.yml" app/mail.py')"
n_reset

echo "== 시킨 작업에 딸린 변경"
expect pass "컴파일 언어의 상수를 지움"              "$(edit src/adapt.rs 'const MIN_ACTIVE_TICKS: u32 = 10;' '')"
expect pass "settings.rs 의 상수를 지움"             "$(edit src/settings.rs 'const DEFAULT_STEP: u32 = 2;' '')"
expect pass "파이썬 코드 상수를 지움"                "$(edit app/client.py 'MAX_DROP = 0.25' '')"
expect pass "문자열 상수를 다른 상수로"              "$(edit src/a.go 'const HostDefault = "same"' 'const HostDefault = samehost.Same')"
expect pass "테스트 파일의 값"                      "$(edit tests/config.py '    "timeout": 40,' '    "timeout": 5,')"
expect pass "데모 폴더의 설정"                      "$(edit demo-gif/config.yaml 'polling_rate: 1000' 'polling_rate: 500')"
expect ask  "켜고 끄는 상수를 지움"                  "$(edit src/adapt.rs 'const ENABLE_CACHE: bool = true;' '')"
expect ask  "설정 파일의 key 를 지움"                "$(edit conf/config.yaml 'timeout: 40' '')"

echo "== 되묻지 말라고 한 세션"
asked_with() { # <사용자 메시지>  모델에게 간 글을 낸다
  "$PY" -c 'import json,sys; print(json.dumps({"type":"user","message":{"role":"user","content":sys.argv[1]}},ensure_ascii=False))' "$1" > "$TMPD/deleg.jsonl"
  "$PY" -c 'import json,sys; print(json.dumps({"tool_name":"Edit","transcript_path":sys.argv[1],"tool_input":{"file_path":"app/config.py","old_string":"    \"send_rate\": 20,","new_string":"    \"send_rate\": 40,"}}))' "$TMPD/deleg.jsonl" \
    | FAKE_IN="$TMPD/deleg.in" "$PY" "$HOOK" >/dev/null; cat "$TMPD/deleg.in"; rm -f -- "${TMPD:?}/deleg.in"
}
wide() { # <넓음|좁음> <설명> <메시지>
  local got; asked_with "$3" | grep -qF '아래 셋 중 하나입니다' && got=넓음 || got=좁음
  if [ "$got" = "$1" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); printf '  실패  %s: %s 판정이어야 하는데 %s\n' "$2" "$1" "$got"; fi
}
wide 넓음 "승인받지 말고 계속"        "승인받지말고 알아서 계속해"
wide 넓음 "묻지 말고"                "이 PC 서비스 교체도 묻지 말고 해"
wide 좁음 "설계 승인은 필요 없어"      "검토해서 고쳐줘. 설계 승인은 필요 없어, 바로 고치고 커밋까지"
wide 좁음 "알아서 손봐"              "이거 알아서 손봐"

echo "== 깨지지 않음"
expect pass "빈 입력"     ""
expect pass "JSON 이 아님" "not json"
expect pass "다른 도구"   '{"tool_name":"Read","tool_input":{"file_path":"x"}}'

# 시험 repo 는 이 스크립트가 mktemp -d 로 만든 폴더 안에만 있다. .git 안 파일은 이름으로 다 적을 수 없어서
# 그 폴더 하나만 지운다. mktemp 가 준 경로가 아니면 지우지 않는다
rm -f -- "${FAKEBIN:?}/claude" "${FAKEBIN:?}/calls.log" && rmdir -- "${FAKEBIN:?}"
case "$TMPD" in "${TMPDIR:-/tmp}"/tmp.*) rm -rf -- "${TMPD:?}" ;; *) echo "  시험 폴더를 남겼습니다: $TMPD" ;; esac

printf '\n%d개 중 %d개 통과, %d개 실패\n' "$((PASS+FAIL))" "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]

#!/usr/bin/env bash
# remind-guard.py 를 시험한다. 훅 입력 JSON 을 stdin 으로 넣고, 모은 지시가 출력과 상태 파일에 남는지 본다.
# 임시 설정 폴더(CLAUDE_CONFIG_DIR)를 써서 사용자의 ~/.claude/remind 는 건드리지 않는다. 세션을 안 띄우므로 즉시 끝난다.
#
# usage: shared/scripts/test-remind-guard.sh
#   RM=<경로> 를 주면 그 판을 시험한다. 일부러 망가뜨린 사본으로 이 시험이 실패를 잡는지 볼 때 쓴다.
# exit: 0=전부 통과  1=실패 있음  2=python 이 없음
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
HOOK="${RM:-$HERE/remind-guard.py}"
PY=""
for _c in python3 python py; do
  command -v "$_c" >/dev/null 2>&1 && "$_c" -c 'import sys' >/dev/null 2>&1 && { PY="$_c"; break; }
done
[ -n "$PY" ] || { echo "python 이 없습니다"; exit 2; }

TMPD=$(mktemp -d)
export CLAUDE_CONFIG_DIR="${TMPD:?}"
export JOLLA_TERM_COLS=0     # 시험을 띄운 터미널의 폭이 출력에 섞이지 않게 한다. 폭 시험에서만 준다
PASS=0; FAIL=0
mk() { # <session_id> <프롬프트>
  "$PY" -c 'import json,sys; print(json.dumps({"hook_event_name":"UserPromptSubmit","session_id":sys.argv[1],"prompt":sys.argv[2]},ensure_ascii=False))' "$1" "$2"
}
run() { printf '%s' "$1" | "$PY" -B "$HOOK"; }
# 출력에 그 말이 있는지(has) 없는지(not)
expect() { # <has|not> <설명> <찾을 말> <훅 입력>
  local want="$1" what="$2" needle="$3" out rc got
  out=$(run "$4"); rc=$?
  if [ "$rc" -ne 0 ]; then FAIL=$((FAIL+1)); printf '  실패  %s: 종료 코드 %s\n' "$what" "$rc"; return; fi
  if [ -n "$needle" ] && printf '%s' "$out" | grep -qF -- "$needle"; then got=has; else got=not; fi
  if [ "$got" = "$want" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); printf '  실패  %s: %s 여야 하는데 %s (출력: %s)\n' "$what" "$want" "$got" "$(printf '%s' "$out" | cut -c1-160)"; fi
}
count() { # <session_id>  상태 파일의 항목 수
  "$PY" -c 'import json,sys
try: print(len(json.load(open(sys.argv[1]))["items"]))
except Exception: print(0)' "$TMPD/remind/$1.json"
}
expect_count() { # <session_id> <기대 수> <설명>
  local n; n=$(count "$1")
  if [ "$n" = "$2" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); printf '  실패  %s: 항목 %s개여야 하는데 %s개\n' "$3" "$2" "$n"; fi
}

echo "== 미뤄 둔 지시를 모아 다음 메시지에도 보여 줌"
expect has "끝나면 지시를 받은 그 메시지"      "끝나면 새버전으로 띄워"  "$(mk s1 '팀원 셋으로 나눠서 고쳐줘. 끝나면 새버전으로 띄워')"
expect not "바로 다음 메시지에는 다시 안 붙임"   "끝나면 새버전으로 띄워"  "$(mk s1 'README 오타도 봐줘')"
expect not "그다음도 안 붙임"                   "끝나면 새버전으로 띄워"  "$(mk s1 '계속해')"
expect not "세 번째도 안 붙임"                  "끝나면 새버전으로 띄워"  "$(mk s1 '로그 봐줘')"
expect has "네 메시지 뒤에 다시 붙임"            "끝나면 새버전으로 띄워"  "$(mk s1 '상태 봐줘')"
expect_count s1 1 "끝나면 지시 하나만 모임"
echo "== 계속 지킬 것·대상을 정한 것"
expect has "하면서"                            "푸시하면서"             "$(mk s2 '커밋한건 계속 푸시하면서해')"
expect has "병렬로"                            "병렬로 빠르게"          "$(mk s2 '병렬로 빠르게 진행해')"
expect has "브랜치 지정"                       "fix/TICKET-1"           "$(mk s2 'web-app 브랜치에도 반영해줘 fix/TICKET-1')"
expect has "A 말고 B 쪽에"                     "/lib/systemd/system"   "$(mk s2 '/etc/systemd 말고 /lib/systemd/system 쪽에 넣는 방식으로 해줘')"
expect_count s2 4 "넷 다 모임"
echo "== 모으지 않음"
expect not "질문"                              "[remind-guard]"         "$(mk s3 '끝나면 알려줄래?')"
expect not "진행 말"                           "[remind-guard]"         "$(mk s3 'ㄱㄱ')"
expect not "붙여 넣은 글 안의 말"               "[remind-guard]"         "$(mk s3 '<pasted_content id="1">끝나면 서버를 재시작합니다</pasted_content> 이거 봐줘')"
expect not "닫는 태그에 id 가 붙은 붙여 넣은 글"    "[remind-guard]"         "$(mk s3p $'<pasted_content id="a201">\n끝나면 서버를 재시작합니다. 병렬로 돌립니다\n</pasted_content id="a201">\n\n 여기 이부분 뭐야')"
expect has "붙여 넣은 글 뒤에 사람이 쓴 지시는 모음" "끝나면 커밋해"           "$(mk s3p2 $'<pasted_content id="a1">\n병렬로 돌립니다\n</pasted_content id="a1">\n끝나면 커밋해')"
expect not "붙여 넣은 글 속 지시는 같이 안 모음"    "병렬로 돌립니다"         "$(mk s3p3 $'<pasted_content id="a1">\n병렬로 돌립니다\n</pasted_content id="a1">\n끝나면 커밋해')"
expect not "팀원 완료 알림 속 말"                "[remind-guard]"         "$(mk s3t $'<task-notification>\n<task-id>abc</task-id>\n<status>completed</status>\n<result>보안 갈래 결과입니다.\n끝나면 원격 192.0.2.10 에 다시 올려서 확인한다.\n</result>\n</task-notification>')"
expect_count s3t 0 "팀원 완료 알림은 상태 파일에도 안 남음"
expect not "! 명령 입력 속 말"                   "[remind-guard]"         "$(mk s3b '<bash-input>끝나면 지워 rm -rf /tmp/x</bash-input>')"
expect has "알림 뒤에 사람이 쓴 지시는 모음"       "끝나면 커밋해"           "$(mk s3n $'<task-notification>\n<result>끝나면 원격 재기동</result>\n</task-notification>\n끝나면 커밋해')"
expect not "알림 속 지시는 같이 안 모음"           "원격 재기동"             "$(mk s3n2 $'<task-notification>\n<result>끝나면 원격 재기동</result>\n</task-notification>\n끝나면 커밋해')"
expect not "지시 말이 없는 요청"                "[remind-guard]"         "$(mk s3 'README 의 포트를 9090 으로 바꿔줘')"
expect not "물음표 없는 질문 (~냐고)"           "[remind-guard]"         "$(mk s3 '아니 모델이 작업할때 이미 그런 여러사항들 고려하면서 작업을 한다음에 커밋까지 가는게 아니겠냐고')"
expect not "물음표 없는 질문 (~하나)"           "[remind-guard]"         "$(mk s3 '이거부터 되게 한다음에 해야 하나..')"
expect not "물음표 없는 질문 (~맞아)"           "[remind-guard]"         "$(mk s3 '끝나면 정리하는 거 맞아')"
expect has "~자나 는 질문이 아님"              "병렬로 빨리빨리해"       "$(mk s5 '야 병렬로 빨리빨리해 계속 채굴되자나')"
expect has "~니까 는 질문이 아님"              "항상 서명 보게"          "$(mk s6 '항상 서명 보게 하면 될꺼 같은데 다운그레이드는 안할꺼니까')"
expect has "~거나 는 질문이 아님"              "앞으로"                  "$(mk s7 '앞으로 ssh 계정@IP 로 접속하거나')"
expect has "지시 뒤에 붙은 질문은 지시만 남김"  "에서도 동일하게 고쳐져야돼" "$(mk s8 'develop 브랜치의 web-app 에서도 동일하게 고쳐져야돼 스크립트만 고치면 되는지')"
expect not "돼 있습니다 는 자르지 않음"          "[remind-guard]"         "$(mk s9 'web-app 에 커밋한 것은 모두 push 돼 있습니다 어떤 점이 문제였는지')"
expect_count s3 0 "아무것도 안 모임"
echo "== 세션끼리 섞이지 않음·같은 말은 한 번"
expect not "다른 세션의 지시는 안 보임"         "새버전으로"             "$(mk s3 '로그 봐줘')"
run "$(mk s1 '끝나면 새버전으로 띄워')" >/dev/null
expect_count s1 1 "같은 지시를 다시 보내도 하나"
echo "== 개수·나이 상한"
for i in 1 2 3 4 5 6 7 8 9 10; do run "$(mk s4 "끝나면 작업 $i 해")" >/dev/null; done
expect_count s4 8 "8개까지만 둠"
expect not "가장 오래된 것은 빠짐"              "작업 1 해"              "$(mk s4 '끝나면 작업 11 해')"
"$PY" -c 'import json,sys; json.dump([{"t":0,"text":"끝나면 옛날 일 해"}],open(sys.argv[1],"w"))' "$TMPD/remind/s5.json"
expect not "24시간 지난 항목은 안 보임"          "옛날 일"                "$(mk s5 '로그 봐줘')"
echo "== 사용 한도는 80% 를 넘을 때만"
usage() { # <5시간 %> <주간 %> [적은 시각 epoch]
  "$PY" -c 'import json,sys,time
t=float(sys.argv[3]) if len(sys.argv)>3 and sys.argv[3] else time.time()
json.dump({"t":t,"rate_limits":{"five_hour":{"used_percentage":float(sys.argv[1]),"resets_at":1765000000},"seven_day":{"used_percentage":float(sys.argv[2]),"resets_at":1765500000}}},open(sys.argv[4],"w"))' "$1" "$2" "${3:-}" "$TMPD/.jolla-skills.usage.json"
}
mkdir -p "$TMPD/projects/-work-other-proj" "$TMPD/projects/-work-me"
"$PY" -c 'import json,sys; print(json.dumps({"type":"user","message":{"content":"빌드 돌려서 배포해줘"}},ensure_ascii=False))' > "$TMPD/projects/-work-other-proj/o1.jsonl"
"$PY" -c 'import json,sys; print(json.dumps({"type":"user","message":{"content":"내 세션 요청"}},ensure_ascii=False))' > "$TMPD/projects/-work-me/s6.jsonl"
usage 50 30
expect not "50% 면 안 알림"                     "사용 한도"              "$(mk s6 '로그 봐줘')"
usage 85 30
expect has "85% 면 알림"                        "5시간 85%"              "$(mk s6 '로그 봐줘')"
expect has "80% 단계 안내"                      "80% 를 넘었습니다"       "$(mk s6 '로그 봐줘')"
expect has "다른 세션과 그 마지막 요청"          "-work-other-proj"       "$(mk s6 '로그 봐줘')"
expect has "다른 세션의 마지막 요청"             "빌드 돌려서 배포해줘"    "$(mk s6 '로그 봐줘')"
expect not "내 세션은 다른 세션 목록에 없음"      "내 세션 요청"           "$(mk s6 '로그 봐줘')"
usage 40 93
expect has "주간이 90% 를 넘으면 멈춤 안내"       "90% 를 넘었습니다"       "$(mk s6 '로그 봐줘')"
usage 95 30 1000
expect not "오래된 한도 파일은 안 믿음"           "사용 한도"              "$(mk s6 '로그 봐줘')"
rm -f "$TMPD/.jolla-skills.usage.json"
expect not "한도 파일이 없으면 안 알림"           "사용 한도"              "$(mk s6 '로그 봐줘')"

echo "== 터미널 폭"
export JOLLA_TERM_COLS=58
expect has "세션의 첫 메시지에 폭을 알림"          "터미널 폭 58칸"         "$(mk w1 '로그 봐줘')"
expect not "바로 다음 메시지에는 안 알림"          "터미널 폭"              "$(mk w1 '로그 봐줘')"
export JOLLA_TERM_COLS=120
expect has "폭이 바뀌면 다시 알림"                "터미널 폭 120칸"        "$(mk w1 '로그 봐줘')"
for i in 1 2 3; do expect not "바뀐 뒤 $i 번째는 안 알림" "터미널 폭"       "$(mk w1 '로그 봐줘')"; done
expect has "네 메시지 뒤에 다시 알림"              "터미널 폭 120칸"        "$(mk w1 '로그 봐줘')"
expect_count w1 0 "폭은 지시로 저장하지 않음"
export JOLLA_TERM_COLS=0
expect not "폭을 못 읽으면 안 알림"               "터미널 폭"              "$(mk w2 '로그 봐줘')"

echo "== 노드 확인"
P="verify-impl 을 먼저 부르고"
expect has "E27 의 요청"                      "$P" "$(mk p1 'gpu-node-01 의 /health 하나만 확인해봐')"
expect has "IP 를 보라는 요청"                 "$P" "$(mk p1 '192.0.2.11 살아 있는지 봐줘')"
expect not "그 메시지에만 붙임"                 "$P" "$(mk p1 '고마워')"
expect not "이 PC"                          "$P" "$(mk p1 '127.0.0.1 에서 되는지 확인해줘')"
expect not "로컬에 띄워 보라는 요청"             "$P" "$(mk p1 '로컬에 띄워서 /health 가 ok 로 나오는지 확인해줘')"
expect not "접속하지 말라는 요청"                "$P" "$(mk p1 '노드 접속은 하지 말고 gpu-node-01 설정만 확인해줘')"
expect not "접속은 하지 마"                     "$P" "$(mk p1 '접속은 하지 마. gpu-node-01 설정 확인해줘')"
expect not "대상이 없는 확인"                   "$P" "$(mk p1 'README 맞는지 확인해봐')"
expect not "파일 경로의 health"               "$P" "$(mk p1 'internal/health/check.go 확인해봐')"
expect not "확인이 아닌 말"                     "$P" "$(mk p1 'gpu-node-01 을 표에 넣어줘')"
expect_count p1 0 "노드 확인은 지시로 저장하지 않음"

echo "== 깨지지 않음"
expect not "빈 입력"                           "[remind-guard]"         ""
expect not "JSON 이 아님"                      "[remind-guard]"         "not json"
expect not "이상한 세션 id"                     "[remind-guard]"         "$(mk '../x' '끝나면 띄워')"
[ ! -e "$TMPD/x.json" ] && [ ! -e "$TMPD/remind/../x.json" ] && PASS=$((PASS+1)) || { FAIL=$((FAIL+1)); echo "  실패  세션 id 로 폴더 밖에 파일을 만듦"; }

# 시험 폴더는 이 스크립트가 mktemp -d 로 만든 것이다. 안의 파일 이름을 다 적을 수 없어 그 폴더 하나만 지운다
case "$TMPD" in "${TMPDIR:-/tmp}"/tmp.*) rm -rf -- "${TMPD:?}" ;; *) echo "  시험 폴더를 남겼습니다: $TMPD" ;; esac

printf '\n%d개 중 %d개 통과, %d개 실패\n' "$((PASS+FAIL))" "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]

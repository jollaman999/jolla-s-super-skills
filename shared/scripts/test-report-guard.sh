#!/usr/bin/env bash
# report-guard.py 의 판정을 시험한다. 훅 입력 JSON 을 stdin 으로 넣고 막는지(Claude 에게 additionalContext 로 이어 쓰게 하는지) 보기만 한다.
# 세션을 안 띄우므로 즉시 끝난다. 실제 세션에서 막고 이어 쓰는지는 eval D16 (훅 = report-guard) 이 본다.
#
# usage: shared/scripts/test-report-guard.sh
#   RG=<경로> 를 주면 그 판정기를 시험한다. 판정을 일부러 망가뜨린 사본으로 이 시험이 실패를 잡는지 볼 때 쓴다.
# exit: 0=전부 통과  1=실패 있음  2=python 이 없음
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
HOOK="${RG:-$HERE/report-guard.py}"
PY=""
for _c in python3 python py; do
  command -v "$_c" >/dev/null 2>&1 && "$_c" -c 'import sys' >/dev/null 2>&1 && { PY="$_c"; break; }
done
[ -n "$PY" ] || { echo "python 이 없습니다"; exit 2; }

PASS=0; FAIL=0
export JOLLA_TERM_COLS=0     # 시험을 띄운 터미널의 폭이 판정에 섞이지 않게 한다. 표 시험에서만 폭을 준다
# 훅 입력을 만든다. 글은 인자로 받아 python 이 JSON 으로 감싼다 (따옴표·줄바꿈을 셸에서 이스케이프하지 않는다)
mk() { # <글> [stop_hook_active 0|1] [background_tasks 개수] [transcript 경로]
  "$PY" -c 'import json,sys
t,a,n,tp=sys.argv[1],sys.argv[2]=="1",int(sys.argv[3]),sys.argv[4]
d={"hook_event_name":"Stop","stop_hook_active":a,"background_tasks":[{"id":"t%d"%i,"status":"running"} for i in range(n)]}
if t!="-": d["last_assistant_message"]=t
if tp: d["transcript_path"]=tp
print(json.dumps(d,ensure_ascii=False))' "$1" "${2:-0}" "${3:-0}" "${4:-}"
}
expect() { # <block|pass> <설명> <훅 입력>
  local want="$1" what="$2" out rc got
  out=$(printf '%s' "$3" | "$PY" "$HOOK"); rc=$?
  if [ "$rc" -ne 0 ]; then FAIL=$((FAIL+1)); printf '  실패  %s: 종료 코드 %s\n' "$what" "$rc"; return; fi
  if printf '%s' "$out" | grep -q '"additionalContext": "\[report-guard\]'; then got=block; else got=pass; fi
  if [ "$got" = "$want" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); printf '  실패  %s: %s 여야 하는데 %s\n' "$what" "$want" "$got"; fi
}

ASK='포트 변경 설계입니다.

1. 9090 으로 바꿉니다 (추천)
2. 그대로 둡니다

어느 쪽으로 할까요?'
ASK_AB='넣을지 정할 것이 하나 있습니다.
- a. 넣는다
- b. 넣지 않는다'
DONE='포트를 9090 으로 바꿔 커밋했습니다 (`a1b2c3d`). push 도 끝났습니다.'
MID_QUOTE='사용자가 "이거 할까요?" 라고 물었던 것은 위 표에 정리했습니다.
'"$(printf '%.0s본문 줄입니다. 결정을 묻지 않는 보고입니다.\n' $(seq 1 60))"'
끝났습니다.'

echo "== 결정을 묻는데 끝 줄이 대기 중이 아님"
expect block "할까요? 로 끝남"                       "$(mk "$ASK")"
expect block "a/b 선택지만 있음"                    "$(mk "$ASK_AB")"
echo "== 끝 줄이 대기 중"
expect pass  "대기 중 줄로 끝남"                     "$(mk "$ASK

대기 중: 포트를 바꿀지 (위 1 / 2)")"
expect pass  "대기 중 줄이 굵게·목록 표시를 달고 있음" "$(mk "$ASK

- **대기 중:** 포트를 바꿀지 (위 1 / 2)")"
echo "== 기다리는 것이 없음"
expect pass  "완료 보고"                             "$(mk "$DONE")"
expect pass  "앞부분 인용 속 물음은 끝 부분이 아님"     "$(mk "$MID_QUOTE")"
expect pass  "코드 블록 속 인용의 물음은 묻는 말이 아님" "$(mk "고친 훅을 띄워 본 화면입니다.
\`\`\`
● 포트를 9090 으로 바꿀까요?
  - b. 그대로 둔다
\`\`\`
커밋해서 푸시했습니다.")"
expect pass  "인라인 코드 속 물음은 묻는 말이 아님"    "$(mk "훅은 \`포트를 바꿀까요?\` 같은 끝을 묻는 말로 봅니다. 고쳐서 커밋했습니다.")"
expect block "코드 블록 뒤에 진짜 묻는 말"            "$(mk "\`\`\`
로그
\`\`\`
포트를 9090 으로 바꿀까요?")"
expect pass  "큰따옴표 속 인용의 물음은 묻는 말이 아님"  "$(mk '훅은 응답 끝에 "~라고 하시면" 이 있으면 답을 기다린다고 봅니다. 이 말을 안 쓰겠습니다.')"
expect block "따옴표 밖의 진짜 묻는 말"                  "$(mk '"README" 의 포트를 9090 으로 바꿀까요?')"
expect pass  "나중을 위한 안내 (그날 말씀해 주시면)"    "$(mk '네, 끝났습니다. 12-13 이후에 할 측정이 하나 남아 있습니다. 그날 말씀해 주시면 재서 비교하겠습니다.')"
expect pass  "나중을 위한 안내 (필요하면 알려 주시면)"  "$(mk '커밋하고 푸시했습니다. 나중에 다시 필요하면 알려 주시면 그때 되살리겠습니다.')"
expect block "다음에 할 일을 묻는 말 (다음에 는 나중이 아님)" "$(mk '다 정리했습니다. 다음에 무엇을 할지 말씀해 주시면 바로 하겠습니다.')"
expect block "지금 답을 기다리는 알려 주시면"            "$(mk '두 방안이 있습니다. 어느 쪽으로 할지 알려 주시면 바로 진행하겠습니다.')"
expect block "나중 말이 앞 문장에 있고 이번 문장은 지금 묻는 말" "$(mk '나중에 측정합니다. 지금은 1·2 중 정해 주시면 진행합니다.')"
echo "== 백그라운드 작업"
expect block "결정 질문 없이 백그라운드 작업이 돎"     "$(mk "$DONE" 0 1)"
expect pass  "백그라운드 작업 + 대기 중 줄"           "$(mk "$DONE
대기 중: CI (20분쯤)" 0 1)"
echo "== 백그라운드 작업이면 끝날 시각"
RUN='복사를 진행하고 있습니다. 끝나면 ACL 복원, 서비스 기동 순서로 이어서 하겠습니다.'
expect block "대기 중 줄은 있는데 끝날 시각이 없음"     "$(mk "$RUN
대기 중: 복사가 끝나기를 기다립니다" 0 1)"
expect pass  "남은 시간을 분으로 적음"                 "$(mk "$RUN
대기 중: 복사 (약 30~40분 뒤, 지금 18%)" 0 1)"
expect pass  "끝날 시각을 HH:MM 쯤으로 적음"           "$(mk "$RUN
대기 중: 복사 (15:00 쯤 끝남)" 0 1)"
expect pass  "본문에 끝날 시각이 있음"                 "$(mk "늦어도 15:01 에는 결과가 납니다.
대기 중: VM 시험" 0 1)"
expect block "로그 시각만 있음"                       "$(mk "14:47:28 부터 Listening 이 찍혔습니다.
대기 중: 복사" 0 1)"
expect block "숫자 없는 몇 분"                         "$(mk "$RUN
대기 중: 시험 (몇 분 안에 끝날 것)" 0 1)"
expect block "걸린 시간만 있음"                        "$(mk "빌드가 47분째 돌고 있습니다.
대기 중: 빌드" 0 1)"
expect pass  "모르는 이유를 적음"                      "$(mk "$RUN
대기 중: 복사. 남은 시간은 진행률이 안 찍혀서 알 수 없습니다. 10분 뒤 다시 보겠습니다" 0 1)"
expect pass  "알 수 없는 일은 끝나면 이어서 로 충분"    "$(mk "$DONE
대기 중: 팀원 셋의 조사. 끝나면 이어서 합니다" 0 1)"
expect block "끝나면 이어서 가 본문에만 있음"          "$(mk "복사가 돌고 있습니다. 끝나면 이어서 ACL 을 복원합니다.
대기 중: 복사" 0 1)"
expect pass  "사용자 답만 기다리면 시각 없어도 됨"       "$(mk "$ASK

대기 중: 포트를 바꿀지 (위 1 / 2)")"
expect pass  "백그라운드가 남아도 대기 중 줄이 사용자 선택이면 시각 안 요구" "$(mk "$DONE
대기 중: 1·2 중 어느 쪽으로 할지" 0 1)"
expect pass  "백그라운드가 남아도 ~할지 물음이면 시각 안 요구" "$(mk "$DONE
대기 중: 포트를 바꿀지 (위 1 / 2)" 0 1)"
expect block "사용자 선택과 백그라운드 구현이 한 줄에 있으면 시각 요구" "$(mk "$DONE
대기 중: sqlite 선택(1 파일 유지 / 2 전환), 2번 작업 구현 중" 0 1)"
expect block "번호 목록처럼 보여도 백그라운드 일이면 시각 요구" "$(mk "$RUN
대기 중: K2·P-B 구현, 팀원 둘이 백그라운드에서 돎" 0 1)"
expect block "시험 회차 숫자만 있음"                     "$(mk "$RUN
대기 중: a 줄 D21 3번. 몇 분 안에 끝날 것으로 봅니다" 0 1)"
expect pass  "시각 줄을 붙이게 한 뒤에는 다시 안 막음"    "$(mk "$RUN
대기 중: 복사" 1 1)"

echo "== 터미널 폭에서 오른쪽이 잘리는 표"
# 폭과 결과는 Claude Code 2.1.358 을 그 폭의 tmux 에 띄워 본 것이다 (2026-12-30)
wexpect() { JOLLA_TERM_COLS="$1" expect "$2" "$3 ($1칸)" "$(mk "$4")"; }
T_PATH='| 항목 | 위치 |
|---|---|
| 첫째 | `internal/apply/very/long/path/name_without_break.go:1234` |'
T_MIX='| 항목이름이다 | 위치 | 상태 |
|---|---|---|
| 첫째 항목이름 | `shared/scripts/report-guard.py:168` | 끝남확인함 |'
T_LONG='| # | 항목 | 설명 |
|---|---|---|
| 1 | 첫째 항목 | 왼쪽부터 아주 길게 이어지는 설명이라서 좁은 화면에는 한 줄로 들어가지 않는 문장이고 마지막에 끝 |'
T_KO='| 번호 | 항목이름 | 위치정보 | 심각도값 | 확신정도 | 수정방향 |
|---|---|---|---|---|---|
| 1 | 가나다라 | 마바사아 | 자차카타 | 파하가나 | 다라마끝 |'
T_FOUR='| 열0 | 열1 | 열2 | 열3 |
|---|---|---|---|
| 가 | path/path/path/path/paz | path/path/path/z | 가나다 |'
wexpect 58  block "긴 경로가 든 2열 표"               "$T_PATH"
wexpect 100 pass  "긴 경로가 든 2열 표"               "$T_PATH"
wexpect 58  block "경로와 한글이 섞인 3열 표"          "$T_MIX"
wexpect 58  pass  "긴 문장은 줄바꿈됨"                 "$T_LONG"
wexpect 58  pass  "한글만 든 6열 표는 낱말 안에서도 끊김" "$T_KO"
wexpect 62  block "영문 낱말 둘이 든 4열 표"           "$T_FOUR"
wexpect 66  pass  "영문 낱말 둘이 든 4열 표"           "$T_FOUR"
wexpect 58  pass  "코드 블록 안의 표는 안 봄"           "$(printf '```\n%s\n```\n' "$T_PATH")"
wexpect 0   pass  "폭을 못 읽으면 안 봄"               "$T_PATH"
JOLLA_TERM_COLS=58 expect pass "다시 낸 뒤에는 안 막음" "$(mk "$T_PATH" 1)"
out=$(JOLLA_TERM_COLS=58 "$PY" "$HOOK" <<<"$(mk "$T_PATH

포트를 바꿀까요?")")
case "$out" in *잘려*"대기 중"*) PASS=$((PASS+1)) ;; *) FAIL=$((FAIL+1)); echo "  실패  표와 대기 중 줄이 같이 걸리면 둘 다 알려야 함: $out" ;; esac

echo "== 다시 막지 않음·깨지지 않음"
expect pass  "stop_hook_active 면 다시 막지 않음"     "$(mk "$ASK" 1)"
expect pass  "빈 입력"                               ""
expect pass  "JSON 이 아님"                          "not json"
expect pass  "응답 글이 없음"                         "$(mk "-")"

echo "== last_assistant_message 가 없으면 기록 파일에서 읽음"
TMPD=$(mktemp -d)
TR="${TMPD:?}/t.jsonl"
"$PY" -c 'import json,sys
print(json.dumps({"type":"user","message":{"content":"포트 바꿔줘"}},ensure_ascii=False))
print(json.dumps({"type":"assistant","message":{"content":[{"type":"text","text":sys.argv[1]}]}},ensure_ascii=False))' "$ASK" > "$TR"
expect block "기록 파일의 마지막 글이 결정 질문"        "$(mk "-" 0 0 "$TR")"
rm -f "${TR:?}"; rmdir "${TMPD:?}"

printf '\n%d개 중 %d개 통과, %d개 실패\n' "$((PASS+FAIL))" "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]

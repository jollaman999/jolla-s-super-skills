#!/usr/bin/env bash
# usage-tap.py 를 시험한다. 임시 설정 폴더에서 statusLine 을 감싸고, 상태줄로 불렀을 때
# 한도를 파일에 적는지, 원래 상태줄 출력이 그대로 나오는지, 되돌리면 원래 설정으로 돌아오는지 본다.
#
# usage: shared/scripts/test-usage-tap.sh
#   UT=<경로> 를 주면 그 판을 시험한다.
# exit: 0=전부 통과  1=실패 있음  2=python 이 없음
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
TAP="${UT:-$HERE/usage-tap.py}"
PY=""
for _c in python3 python py; do
  command -v "$_c" >/dev/null 2>&1 && "$_c" -c 'import sys' >/dev/null 2>&1 && { PY="$_c"; break; }
done
[ -n "$PY" ] || { echo "python 이 없습니다"; exit 2; }

TMPD=$(mktemp -d)
export CLAUDE_CONFIG_DIR="${TMPD:?}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); printf '  실패  %s\n' "$1"; }
jget() { "$PY" -c 'import json,sys
d=json.load(open(sys.argv[1]))
for k in sys.argv[2].split("."):
    d=d.get(k) if isinstance(d,dict) else None
print(json.dumps(d,ensure_ascii=False))' "$1" "$2" 2>/dev/null; }
INPUT='{"model":{"id":"x"},"rate_limits":{"five_hour":{"used_percentage":64.5,"resets_at":1765000000},"seven_day":{"used_percentage":38,"resets_at":1765500000}}}'

echo "== 감싸기"
printf '{"statusLine":{"type":"command","command":"cat >/dev/null; echo ORIG-LINE","padding":1},"theme":"dark"}' > "$TMPD/settings.json"
"$PY" "$TAP" --wrap >/dev/null
jget "$TMPD/settings.json" statusLine.command | grep -q usage-tap.py && ok || bad "statusLine 이 감싸개로 안 바뀜"
[ "$(jget "$TMPD/settings.json" statusLine.padding)" = "1" ] && ok || bad "statusLine 의 다른 키(padding)를 잃음"
[ "$(jget "$TMPD/settings.json" theme)" = '"dark"' ] && ok || bad "settings.json 의 다른 설정을 잃음"
grep -q 'ORIG-LINE' "$TMPD/.jolla-skills.statusline-orig.json" && ok || bad "원래 statusLine 을 저장 안 함"
"$PY" "$TAP" --wrap | grep -q '이미' && ok || bad "두 번 감싸면 이미 감쌌다고 해야 함"

echo "== 상태줄로 불림"
out=$(printf '%s' "$INPUT" | "$PY" "$TAP"); rc=$?
[ "$out" = "ORIG-LINE" ] && ok || bad "원래 상태줄 출력이 그대로 안 나옴: $out"
[ "$rc" -eq 0 ] && ok || bad "종료 코드 $rc"
[ "$(jget "$TMPD/.jolla-skills.usage.json" rate_limits.five_hour.used_percentage)" = "64.5" ] && ok || bad "5시간 한도를 안 적음"
[ "$(jget "$TMPD/.jolla-skills.usage.json" rate_limits.seven_day.used_percentage)" = "38" ] && ok || bad "주간 한도를 안 적음"
out=$(printf 'not json' | "$PY" "$TAP")
[ "$out" = "ORIG-LINE" ] && ok || bad "입력이 JSON 이 아니어도 원래 상태줄은 나와야 함: $out"

echo "== 되돌리기"
"$PY" "$TAP" --unwrap >/dev/null
[ "$(jget "$TMPD/settings.json" statusLine.command)" = '"cat >/dev/null; echo ORIG-LINE"' ] && ok || bad "원래 statusLine 으로 안 돌아옴"
[ ! -e "$TMPD/.jolla-skills.statusline-orig.json" ] && ok || bad "되돌린 뒤 저장 파일이 남음"

echo "== 원래 상태줄이 없던 경우"
printf '{"theme":"dark"}' > "$TMPD/settings.json"
"$PY" "$TAP" --wrap >/dev/null
out=$(printf '%s' "$INPUT" | "$PY" "$TAP")
[ -z "$out" ] && ok || bad "원래 상태줄이 없으면 아무것도 안 내야 함: $out"
"$PY" "$TAP" --unwrap >/dev/null
[ "$(jget "$TMPD/settings.json" statusLine)" = "null" ] && ok || bad "되돌리면 statusLine 이 없어야 함"

case "$TMPD" in "${TMPDIR:-/tmp}"/tmp.*) rm -rf -- "${TMPD:?}" ;; *) echo "  시험 폴더를 남겼습니다: $TMPD" ;; esac
printf '\n%d개 중 %d개 통과, %d개 실패\n' "$((PASS+FAIL))" "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]

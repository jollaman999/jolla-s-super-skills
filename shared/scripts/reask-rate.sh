#!/usr/bin/env bash
# 보고가 전할 것을 못 전해서 사용자가 되물은 비율을 지난 세션 기록에서 잰다.
# 보고 규칙이나 보고용 훅을 바꾸기 전후로 돌려, 실제로 쓰면서 되묻는 일이 줄었는지 본다.
#
# usage: reask-rate.sh [옵션]
#   -s, --since <날짜>    YYYY-MM-DD 이후 (기본: 14일 전)
#   -u, --until <날짜>    YYYY-MM-DD 까지 (그날 포함)
#   -p, --project <조각>  프로젝트 디렉터리 이름 부분일치 (여러 번 가능). 기본 전부
#       --model <모델>    분류에 쓸 모델 (기본 sonnet)
#       --jobs <n>        분류를 동시에 몇 묶음 돌릴지 (기본 6)
#       --out <폴더>      결과를 둘 곳 (기본 $CLAUDE_CONFIG_DIR/reask/<날짜-시각>)
#       --gold <파일>     사람이 매긴 정답과 맞춰 분류기가 얼마나 맞는지 낸다
#                         (기본 $CLAUDE_CONFIG_DIR/reask/gold.jsonl, 있으면 씀)
#       --dry-run         분류는 안 하고 몇 쌍을 볼지만 낸다
#
# 하는 일:
#   1. 세션 기록에서 "Claude 의 응답 → 바로 다음 사용자 메시지" 쌍을 뽑는다.
#      응답은 사용자가 화면에서 먼저 보는 앞 세 줄과 끝 세 줄만 쓴다.
#   2. 묶음마다 claude -p 로 분류한다. 다음 메시지가 응답이 전했어야 할 것을 못 전해서 나온 것인지 본다:
#      status(끝났는지·남은 것·언제 끝나는지) / decision(결론) / missing(위치·링크·이유 같은 사실) /
#      undefined(처음 쓴 말·앞 턴의 번호) / concept(못 알아들음·그림) / contradiction(앞말과 다름) /
#      wrong(사실·판단이 틀림, 전달 문제가 아님) / none
#   3. 갈래별 건수와 비율, 프로젝트별 건수, 갈래마다 예를 낸다.
#   같은 세션에서 같은 지시를 다시 보낸 건수도 낸다. 이것은 모델을 안 부르므로 --dry-run 에서도 나온다.
#
# 결과 폴더: pairs.json(뽑은 쌍), labels.json(분류), summary.txt(이 화면에 낸 것), raw-*.txt(분류기 응답 원문)
#   대화 원문이 들어가므로 repo 에 두지 않는다. 기본 위치가 설정 폴더 아래인 이유다.
# 정답 파일: 한 줄에 {"sess": 세션 id 앞 8자, "ts": "YYYY-MM-DDTHH:MM", "u": 사용자 메시지 앞 40자, "miss": 0|1}
#   분류기는 다음 메시지를 보고 짐작하므로 틀린다. 정답과 맞춰 본 정밀도(되물음이라고 한 것 중 맞은 비율)를
#   같이 내야 숫자를 읽을 수 있다. 2026-12-06 표본 45건에서 첫 분류 지시문은 정밀도 약 68% 였다.
#
# env: CLAUDE_CONFIG_DIR (기본 $HOME/.claude)
# exit: 0=끝남  1=다시 물어도 분류 못 한 쌍이 있음  2=python·claude 가 없음, 기록 폴더 없음, 사용법 오류
set -uo pipefail

CFG="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
SINCE=""; UNTIL=""; PROJ=(); MODEL=sonnet; JOBS=6; OUT=""; GOLD=""; DRY=0
usage() { sed -n '4,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
while [ $# -gt 0 ]; do
  case "$1" in
    -s|--since)   SINCE="${2:-}"; shift ;;
    -u|--until)   UNTIL="${2:-}"; shift ;;
    -p|--project) PROJ+=("${2:-}"); shift ;;
    --model)      MODEL="${2:-}"; shift ;;
    --jobs)       JOBS="${2:-}"; shift ;;
    --out)        OUT="${2:-}"; shift ;;
    --gold)       GOLD="${2:-}"; shift ;;
    --dry-run)    DRY=1 ;;
    -h|--help)    usage; exit 0 ;;
    *) echo "모르는 옵션: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done
case "$JOBS" in ''|*[!0-9]*) echo "--jobs 는 숫자입니다" >&2; exit 2 ;; esac

PY=""
for _c in python3 python py; do
  command -v "$_c" >/dev/null 2>&1 && "$_c" -c 'import sys' >/dev/null 2>&1 && { PY="$_c"; break; }
done
[ -n "$PY" ] || { echo "python 이 없습니다" >&2; exit 2; }
[ "$DRY" -eq 1 ] || command -v claude >/dev/null 2>&1 || { echo "claude 가 PATH 에 없습니다" >&2; exit 2; }
[ -d "$CFG/projects" ] || { echo "세션 기록 폴더가 없습니다: $CFG/projects" >&2; exit 2; }
[ -n "$OUT" ] || OUT="$CFG/reask/$(date +%Y%m%d-%H%M)"
[ -n "$GOLD" ] || { [ -f "$CFG/reask/gold.jsonl" ] && GOLD="$CFG/reask/gold.jsonl"; }
[ "$DRY" -eq 1 ] || { mkdir -p "$OUT" && chmod 700 "$OUT"; } || { echo "결과 폴더를 못 만듭니다: $OUT" >&2; exit 2; }

PROJS=$(printf '%s\n' "${PROJ[@]:-}")
export RR_CFG="$CFG" RR_SINCE="$SINCE" RR_UNTIL="$UNTIL" RR_PROJS="$PROJS" RR_MODEL="$MODEL" \
       RR_JOBS="$JOBS" RR_OUT="$OUT" RR_GOLD="$GOLD" RR_DRY="$DRY"
exec "$PY" -c '
import collections, concurrent.futures as cf, datetime as dt, glob, json, os, re, subprocess, sys

cfg = os.environ["RR_CFG"]; out = os.environ["RR_OUT"]; dry = os.environ["RR_DRY"] == "1"
since = os.environ["RR_SINCE"] or (dt.date.today() - dt.timedelta(days=14)).isoformat()
until = os.environ["RR_UNTIL"] or "9999-12-31"
projs = [p for p in os.environ["RR_PROJS"].splitlines() if p]
model = os.environ["RR_MODEL"]; jobs = max(1, int(os.environ["RR_JOBS"]))
gold_path = os.environ["RR_GOLD"]
B = 80

# 사람 말이 아닌 user 기록: 도구 결과, 명령 출력, 시스템 알림, 대화가 길어져 요약하고 이어 붙인 첫 메시지
SKIP = ("<command", "<local-command", "<system-reminder", "<task-notification", "Caveat:",
        "This session is being continued", "[Request interrupted")

def view(text):
    lines = [l for l in text.split("\n") if l.strip()]
    v = lines[:3] + (["…"] + lines[-3:] if len(lines) > 6 else lines[3:])
    return "\n".join(v)[:700]

pairs = []
for f in sorted(glob.glob(os.path.join(cfg, "projects", "*", "*.jsonl"))):
    proj = os.path.basename(os.path.dirname(f))
    if projs and not any(p in proj for p in projs):
        continue
    last = None
    try:
        fh = open(f, encoding="utf-8", errors="replace")
    except OSError:
        continue
    with fh:
        for line in fh:
            try:
                e = json.loads(line)
            except ValueError:
                continue
            if e.get("isSidechain"):
                continue
            ts = (e.get("timestamp") or "")[:16]
            m = e.get("message") or {}
            c = m.get("content")
            if e.get("type") == "assistant" and isinstance(c, list):
                t = "\n".join(x.get("text", "") for x in c if isinstance(x, dict) and x.get("type") == "text").strip()
                if t:
                    last = t
            elif e.get("type") == "user" and not e.get("isMeta"):
                if isinstance(c, str):
                    u = c
                elif isinstance(c, list):
                    if any(isinstance(x, dict) and x.get("type") == "tool_result" for x in c):
                        continue
                    u = "\n".join(x.get("text", "") for x in c if isinstance(x, dict) and x.get("type") == "text")
                else:
                    continue
                u = u.strip()
                if not u or u.startswith(SKIP):
                    continue
                if last and since <= ts[:10] <= until:
                    pairs.append(dict(proj=proj, sess=os.path.basename(f)[:8], ts=ts, a=view(last), u=u[:300]))
                last = None
# 이어 연 세션(--resume)의 기록 파일은 앞 대화를 그대로 다시 담는다. 시각과 사용자 메시지가 같은 쌍은 하나로 센다.
# 정답 표본은 세션 id 로 짝을 맞추므로, 버린 쪽의 키도 남긴 쌍을 가리키게 둔다 (alias).
seen, uniq, alias = {}, [], {}
for p in pairs:
    k = (p["ts"], p["u"])
    if k in seen:
        alias[(p["sess"], p["ts"], p["u"][:40])] = seen[k]
        continue
    seen[k] = p
    uniq.append(p)
dup = len(pairs) - len(uniq)
pairs = uniq
pairs.sort(key=lambda x: x["ts"])
for i, p in enumerate(pairs):
    p["i"] = i
nsess = len({p["sess"] for p in pairs})
shown_until = os.environ["RR_UNTIL"] or "지금"
print(f"기간 {since} ~ {shown_until}, 세션 {nsess}개, 응답-다음 메시지 {len(pairs)}쌍"
      + (f" (이어 연 세션에 겹친 {dup}쌍은 뺌)" if dup else ""))

# 같은 지시를 다시 보낸 경우. 미뤄 둔 지시("끝나면 ~해")를 잊으면 사용자가 같은 말을 또 보낸다 (remind-guard 가 줄이려는 것).
# 같은 세션에서 15메시지 안에 앞 120자가 70% 넘게 같은 메시지가 다시 오면 한 번으로 센다. 모델을 부르지 않는다.
# 연결이 끊겨 같은 말을 다시 보낸 것도 섞이므로 예를 같이 낸다.
import difflib
SHORT = re.compile(r"^(?:ㄱ+|ㅇ+|ㅇㅋ|계속\s*(?:해|진행해?)?|진행해?|\d+|[a-c]|끝\s*\??|푸시해|ok|오키)$", re.I)
by_sess = collections.defaultdict(list)
for p in pairs:
    by_sess[p["sess"]].append(p)
repeats = []
for xs in by_sess.values():
    us = [re.sub(r"\s+", " ", x["u"]).strip() for x in xs]
    for a, ua in enumerate(us):
        if len(ua) < 8 or SHORT.match(ua) or ua.startswith("<pasted_content"):
            continue
        for b in range(a + 1, min(a + 16, len(us))):
            if len(us[b]) >= 8 and difflib.SequenceMatcher(None, ua[:120], us[b][:120]).ratio() > 0.7:
                repeats.append((xs[a], xs[b]))
                break
print(f"같은 지시를 다시 보낸 경우: {len(repeats)}건 (응답-다음 메시지 {len(pairs)}쌍 중)")
for x, y in repeats[:5]:
    xt, xu, yt, yu = x["ts"][5:], x["u"][:40], y["ts"][5:], y["u"][:40]
    print(f"  {xt} \"{xu}\" -> {yt} \"{yu}\"")
if dry or not pairs:
    sys.exit(0)

PROMPT = """아래 JSON 배열의 각 항목은 Claude 가 사용자에게 낸 응답(a, 사용자가 화면에서 보는 앞 세 줄과 끝 세 줄)과 그 바로 다음 사용자 메시지(u)다.
u 가 "a 가 전했어야 할 것을 전하지 못해서" 나온 메시지인지 가려 라벨 하나를 붙여라.
a 가 그 내용을 이미 분명히 말했거나, u 가 새 주제·새 요청이거나, a 를 다 이해한 뒤 더 깊이 들어가는 질문이면 none 이다.
- none: 새 요청, 진행 지시, 선택지 답, 새 주제의 질문, 더 깊이 들어가는 질문, 보고와 무관한 말
- status: a 가 맡긴 일 전체가 끝났는지, 어디까지 됐는지, 남은 게 뭔지, 언제 끝나는지를 분명히 말하지 않아서 그걸 묻는다
- decision: a 의 결론(해야 하나, 맞나, 그래서 무엇을 하겠다는 건가)이 흐려서 다시 확인한다
- missing: a 가 줬어야 할 사실(위치, 링크, 이유, 무엇을 했는지)을 묻는다
- undefined: a 에 나온 말·번호·표·약어가 뭔지 묻는다
- concept: 설명을 못 알아들었다, 그림으로 보여 달라
- contradiction: 앞서 한 말과 다르다고 짚는다
- wrong: a 의 내용이 틀렸다고 지적한다 (전달이 아니라 사실·판단 오류)
애매하면 none. 출력은 JSON 배열 하나만: [{"i":번호,"l":"라벨"}, ...]. 다른 글은 쓰지 마라.
"""
TOOLS = "Bash,Edit,Write,Read,Glob,Grep,WebFetch,WebSearch,Task"

def ask(batch, tag):
    # 분류기 응답 원문을 남긴다. 일부만 돌아온 이유를 나중에 볼 수 있게 한다.
    body = json.dumps([dict(i=p["i"], a=p["a"], u=p["u"]) for p in batch], ensure_ascii=False)
    try:
        r = subprocess.run(["claude", "-p", "--model", model, "--disallowedTools", TOOLS],
                           input=PROMPT + "\n" + body, capture_output=True, text=True, timeout=600,
                           cwd=out)
        raw = r.stdout
    except Exception as e:
        raw = f"(실행 실패: {e})"
    open(os.path.join(out, f"raw-{tag}.txt"), "w").write(raw)
    want = {p["i"] for p in batch}
    try:
        m = re.search(r"\[.*\]", raw, re.S)
        got = {int(x["i"]): str(x["l"]) for x in json.loads(m.group(0))}
    except Exception:
        got = {}
    return {i: l for i, l in got.items() if i in want}

def classify(job):
    # 받은 개수가 묶음보다 적으면 빠진 쌍만 한 번 다시 묻는다. 그래도 빠진 쌍은 분류 못 함으로 센다.
    # 예전에는 받은 것만 성공으로 세서, 80쌍 중 9쌍만 돌아온 묶음도 실패 없이 넘어갔다 (2026-12-09).
    k, batch = job
    got = ask(batch, f"{k}")
    rest = [p for p in batch if p["i"] not in got]
    if rest:
        got.update(ask(rest, f"{k}-retry"))
    return got, len(batch) - len(got)

labels, failed = {}, 0
batches = [pairs[k:k + B] for k in range(0, len(pairs), B)]
with cf.ThreadPoolExecutor(max_workers=jobs) as ex:
    for res, miss_n in ex.map(classify, enumerate(batches)):
        labels.update(res)
        failed += miss_n

MISS = ("status", "decision", "missing", "undefined", "concept", "contradiction")
lines = []
say = lambda s="": lines.append(s)
n = len(labels)
say(f"분류됨 {n}/{len(pairs)}쌍" + (f", 다시 물어도 분류 못 한 쌍 {failed}개 (분류기 원문: raw-*.txt)" if failed else ""))
if n:
    cnt = collections.Counter(labels.values())
    miss = sum(cnt[k] for k in MISS)
    say(f"전달 실패로 분류: {miss}건 ({miss / n:.1%})  - 분류기가 낸 그대로다. 아래 정밀도로 읽는다")
    for k in MISS + ("wrong", "none"):
        say(f"  {k:13} {cnt.get(k, 0):5}  {cnt.get(k, 0) / n:6.1%}")
    by = {p["i"]: p for p in pairs}
    pc = collections.Counter(by[i]["proj"] for i, l in labels.items() if l in MISS)
    say("프로젝트별 전달 실패: " + ", ".join(f"{k} {v}" for k, v in pc.most_common(8)))
    if gold_path and os.path.isfile(gold_path):
        key = lambda d: (d["sess"], d["ts"], d["u"][:40])
        idx = {key(p): p["i"] for p in pairs}
        idx.update({k: p["i"] for k, p in alias.items()})
        tp = fp = fn = tn = 0
        for ln in open(gold_path, encoding="utf-8"):
            try:
                g = json.loads(ln)
            except ValueError:
                continue
            i = idx.get(key(g))
            if i is None or i not in labels:
                continue
            pred = labels[i] in MISS
            tp += pred and g["miss"] == 1; fp += pred and g["miss"] == 0
            fn += (not pred) and g["miss"] == 1; tn += (not pred) and g["miss"] == 0
        m = tp + fp + fn + tn
        if m:
            prec = f"{tp / (tp + fp):.0%}" if tp + fp else "-"
            rec = f"{tp / (tp + fn):.0%}" if tp + fn else "-"
            say(f"정답 표본 {m}건과 맞춤: 정밀도 {prec} (되물음이라 한 {tp + fp}건 중 맞음 {tp}), "
                f"재현율 {rec} (실제 되물음 {tp + fn}건 중 잡음 {tp})")
            if tp + fp:
                say(f"  정밀도를 곱한 추정 전달 실패: 약 {miss * tp / (tp + fp):.0f}건 ({miss * tp / (tp + fp) / n:.1%})")
        else:
            say("정답 표본이 이번 기간의 쌍과 하나도 안 겹칩니다. 정밀도를 못 냈습니다")
    else:
        say("정답 표본이 없어 정밀도를 못 냈습니다 (--gold)")
    for k in MISS:
        xs = [by[i] for i, l in labels.items() if l == k][:3]
        if xs:
            say(f"[{k}]")
            for x in xs:
                say("  응답: " + x["a"].split("\n")[0][:90])
                say("  다음: " + x["u"].replace("\n", " ")[:90])
print("\n".join(lines))
json.dump(pairs, open(os.path.join(out, "pairs.json"), "w"), ensure_ascii=False)
json.dump({str(k): v for k, v in labels.items()}, open(os.path.join(out, "labels.json"), "w"))
open(os.path.join(out, "summary.txt"), "w").write("\n".join(lines) + "\n")
print(f"결과: {out}")
sys.exit(1 if failed else 0)
'

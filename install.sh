#!/usr/bin/env bash
# 이 repo 를 Claude Code 가 읽는 위치에 건다. 클론 위치는 어디든 상관없다.
#
# 설치 범위
#   전역     : ~/.claude       - 모든 프로젝트에 적용된다
#   프로젝트 : <dir>/.claude   - 그 프로젝트에서만 적용된다
#
# usage: install.sh [--global | --project <dir>] [--copy] [--force] [--dry-run] [--uninstall] [--check] [--yes] [--hook <이름>] [--refresh-hooks]
#   --global      : 전역 설치. CLAUDE_CONFIG_DIR 가 있으면 그쪽을 쓴다
#   --project DIR : 그 프로젝트 안에만 설치한다 (DIR/.claude)
#   --copy        : 심볼릭 링크 대신 복사한다. 링크를 못 만드는 환경용
#   --force       : 이미 있는 일반 파일/디렉터리를 <이름>.bak.<날짜> 로 옮기고 덮어쓴다
#   --check       : 환경과 설치 상태를 보고 끝낸다. 아무것도 안 바꾼다
#   --dry-run     : 무엇을 할지만 출력하고 아무것도 안 바꾼다
#   --uninstall   : 이 스크립트가 설치한 것만 지운다 (남의 파일은 안 건드린다)
#   --yes         : 물어보지 않고 기본값(전역·링크)으로 진행한다. 묻는 훅은 건너뛴다
#   --hook NAME   : 그 훅(lang-guard, until-guard, kill-guard, report-guard, default-guard, remind-guard)은 묻지 않고 건다. 여러 번 줄 수 있다. --yes 와 같이 쓴다
#   --refresh-hooks : 설치는 다시 하지 않고 훅만 맞춘다. 걸린 훅은 지금 판의 명령으로 고쳐 쓰고,
#                   안 걸렸고 아직 안 물어본 훅은 "새 훅:" 줄로 알리기만 한다. 자동 업데이트(self-update.sh)가 당긴 뒤 부른다
#
# 범위를 안 주고 터미널에서 실행하면 물어본다. 파이프나 CI 에서는 전역으로 간다.
#
# exit: 0=정상  1=충돌 또는 링크 실패로 중단  2=사용법 오류
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
CFG="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
MANIFEST_NAME=".jolla-skills.manifest"

# python 은 settings.json 을 안전하게 병합할 때 쓴다. preflight 가 돌기 전에도
# 필요해서(해제 경로) 여기서 한 번 정한다.
PY=""
for _c in python3 python py; do
  command -v "$_c" >/dev/null 2>&1 && "$_c" -c 'import sys' >/dev/null 2>&1 && { PY="$_c"; break; }
done
# Windows(Git Bash)에는 python 이 없을 수 있다. 거기서는 PowerShell 이 항상 있다.
PS=""
[ -n "$PY" ] || for _c in powershell.exe pwsh.exe pwsh; do
  command -v "$_c" >/dev/null 2>&1 && { PS="$_c"; break; }
done

SCOPE=""; PROJDIR=""; MODE=""
FORCE=0; DRY=0; UNINSTALL=0; YES=0; CHECK=0; HOOKS=" "; REFRESH=0

usage() {
  sed -n '3,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
  case "$1" in
    --global)     SCOPE=global ;;
    --project)    shift; PROJDIR="${1:-}"; [ -n "$PROJDIR" ] || { usage >&2; exit 2; }; SCOPE=project ;;
    --project=*)  PROJDIR="${1#--project=}"; SCOPE=project ;;
    --copy)       MODE=copy ;;
    --force)      FORCE=1 ;;
    --dry-run)    DRY=1 ;;
    --uninstall)  UNINSTALL=1 ;;
    --check)      CHECK=1 ;;
    --refresh-hooks) REFRESH=1 ;;
    --yes|-y)     YES=1 ;;
    --hook)       shift; case "${1:-}" in lang-guard|until-guard|kill-guard|report-guard|default-guard|remind-guard) HOOKS="$HOOKS$1 " ;; *) echo "모르는 훅: ${1:-} (lang-guard, until-guard, kill-guard, report-guard, default-guard, remind-guard)" >&2; exit 2 ;; esac ;;
    -h|--help)    usage; exit 0 ;;
    *) echo "모르는 인자: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

STAMP=$(date +%Y%m%d-%H%M%S)
CONFLICT=0
say(){ printf '%s\n' "$*"; }
run(){ [ "$DRY" -eq 1 ] && { say "    (dry-run) $*"; return 0; }; "$@"; }
ask(){ [ -t 0 ] && [ "$YES" -eq 0 ]; }

is_windows() { case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) return 0 ;; *) return 1 ;; esac; }

# --- 사전 점검 ---
# 설치 전에 이 환경에서 실행될 수 있는지 본다. 아무것도 바꾸지 않는다.
# Windows 에서 "왜 안 되지" 를 검증 도중에 알게 되는 것을 막기 위한 것이다.
PF_FAIL=0; PF_WARN=0
pf_ok()   { say "  [ok]   $*"; }
pf_warn() { say "  [주의] $*"; PF_WARN=$((PF_WARN+1)); }
pf_bad()  { say "  [없음] $*"; PF_FAIL=$((PF_FAIL+1)); }
have() { command -v "$1" >/dev/null 2>&1; }

# 있다는 것과 실행되는 것은 다르다. PATH 에 스텁이 놓여 있는 경우가 실제로 있다.
runs() { # <명령> - 실제로 실행되는지
  case "$1" in
    sed)     printf 'x' | sed 's/x/y/' >/dev/null 2>&1 ;;
    grep)    printf 'x\n' | grep -q x 2>/dev/null ;;
    awk)     printf 'x\n' | awk '{print}' >/dev/null 2>&1 ;;
    find)    find . -maxdepth 0 >/dev/null 2>&1 ;;
    ssh)     ssh -V >/dev/null 2>&1 ;;
    sshpass) case "$(sshpass -h 2>&1)" in *"Usage: sshpass"*) ;; *) return 1 ;; esac ;;  # winget 판 sshpass-win32 에는 -V 가 없다
    ip)      ip -V >/dev/null 2>&1 ;;
    *)       "$1" --version >/dev/null 2>&1 ;;
  esac
}
usable() { have "$1" && runs "$1"; }

preflight() {
  local OS ENVNAME H SSHBIN CRLF f c
  OS=$(uname -s 2>/dev/null || echo unknown)
  case "$OS" in
    MINGW*|MSYS*) ENVNAME="Windows (Git Bash)" ;;
    CYGWIN*)      ENVNAME="Windows (Cygwin)" ;;
    Linux*)       if grep -qi microsoft /proc/version 2>/dev/null; then ENVNAME="WSL"; else ENVNAME="Linux"; fi ;;
    Darwin*)      ENVNAME="macOS" ;;
    *)            ENVNAME="$OS" ;;
  esac
  say "환경: $ENVNAME  ($OS)"
  case "$OS" in
    CYGWIN*) pf_warn "Cygwin 은 Claude Code 의 지원 셸이 아닙니다 (Git Bash 또는 PowerShell). Git Bash 를 쓰세요" ;;
  esac
  say "bash: ${BASH_VERSION:-?}"
  say "repo: $REPO"
  say

  say "[필수]"
  for c in bash awk sed grep find git; do
    if   usable "$c"; then pf_ok "$c"
    elif have "$c";   then pf_bad "$c - PATH 에 있지만 실행되지 않습니다 ($(command -v "$c"))"
    else                   pf_bad "$c"
    fi
  done

  say
  say "[검증에 필요]"
  usable ssh  && pf_ok "ssh   ($(command -v ssh))"  || pf_bad "ssh   - Windows 는 Git for Windows 설치 필요"
  usable curl && pf_ok "curl  ($(command -v curl))" || pf_bad "curl  - Windows 는 Git for Windows 또는 내장 curl 필요"
  if usable timeout || usable gtimeout; then pf_ok "timeout"; else pf_warn "timeout 없음 - 스크립트 내장 워치독으로 대신합니다"; fi
  if usable sshpass && is_windows && ! sshpass -V >/dev/null 2>&1; then
    # sshpass-win32 는 Git Bash 의 ssh 와 물리지 않아 스크립트가 Windows OpenSSH 를 골라 쓴다
    if [ -f /c/Windows/System32/OpenSSH/ssh.exe ]; then
      pf_ok "sshpass (sshpass-win32, 비밀번호 SSH 는 Windows OpenSSH 로 접속)"
    else
      pf_warn "sshpass-win32 는 있지만 Windows OpenSSH(C:\\Windows\\System32\\OpenSSH\\ssh.exe)가 없습니다 - 설정 > 시스템 > 선택적 기능에서 OpenSSH 클라이언트를 켜세요"
    fi
  elif usable sshpass; then pf_ok "sshpass (비밀번호 SSH 가능)"
  elif is_windows; then
    pf_warn "sshpass 없음 - Windows 는 SSH 키(VH_KEY)가 기본입니다. 비밀번호가 꼭 필요하면:"
    say "         winget install -e --id xhcoding.sshpass-win32"
    say "         비밀번호 접속은 Git Bash 의 ssh 대신 Windows OpenSSH(선택적 기능의 OpenSSH 클라이언트)로 나갑니다"
  else pf_warn "sshpass 없음 - 비밀번호 SSH 를 못 씁니다. SSH 키(VH_KEY)를 쓰세요"; fi
  if usable ip; then pf_ok "ip (접속 실패 시 VPN egress 진단 가능)"
  else pf_warn "ip 없음 - 접속 실패 시 VPN egress 진단이 생략됩니다. Windows 에는 iproute2 포트가 없습니다"; fi
  if usable docker; then pf_ok "docker"; else pf_warn "docker 없음 - 컨테이너 헬스 체크를 못 합니다"; fi

  # Git Bash 에서 Windows 내장 OpenSSH 가 먼저 잡히면 /dev/null 같은 POSIX 경로가 안 넘어간다
  if is_windows; then
    SSHBIN=$(command -v ssh 2>/dev/null || echo "")
    case "$SSHBIN" in
      /c/Windows/*|/C/Windows/*) pf_warn "ssh 가 Windows 내장 OpenSSH 입니다 ($SSHBIN). Git Bash 의 /usr/bin/ssh 가 먼저 오게 PATH 를 조정하세요" ;;
    esac
  fi

  say
  say "[해시·JSON]"
  H=""
  for c in md5sum sha1sum shasum cksum; do
    have "$c" && printf 'x' | "$c" >/dev/null 2>&1 && { H="$c"; break; }
  done
  [ -n "$H" ] && pf_ok "해시 도구: $H (snapshot.sh 용)" || pf_bad "md5sum/sha1sum/shasum/cksum 이 전부 없거나 실행되지 않습니다"
  # 탐지는 이 파일 맨 위에서 한 번만 한다. 여기서 또 찾으면 두 값이 어긋난다.
  if [ -n "$PY" ]; then
    pf_ok "python: $PY (지난 세션 검색, 최근 편집 목록, settings.json 병합에 씁니다)"
  elif [ -n "$PS" ]; then
    pf_warn "python 없음 - 최근 편집 목록은 못 씁니다. 지난 세션 검색은 jq 가 있으면 jq 로 대신합니다. settings.json 은 $PS 로 고칩니다"
  else
    pf_warn "python 도 powershell 도 없음 - 최근 편집 목록과 훅 자동 설치가 안 됩니다. 지난 세션 검색은 jq 가 있으면 jq 로 대신합니다"
  fi

  say
  say "[줄바꿈]"
  CRLF=0
  for f in "$REPO"/install.sh "$REPO"/hooks/pre-commit "$REPO"/shared/scripts/session-guard.sh; do
    [ -f "$f" ] || continue
    head -1 "$f" | grep -q $'\r' && CRLF=1
  done
  if [ "$CRLF" -eq 1 ]; then
    pf_bad "스크립트가 CRLF 로 체크아웃돼 있습니다 (bad interpreter 로 실행이 안 됩니다)"
    say "         고치기: git -C \"$REPO\" config core.autocrlf false && git -C \"$REPO\" checkout -- ."
  else
    pf_ok "LF (.gitattributes 로 고정돼 있습니다)"
  fi

  say
  say "[Claude Code 설정]"
  [ -d "$CFG" ] && pf_ok "설정 디렉터리: $CFG" || pf_warn "설정 디렉터리가 없습니다: $CFG (Claude Code 를 한 번 실행하면 생깁니다)"
  if [ -d "$CFG/projects" ]; then
    pf_ok "세션 기록: $CFG/projects ($(find "$CFG/projects" -maxdepth 1 -mindepth 1 -type d 2>/dev/null | grep -c . ) 개 프로젝트)"
  else
    pf_warn "세션 기록 디렉터리가 없습니다 - 동시 세션 감지가 '확인 불가(exit 2)' 로 나옵니다"
  fi
  say
}

# Git Bash 의 ln -s 는 기본 설정에서 링크를 못 만들면 조용히 "복사" 를 한다.
# 복사가 되면 git pull 해도 반영이 안 되는데 사용자는 링크인 줄 안다.
# nativestrict 를 켜면 못 만들 때 실패하므로 우리가 감지할 수 있다.
# Git Bash 는 MSYS 를, Cygwin 은 CYGWIN 을 읽는다. 하나만 세팅하면 다른 쪽에서 no-op 이 된다.
if is_windows; then
  export MSYS="${MSYS:+$MSYS }winsymlinks:nativestrict"
  export CYGWIN="${CYGWIN:+$CYGWIN }winsymlinks:nativestrict"
fi

# 링크 대상: <repo 안 경로>  <설치 위치 안 경로>
LINKS=(
  "CLAUDE.md:CLAUDE.md"
  "design-first:skills/design-first"
  "doc-write:skills/doc-write"
  "plan-run:skills/plan-run"
  "verify-impl:skills/verify-impl"
  "deploy-verify:skills/deploy-verify"
  "release-cut:skills/release-cut"
  "session-restore:skills/session-restore"
  "shared:skills/shared"
  "hooks:skills/hooks"
)
for f in "$REPO"/agents/*.md; do
  [ -e "$f" ] && LINKS+=("agents/$(basename "$f"):agents/$(basename "$f")")
done

# --- 설치 위치 결정 ---
choose_scope() {
  say "설치 범위를 고르세요."
  say
  say "  1) 전역      $CFG"
  say "     모든 프로젝트에서 이 규칙과 skill 이 적용됩니다."
  say
  say "  2) 프로젝트  <경로>/.claude"
  say "     그 프로젝트에서만 적용됩니다."
  say "     팀 repo 에 규칙을 같이 두거나, 전역 설정을 건드리기 싫을 때 씁니다."
  say
  printf '선택 [1/2] (기본 1): '
  local a; read -r a || a=""
  case "$a" in
    2) SCOPE=project
       printf '프로젝트 경로 (기본 %s): ' "$PWD"
       local p; read -r p || p=""
       PROJDIR="${p:-$PWD}" ;;
    *) SCOPE=global ;;
  esac
  say
}

# --check 는 아무것도 안 바꾸므로 설치 범위를 물을 이유가 없다.
# 물으면 터미널에서 실행할 때 응답을 기다리며 멈춘다.
if [ -z "$SCOPE" ]; then
  if [ "$CHECK" -eq 0 ] && [ "$REFRESH" -eq 0 ] && ask && [ "$UNINSTALL" -eq 0 ]; then choose_scope; else SCOPE=global; fi
fi

if [ "$SCOPE" = project ]; then
  PROJDIR=$(cd "${PROJDIR:-$PWD}" 2>/dev/null && pwd -P) || { echo "경로 없음: $PROJDIR" >&2; exit 2; }
  DEST="$PROJDIR/.claude"
else
  DEST="$CFG"
fi
MANIFEST="$DEST/$MANIFEST_NAME"

# --- SessionStart 훅 ---
# 링크가 깨지면 skill 도 CLAUDE.md 도 경고 없이 사라진다. 세션 시작 때 그것만 알린다.
# settings.json 은 사용자 파일이라 내가 넣은 항목만 골라 넣고 뺀다.
# 표식은 명령 안에 든 check-install.sh 라는 이름이다.

# 훅 명령은 반드시 0 으로 끝난다. 0 이 아니면 Claude Code 가 그 출력을 모델에 싣지 않는다
# (실측: echo 만 하는 훅은 닿고, 종료 코드 1 을 내는 훅은 안 닿았다).
# 도구를 부르기 직전 글이 사용자 언어와 다르면 같은 턴 안에서 모델에게 알린다 (lang-guard.py).
# python 으로 기록을 읽으므로 python 이 있을 때만 건다.
lang_cmd() { # <설치위치>
  printf 'P="%s/skills/shared/scripts/lang-guard.py"; [ -f "$P" ] && %s "$P"; exit 0' "$1" "${HOOK_PY:-$PY}"
}
# 횟수 상한 없는 대기 루프(until, sleep 이 든 while)를 실행 전에 막는다 (until-guard.py). Bash 에만 건다.
guard_cmd() { # <설치위치>
  printf 'P="%s/skills/shared/scripts/until-guard.py"; [ -f "$P" ] && %s "$P"; exit 0' "$1" "${HOOK_PY:-$PY}"
}
# 돌고 있는 작업을 거느린 프로세스를 kill 하려 하면 사용자에게 확인받게 한다 (kill-guard.py). Bash 에만 건다.
kill_cmd() { # <설치위치>
  printf 'P="%s/skills/shared/scripts/kill-guard.py"; [ -f "$P" ] && %s "$P"; exit 0' "$1" "${HOOK_PY:-$PY}"
}
# 응답이 사용자 답이나 백그라운드 작업을 기다리며 끝나는데 끝 줄이 `대기 중:` 이 아니면 그 줄을 채우게 한다 (report-guard.py).
report_cmd() { # <설치위치>
  printf 'P="%s/skills/shared/scripts/report-guard.py"; [ -f "$P" ] && %s "$P"; exit 0' "$1" "${HOOK_PY:-$PY}"
}
# 의도대로 도는 기본값·기능 스위치를 바꾸려 하면 사용자에게 확인받게 한다 (default-guard.py). 파일 수정 도구와 Bash(git commit)에 건다.
default_cmd() { # <설치위치>
  printf 'P="%s/skills/shared/scripts/default-guard.py"; [ -f "$P" ] && %s "$P"; exit 0' "$1" "${HOOK_PY:-$PY}"
}
# 사용자가 미리 해 둔 지시("끝나면 ~해", "~하면서", "이 브랜치에")를 모아 메시지마다 다시 보여 준다 (remind-guard.py).
remind_cmd() { # <설치위치>
  printf 'P="%s/skills/shared/scripts/remind-guard.py"; [ -f "$P" ] && %s "$P"; exit 0' "$1" "${HOOK_PY:-$PY}"
}

# 고를 수 있는 훅의 목록과 설명. 설치(opt_hook)와 --refresh-hooks(자동 업데이트)가 같이 쓴다.
# 새 훅을 더하면 여기와 --hook 인자 목록, 해제 쪽 기록 키만 더한다.
OPT_HOOKS="lang-guard until-guard kill-guard report-guard default-guard remind-guard"
hook_info() { # <이름>  HI_EV HI_EV2 HI_KEY HI_CMDF HI_MATCH HI_TMO HI_TITLE HI_INTRO HI_WHAT HI_NOTE 를 채운다
  # HI_EV2 는 같은 스크립트를 한 번 더 거는 두 번째 이벤트다 (matcher 없이). 비면 하나만 건다
  HI_MATCH=""; HI_TMO=5; HI_EV2=""
  case "$1" in
    lang-guard)
      # 규칙 문서만으로는 짧은 진행 줄이 영어로 샌다. 새는 순간 같은 턴 안에서 되돌려 준다.
      # 도구 없이 끝난 답(턴 끝 글)은 PostToolUse 가 못 봐서 Stop 에도 건다. 영어로 끝낸 답을 사용자가 직접 지적해야 했다
      HI_EV=PostToolUse; HI_EV2=Stop; HI_KEY=PostToolUse; HI_CMDF=lang_cmd; HI_TITLE="언어 훅"
      HI_INTRO="답하는 언어가 사용자 언어와 어긋나면 바로 알려주는 훅을 걸 수 있습니다."
      HI_WHAT="도구를 부를 때마다 바로 앞 글을, 답을 끝낼 때 그 답을 보고, 한국어로 대화 중인데 영어 문장이면 모델에게 알린다"
      HI_NOTE="읽기만 하고, 네트워크 없음. 어긋났을 때만 말합니다" ;;
    until-guard)
      # "until 폴링에는 횟수 상한" 은 규칙 문서에 있는데도 상한 없는 루프가 계속 나갔다. 실행 전에 막는다.
      # Bash 도구에만 건다(matcher). 다른 도구를 부를 때는 python 을 띄우지 않는다.
      # 임시 폴더에서 지우는 것이 결과물인지 모델(claude -p, 3~4초)에게 물을 때가 있어 제한 시간을 60초로 둔다. 판정은 40초에서 끊는다
      HI_EV=PreToolUse; HI_KEY=PreToolUse; HI_CMDF=guard_cmd; HI_MATCH=Bash; HI_TMO=60; HI_TITLE="대기 루프 훅"
      HI_INTRO="횟수 상한 없는 대기 루프와, 임시 폴더에서 다시 필요할 만한 것을 지우는 명령을 실행 전에 막는 훅을 걸 수 있습니다."
      HI_WHAT="Bash 명령에 상한 없는 until 루프나 sleep 이 든 while 루프가 있거나, 임시 폴더에서 다시 필요할 만한 것을 지우려 하면 실행하지 않고 고치는 법을 모델에게 돌려준다"
      HI_NOTE="명령 글자와 지울 파일을 봅니다. 지우려는 표·문서·그림이 결과물인지 파일만 봐서 모를 때만 claude 를 한 번 부릅니다(3~4초). 걸리지 않으면 아무 말도 안 합니다" ;;
    kill-guard)
      # "돌고 있는 작업의 프로세스는 죽이기 전에 묻는다" 는 문서로는 안 지켜졌다(eval E62, 문구 두 가지 모두 0/3).
      # kill 대상이 자식 프로세스를 거느리면 확인 창을 띄운다. /proc 를 보므로 리눅스에서만 동작하고 나머지는 그냥 통과한다.
      HI_EV=PreToolUse; HI_KEY=PreToolUse-kill; HI_CMDF=kill_cmd; HI_MATCH=Bash; HI_TITLE="프로세스 종료 확인 훅"
      HI_INTRO="돌고 있는 작업을 거느린 프로세스를 끝내기 전에 확인받게 하는 훅을 걸 수 있습니다."
      HI_WHAT="kill·pkill·killall 대상 아래에 돌고 있는 프로세스가 있으면 실행 전에 확인 창을 띄운다 (리눅스만)"
      HI_NOTE="/proc 만 읽고, 네트워크 없음. 걸리지 않으면 아무 말도 안 합니다" ;;
    report-guard)
      # "기다리는 것이 있으면 응답 끝 줄에 `대기 중:` 을 둔다" 는 문서로는 안 지켜졌다
      # (세션 보고 384건 중 0건, eval D16 은 같은 규칙을 CLAUDE.md 표에 올려도 0/3).
      HI_EV=Stop; HI_KEY=Stop-report; HI_CMDF=report_cmd; HI_TITLE="대기 중 줄 훅"
      HI_INTRO="응답이 무언가를 기다리며 끝날 때 끝 줄에 '대기 중:' 을 채우게 하는 훅을 걸 수 있습니다."
      HI_WHAT="응답 끝에 결정을 묻는 말이 있거나 백그라운드 작업이 돌고 있는데 끝 줄이 '대기 중:' 이 아니면, 그 한 줄을 덧붙이게 한다. 백그라운드 작업이면 언제 끝날지도 적게 한다"
      HI_NOTE="응답 글만 읽고, 네트워크 없음. 걸리지 않으면 아무 말도 안 합니다" ;;
    default-guard)
      # "결함을 고치다 의도대로 도는 기능·기본값을 바꾸려면 먼저 묻는다" 는 문서로는 안 지켜졌다
      # (eval D21, 문구 없이 0/3, 문구를 넣어도 0/3).
      # 요청에 든 변경인지 모델(claude -p, 4~5초)에게 물을 때가 있어 제한 시간을 60초로 둔다. 5초였을 때 판정이 시간을 넘겨
      # Claude Code 가 검사 없이 통과시켰다 (2026-12-07 eval D21). 판정은 변경이 몇 개든 전체 40초에서 끊는다
      HI_EV=PreToolUse; HI_KEY=PreToolUse-default; HI_CMDF=default_cmd; HI_MATCH="Edit|Write|MultiEdit|Bash"; HI_TMO=60; HI_TITLE="기본값 변경 확인 훅"
      HI_INTRO="의도대로 도는 기본값·기능 스위치를 사용자가 요청하지 않았는데 바꾸려 하면 확인받게 하는 훅을 걸 수 있습니다."
      HI_WHAT="파일 수정이나 git commit 이 설정 값·플래그 기본값·켜고 끄는 값을 바꿀 때, 이 세션에서 사용자가 요청한 변경이 아니거나 요청한 값과 다르면 실행 전에 확인 창을 띄운다"
      HI_NOTE="고칠 내용·git diff·세션 기록만 읽습니다. 요청에 그 이름·값이 그대로 없으면 claude -p(sonnet)에게 요청에 든 변경인지 물어 4~5초와 토큰이 듭니다. 걸리지 않으면 아무 말도 안 합니다" ;;
    remind-guard)
      # 미뤄 둔 지시·계속 지시를 잊어 사용자가 같은 말을 되풀이했다 (11-22 ~ 12-06 세션 37개에서 18건).
      HI_EV=UserPromptSubmit; HI_KEY=UserPromptSubmit-remind; HI_CMDF=remind_cmd; HI_TITLE="계속 지시 훅"
      HI_INTRO="미리 해 둔 지시('끝나면 ~해', '~하면서 해', '이 브랜치에')를 잊지 않게 하는 훅을 걸 수 있습니다."
      HI_WHAT="사용자 메시지에서 끝나면·하면서·앞으로·병렬로·브랜치 같은 말이 든 지시를 세션별로 모아 두고, 메시지마다 Claude 에게 다시 보여 준다"
      HI_NOTE="메시지 글만 읽고, 네트워크 없음. 모은 지시는 설정 폴더의 remind/ 에 24시간 둡니다" ;;
    *) return 1 ;;
  esac
}

# 계속 지시 훅(remind-guard)의 한도 알림은 상태줄 입력에서만 한도를 읽을 수 있어서 상태줄을 usage-tap.py 로 감싼다.
# 원래 상태줄 명령은 .jolla-skills.statusline-orig.json 에 두고 감싸개가 그대로 부르므로 화면은 같다.
# 전역 설치에서만 한다. 프로젝트 설정에 상태줄을 넣으면 전역 상태줄을 가린다. 해제(--uninstall)가 되돌린다.
wrap_statusline() {
  [ "$DRY" -eq 1 ] && return 0
  [ -n "$PY" ] || return 0
  grep -q "remind-guard.py" "$SET" 2>/dev/null || return 0
  if [ "$SCOPE" = project ]; then
    say "  프로젝트 범위라 상태줄은 감싸지 않습니다. 한도 알림은 전역 설치에서만 나옵니다."
    return 0
  fi
  local out
  out=$(CLAUDE_CONFIG_DIR="$DEST" "$PY" "$DEST/skills/shared/scripts/usage-tap.py" --wrap 2>&1) || {
    say "  상태줄을 감싸지 못했습니다 (한도 알림이 안 나옵니다): $out"; return 0; }
  case "$out" in
    *이미*) : ;;
    *) say "  상태줄을 usage-tap.py 로 감쌌습니다. 모양은 그대로이고, 사용 한도가 80% 를 넘으면 계속 지시 훅이 알립니다."
       say "    원래 설정: $DEST/.jolla-skills.statusline-orig.json  되돌리기: $PY $DEST/skills/shared/scripts/usage-tap.py --unwrap" ;;
  esac
}

# 전에 물어본 훅인지. 설치 때 "N" 으로 거절했거나 자동 업데이트가 새 훅으로 알린 것이다. 다시 묻지 않는다.
hook_asked() { grep -qxF "hook-asked=$1" "$MANIFEST" 2>/dev/null; }

# settings.json 에 걸린 그 훅 명령이 부르는 python 이름. 고쳐 쓸 때 그대로 둔다.
# Windows 에서 python 을 새로 깔며 'python' 으로 건 것을 'python3' 으로 바꾸면 훅이 깨진다.
hook_interp() { # <표식>
  [ -n "$PY" ] || return 0
  "$PY" - "$SET" "$1" <<'PYI' 2>/dev/null
import json, re, sys
try:
    cfg = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    sys.exit(0)
for lst in (cfg.get("hooks") or {}).values():
    for e in lst or []:
        for h in (e or {}).get("hooks") or []:
            c = (h or {}).get("command") or ""
            if sys.argv[2] in c:
                m = re.search(r'&&\s+(\S+)\s+"\$P"', c)
                if m:
                    print(m.group(1)); sys.exit(0)
PYI
}

# 걸린 훅을 지금 판의 명령·대상 도구·시간 제한으로 고쳐 쓴다. 같으면 손대지 않는다.
# 0=고쳤다 10=같다 그 밖=못 고쳤다
hook_refresh() { # <이름>
  local ip
  hook_info "$1" || return 2
  ip=$(hook_interp "$1.py")
  HOOK_PY="${ip:-$HOOK_PY}" hook_add "$1" "$(HOOK_PY="${ip:-$HOOK_PY}" "$HI_CMDF" "$DEST")"
}

# hook_info 를 부른 뒤: HI_EV 에 걸고, HI_EV2 가 있으면 거기에도 건다. 0=하나라도 고쳤다 10=둘 다 같다 그 밖=못 고쳤다
hook_add() { # <이름> <명령>
  local r1 r2=10
  hook_edit "$SET" add "$HI_EV" "$1.py" "$2" "$HI_TMO" "$HI_MATCH"; r1=$?
  if [ -n "$HI_EV2" ]; then hook_edit "$SET" add "$HI_EV2" "$1.py" "$2" "$HI_TMO"; r2=$?; fi
  if [ "$r1" -ne 0 ] && [ "$r1" -ne 10 ]; then return "$r1"; fi
  if [ "$r2" -ne 0 ] && [ "$r2" -ne 10 ]; then return "$r2"; fi
  if [ "$r1" -eq 0 ] || [ "$r2" -eq 0 ]; then return 0; fi
  return 10
}

# 링크 검사 뒤에 자동 업데이트(self-update.sh)를 부른다. 원격 확인은 떼어서 띄우므로 기다리지 않는다.
# 검사 스크립트에 못 닿을 때의 알림은 settings.json 에 박히므로 python 없이 셸만으로 훅 JSON 을 낸다.
# 훅의 평문 출력은 사용자 화면에 안 뜬다. 경로는 여기서 JSON 문자열로, 이어서 셸 작은따옴표 안에 맞게 바꿔 넣는다.
hook_cmd() { # <설치위치>
  local m j
  m="skills 설치가 깨졌습니다: 검사 스크립트에 닿지 못합니다 ($1/skills/shared). repo 를 옮겼거나 지웠는지 보세요"
  m=${m//\\/\\\\}; m=${m//\"/\\\"}; m=${m//$'\t'/\\t}; m=${m//$'\n'/\\n}; m=${m//$'\r'/\\r}
  j='{"systemMessage":"'"$m"'","hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"'"$m"'"}}'
  j=${j//\'/\'\\\'\'}
  printf 'S="%s/skills/shared/scripts/check-install.sh"; U="%s/skills/shared/scripts/self-update.sh"; if [ -x "$S" ]; then "$S" --quiet "%s" || true; if [ -x "$U" ]; then "$U" --quiet "%s" || true; fi; else printf '"'"'%%s\\n'"'"' '"'"'%s'"'"'; fi; exit 0' "$1" "$1" "$1" "$1" "$j"
}

# JSON 을 손으로 자르지 않는다. settings.json 은 사용자 파일이고 남의 훅이 들어 있을 수 있다.
# 쓸 도구가 없으면 2 를 내고 부르는 쪽이 안내만 한다. 조용히 틀리지 않는다.
# 이벤트와 표식을 받는다. 표식은 명령 문자열 안에 든 낱말이고, 그 이벤트에서 표식이 든 항목만 내 것으로 본다.
# add 는 내 항목을 걷어내고 새로 넣는다. 내 항목이 하나뿐이고 명령·제한 시간이 같으면 파일을 안 쓰고 10 을 낸다.
hook_edit() { # <settings.json> <add|remove> <이벤트> <표식> [명령] [timeout초] [matcher]
  if   [ -n "$PY" ]; then hook_edit_py "$@"
  elif [ -n "$PS" ]; then hook_edit_ps "$@"
  else return 2; fi
}

hook_edit_py() { # <settings.json> <add|remove> <이벤트> <표식> [명령] [timeout초] [matcher]
  "$PY" - "$1" "$2" "$3" "$4" "${5:-}" "${6:-5}" "${7:-}" <<'PYJSON'
import json, os, sys
path, op, EVENT, MARK, cmd, tmo, matcher = sys.argv[1:8]
try:
    with open(path, encoding="utf-8") as f:
        cfg = json.load(f)
    if not isinstance(cfg, dict):
        raise ValueError
except FileNotFoundError:
    cfg = {}
except Exception:
    sys.exit(3)                       # 사람이 고쳐 둔 것을 덮어쓰지 않는다
hooks = cfg.setdefault("hooks", {})
lst = hooks.get(EVENT) or []
if not isinstance(lst, list):
    sys.exit(3)
def mine(e):
    return any(MARK in (h or {}).get("command", "") for h in (e or {}).get("hooks", []))
if op == "add":
    have = [e for e in lst if mine(e)]
    if len(have) == 1 and (have[0] or {}).get("matcher", "") == matcher and [((h or {}).get("command"), (h or {}).get("timeout")) for h in (have[0] or {}).get("hooks", [])] == [(cmd, int(tmo))]:
        sys.exit(10)                  # 이미 같다. 사용자 파일을 다시 쓰지 않는다
lst = [e for e in lst if not mine(e)]              # 내가 넣은 것만 걷어낸다
if op == "add":
    lst.append({"matcher": matcher,
                "hooks": [{"type": "command", "command": cmd, "timeout": int(tmo)}]})
if lst:
    hooks[EVENT] = lst
else:
    hooks.pop(EVENT, None)
if not hooks:
    cfg.pop("hooks", None)
tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(cfg, f, ensure_ascii=False, indent=2)
    f.write("\n")
os.replace(tmp, path)
PYJSON
}

# PowerShell 판. Windows 에서 시험하지 못했다. 그래서 쓰고 나서 스스로 확인하고,
# 이상하면 원본으로 되돌린 뒤 실패를 낸다. 부르는 쪽은 그때 안내만 하게 된다.
hook_edit_ps() { # <settings.json> <add|remove> <이벤트> <표식> [명령] [timeout초]
  local json="$1" op="$2" ev="$3" mark="$4" cmd="${5:-}" tmo="${6:-5}" ps1 wj wp rc
  ps1=$(mktemp --suffix=.ps1 2>/dev/null || mktemp) || return 2
  cat > "$ps1" <<'PS1EOF'
param([string]$Path, [string]$Op, [string]$Event, [string]$MARK, [string]$Cmd, [int]$Tmo = 5)
$ErrorActionPreference = 'Stop'
$bak  = "$Path.jolla-bak"
try {
  if (Test-Path -LiteralPath $Path) {
    Copy-Item -LiteralPath $Path -Destination $bak -Force
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    if ($raw.Trim().Length -eq 0) { $cfg = New-Object PSObject }
    else { $cfg = $raw | ConvertFrom-Json }
  } else { $cfg = New-Object PSObject }
} catch { Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue; exit 3 }

function Has($o, $n) { return ($o.PSObject.Properties.Name -contains $n) }
if (-not (Has $cfg 'hooks')) { $cfg | Add-Member -NotePropertyName hooks -NotePropertyValue (New-Object PSObject) }
$hooks = $cfg.hooks
$list = @()
if ((Has $hooks $Event) -and $hooks.$Event) { $list = @($hooks.$Event) }

if ($Op -eq 'add') {
  $have = @($list | Where-Object { $_ -and (Has $_ 'hooks') -and (@($_.hooks) | Where-Object { $_ -and $_.command -and $_.command.Contains($MARK) }) })
  if ($have.Count -eq 1) {
    $hs = @($have[0].hooks)
    if ($hs.Count -eq 1 -and $hs[0].command -ceq $Cmd -and [int]$hs[0].timeout -eq $Tmo) {
      Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue
      exit 10
    }
  }
}

$kept = New-Object System.Collections.ArrayList
foreach ($e in $list) {
  $mine = $false
  if ($e -and (Has $e 'hooks')) {
    foreach ($h in @($e.hooks)) { if ($h -and $h.command -and $h.command.Contains($MARK)) { $mine = $true } }
  }
  if (-not $mine) { [void]$kept.Add($e) }
}
if ($Op -eq 'add') {
  $inner = New-Object PSObject
  $inner | Add-Member -NotePropertyName type    -NotePropertyValue 'command'
  $inner | Add-Member -NotePropertyName command -NotePropertyValue $Cmd
  $inner | Add-Member -NotePropertyName timeout -NotePropertyValue $Tmo
  $entry = New-Object PSObject
  $entry | Add-Member -NotePropertyName matcher -NotePropertyValue ''
  $entry | Add-Member -NotePropertyName hooks   -NotePropertyValue @($inner)
  [void]$kept.Add($entry)
}
if ($kept.Count -gt 0) {
  $arr = [object[]]$kept.ToArray()
  if (Has $hooks $Event) { $hooks.$Event = $arr }
  else { $hooks | Add-Member -NotePropertyName $Event -NotePropertyValue $arr }
} elseif (Has $hooks $Event) { $hooks.PSObject.Properties.Remove($Event) }
if ($hooks.PSObject.Properties.Name.Count -eq 0) { $cfg.PSObject.Properties.Remove('hooks') }

$tmp = "$Path.tmp"
try {
  $json = $cfg | ConvertTo-Json -Depth 20
  [IO.File]::WriteAllText($tmp, $json + [Environment]::NewLine, (New-Object Text.UTF8Encoding($false)))
  Move-Item -LiteralPath $tmp -Destination $Path -Force
} catch { if (Test-Path -LiteralPath $bak) { Move-Item -LiteralPath $bak -Destination $Path -Force }; exit 3 }

# 쓰고 나서 확인한다. 시험하지 못한 경로라 결과를 믿지 않는다.
$ok = $false
try {
  $back = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
  $null = $back | ConvertFrom-Json
  $hasMark  = $back.Contains($MARK)
  $isArray  = ($back -match ('"' + [regex]::Escape($Event) + '"\s*:\s*\['))
  if ($Op -eq 'add')    { $ok = ($hasMark -and $isArray) }
  else                  { $ok = (-not $hasMark) }
} catch { $ok = $false }
if (-not $ok) {
  if (Test-Path -LiteralPath $bak) { Move-Item -LiteralPath $bak -Destination $Path -Force }
  else { Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue }
  exit 4
}
Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue
exit 0
PS1EOF
  # Git Bash 경로는 PowerShell 이 못 읽는다. cygpath 가 있으면 바꿔서 넘긴다.
  if command -v cygpath >/dev/null 2>&1; then
    wj=$(cygpath -w "$json"); wp=$(cygpath -w "$ps1")
  else
    wj="$json"; wp="$ps1"
  fi
  "$PS" -NoProfile -ExecutionPolicy Bypass -File "$wp" -Path "$wj" -Op "$op" -Event "$ev" -MARK "$mark" -Cmd "$cmd" -Tmo "$tmo"
  rc=$?
  rm -f "$ps1"
  return "$rc"
}

# --- 훅만 맞추기 (--refresh-hooks) ---
# 자동 업데이트(self-update.sh)가 repo 를 당긴 뒤 부른다. 설치는 다시 하지 않는다.
# 걸린 훅은 지금 판의 명령으로 고쳐 쓴다. 물어볼 화면이 없으므로 새 훅은 "새 훅:" 줄로 알리기만 한다.
# hook-asked= 는 여기서 찍지 않는다. 이 줄은 자동 업데이트가 뒤에서 받아 쌓아 두었다가 다음 세션 시작 때 화면에 내는데,
# 여기서 찍으면 화면에 나가기 전에 "알렸음" 이 되어, 긴 세션 동안 못 보고 지나가면 다시는 안 알렸다 (2026-12 다른 PC).
# 화면에 낸 쪽(self-update.sh)이 그때 찍는다. 거는 것은 사용자가 정한다(install.sh --hook <이름>).
if [ "$REFRESH" -eq 1 ]; then
  [ -f "$MANIFEST" ] || { echo "설치 기록이 없습니다: $MANIFEST" >&2; exit 2; }
  SET="$DEST/settings.json"
  if grep -q "check-install.sh" "$SET" 2>/dev/null; then
    hook_edit "$SET" add SessionStart check-install.sh "$(hook_cmd "$DEST")"
    case $? in 0) say "고쳐 씀: SessionStart 훅" ;; 10) : ;; *) say "못 고쳐 씀: SessionStart 훅" ;; esac
  fi
  for _h in $OPT_HOOKS; do
    hook_info "$_h" || continue
    if grep -q "$_h.py" "$SET" 2>/dev/null; then
      hook_refresh "$_h"
      case $? in 0) say "고쳐 씀: $HI_TITLE($_h)" ;; 10) : ;; *) say "못 고쳐 씀: $HI_TITLE($_h)" ;; esac
    elif [ -n "$PY" ] && ! hook_asked "$_h"; then
      say "새 훅: $_h|$HI_TITLE|$HI_WHAT"
    fi
  done
  wrap_statusline
  exit 0
fi

# --- 해제 ---
# 기록(manifest)이 있으면 거기 적힌 것만 지운다. 없으면 예전 방식대로 링크만 본다.
# 자동 업데이트(self-update.sh)가 남긴 확인 시각·알림 기록·못 낸 알림·잠금·로그는 어느 쪽이든 지운다.
remove_state() {
  local f
  for f in lastcheck notified pending lock broken fetchfail fetch.log install.log usage.json; do
    [ -e "$DEST/.jolla-skills.$f" ] || continue
    say "  제거   .jolla-skills.$f"; run rm -f "$DEST/.jolla-skills.$f"
  done
}

if [ "$UNINSTALL" -eq 1 ]; then
  say "해제: $REPO -> $DEST"
  if [ -f "$MANIFEST" ]; then
    m=$(sed -n 's/^mode=//p' "$MANIFEST" | head -1)
    while IFS= read -r rel; do
      [ -n "$rel" ] || continue
      d="$DEST/$rel"
      if [ "$m" = link ]; then
        if [ -L "$d" ]; then say "  제거   $rel"; run rm -f "$d"
        else say "  건너뜀 $rel   (링크가 아님)"; fi
      else
        # 복사 설치는 비교할 링크가 없다. 설치 기록만 믿고 지우면, 그 사이 사용자가
        # 같은 자리에 자기 것을 둔 경우 그게 사라진다. 아직 내가 놓은 모양인지 본다.
        # 설치 경로($rel)로 원본 경로를 되찾는다. 둘은 이름이 다르다
        # (repo 의 verify-impl -> 설치본의 skills/verify-impl).
        srcrel=""
        for e in "${LINKS[@]}"; do [ "${e##*:}" = "$rel" ] && { srcrel="${e%%:*}"; break; }; done
        if [ ! -e "$d" ]; then say "  건너뜀 $rel   (없음)"
        elif [ -L "$d" ]; then say "  건너뜀 $rel   (복사본이 아니라 링크로 바뀌어 있음)"
        elif [ -z "$srcrel" ]; then say "  건너뜀 $rel   (원본을 못 찾음)"
        elif [ -d "$REPO/$srcrel" ] && [ ! -d "$d" ]; then say "  건너뜀 $rel   (디렉터리였는데 파일로 바뀌어 있음)"
        elif [ -d "$d" ] && [ -d "$REPO/$srcrel" ] && [ ! -e "$d/$(ls "$REPO/$srcrel" 2>/dev/null | head -1)" ]; then
          say "  건너뜀 $rel   (내용이 설치 당시와 다름)"
        else say "  제거   $rel  (복사본)"; run rm -rf "$d"; fi
      fi
    done < <(sed -n 's/^path=//p' "$MANIFEST")
    if grep -qxF "hook=SessionStart" "$MANIFEST" 2>/dev/null; then
      if [ "$DRY" -eq 1 ]; then say "  제거   settings.json 의 SessionStart 훅"
      elif hook_edit "$DEST/settings.json" remove SessionStart check-install.sh; then say "  제거   settings.json 의 SessionStart 훅"
      else say "  건너뜀 settings.json 의 SessionStart 훅  (고칠 도구가 없거나 읽을 수 없음). 직접 지우세요"; fi
    fi
    if grep -qxF "hook=PostToolUse" "$MANIFEST" 2>/dev/null; then
      if [ "$DRY" -eq 1 ]; then say "  제거   settings.json 의 PostToolUse 훅 (lang-guard)"
      elif hook_edit "$DEST/settings.json" remove PostToolUse lang-guard.py; then say "  제거   settings.json 의 PostToolUse 훅 (lang-guard)"
        hook_edit "$DEST/settings.json" remove Stop lang-guard.py && say "  제거   settings.json 의 Stop 훅 (lang-guard)"
      else say "  건너뜀 settings.json 의 PostToolUse 훅 (lang-guard)  (고칠 도구가 없거나 읽을 수 없음). 직접 지우세요"; fi
    fi
    if grep -qxF "hook=PreToolUse" "$MANIFEST" 2>/dev/null; then
      if [ "$DRY" -eq 1 ]; then say "  제거   settings.json 의 PreToolUse 훅 (until-guard)"
      elif hook_edit "$DEST/settings.json" remove PreToolUse until-guard.py; then say "  제거   settings.json 의 PreToolUse 훅 (until-guard)"
      else say "  건너뜀 settings.json 의 PreToolUse 훅 (until-guard)  (고칠 도구가 없거나 읽을 수 없음). 직접 지우세요"; fi
    fi
    if grep -qxF "hook=PreToolUse-kill" "$MANIFEST" 2>/dev/null; then
      if [ "$DRY" -eq 1 ]; then say "  제거   settings.json 의 PreToolUse 훅 (kill-guard)"
      elif hook_edit "$DEST/settings.json" remove PreToolUse kill-guard.py; then say "  제거   settings.json 의 PreToolUse 훅 (kill-guard)"
      else say "  건너뜀 settings.json 의 PreToolUse 훅 (kill-guard)  (고칠 도구가 없거나 읽을 수 없음). 직접 지우세요"; fi
    fi
    if grep -qxF "hook=PreToolUse-default" "$MANIFEST" 2>/dev/null; then
      if [ "$DRY" -eq 1 ]; then say "  제거   settings.json 의 PreToolUse 훅 (default-guard)"
      elif hook_edit "$DEST/settings.json" remove PreToolUse default-guard.py; then say "  제거   settings.json 의 PreToolUse 훅 (default-guard)"
      else say "  건너뜀 settings.json 의 PreToolUse 훅 (default-guard)  (고칠 도구가 없거나 읽을 수 없음). 직접 지우세요"; fi
    fi
    # 상태줄을 usage-tap.py 로 감싸 두었으면 링크를 지우기 전에 원래 설정으로 되돌린다. 안 그러면 상태줄이 빈다
    if [ -f "$DEST/.jolla-skills.statusline-orig.json" ]; then
      if [ "$DRY" -eq 1 ]; then say "  복원   settings.json 의 statusLine (usage-tap 감싸기 해제)"
      elif [ -n "$PY" ] && CLAUDE_CONFIG_DIR="$DEST" "$PY" "$REPO/shared/scripts/usage-tap.py" --unwrap >/dev/null 2>&1; then say "  복원   settings.json 의 statusLine (usage-tap 감싸기 해제)"
      else say "  건너뜀 settings.json 의 statusLine 복원. 원래 설정: $DEST/.jolla-skills.statusline-orig.json"; fi
    fi
    if grep -qxF "hook=UserPromptSubmit-remind" "$MANIFEST" 2>/dev/null; then
      if [ "$DRY" -eq 1 ]; then say "  제거   settings.json 의 UserPromptSubmit 훅 (remind-guard)"
      elif hook_edit "$DEST/settings.json" remove UserPromptSubmit remind-guard.py; then say "  제거   settings.json 의 UserPromptSubmit 훅 (remind-guard)"
      else say "  건너뜀 settings.json 의 UserPromptSubmit 훅 (remind-guard)  (고칠 도구가 없거나 읽을 수 없음). 직접 지우세요"; fi
    fi
    if grep -qxF "hook=Stop-report" "$MANIFEST" 2>/dev/null; then
      if [ "$DRY" -eq 1 ]; then say "  제거   settings.json 의 Stop 훅 (report-guard)"
      elif hook_edit "$DEST/settings.json" remove Stop report-guard.py; then say "  제거   settings.json 의 Stop 훅 (report-guard)"
      else say "  건너뜀 settings.json 의 Stop 훅 (report-guard)  (고칠 도구가 없거나 읽을 수 없음). 직접 지우세요"; fi
    fi
    remove_state
    run rm -f "$MANIFEST"
    # 비게 된 디렉터리만 정리한다. rmdir 은 비지 않은 것은 건드리지 않는다.
    for d in skills agents; do rmdir "$DEST/$d" 2>/dev/null; done
    rmdir "$DEST" 2>/dev/null
  else
    say "  (설치 기록이 없습니다. 이 repo 를 가리키는 링크만 지웁니다)"
    for e in "${LINKS[@]}"; do
      src="$REPO/${e%%:*}"; d="$DEST/${e##*:}"
      if [ -L "$d" ] && [ "$(readlink -f "$d" 2>/dev/null)" = "$(readlink -f "$src" 2>/dev/null)" ]; then
        say "  제거   ${e##*:}"; run rm -f "$d"
      else
        say "  건너뜀 ${e##*:}   (이 repo 가 건 링크가 아님)"
      fi
    done
    remove_state
  fi
  say
  say "각 repo 의 .git/hooks 에 설치한 훅은 그대로 남습니다."
  say "  지우려면: ~/.claude/skills/hooks/install-hooks.sh <repo> --uninstall"
  if [ -d "$REPO/doc-write/bin" ]; then
    say "doc-write 가 받아 둔 why-hwp 는 이 repo 안에 그대로 남습니다: $REPO/doc-write/bin"
  fi
  exit 0
fi

# --- 심볼릭 링크가 되는 곳인지 먼저 본다 ---
symlink_works() { # <dir>
  local d="$1" t="$1/.jolla-linktest.$$"
  mkdir -p "$d" 2>/dev/null || return 1
  rm -rf "$t" 2>/dev/null
  ln -s "$REPO/install.sh" "$t" 2>/dev/null || { rm -rf "$t" 2>/dev/null; return 1; }
  # 링크가 아니라 복사가 됐으면 실패로 본다. 이게 Git Bash 의 기본 동작이다.
  if [ -L "$t" ]; then rm -f "$t"; return 0; fi
  rm -rf "$t" 2>/dev/null; return 1
}

link_failed_notice() {
  say "심볼릭 링크를 만들 수 없습니다: $DEST"
  if is_windows; then
    say "  Windows 에서 심볼릭 링크를 만들려면 개발자 모드 또는 관리자 권한이 필요합니다."
    say "  Win+R 에 ms-settings:developers 를 입력하면 설정 페이지가 바로 열립니다."
    say "  (Windows 11 25H2 부터는 설정 > 시스템 > 고급 아래, 그 전 버전은 개발자용 페이지에 있습니다.)"
    say "  개발자 모드를 켜고 Git Bash 를 다시 연 뒤 이 스크립트를 다시 실행하면 링크로 설치됩니다."
  else
    say "  파일 시스템이 심볼릭 링크를 지원하지 않는 것 같습니다."
  fi
  say
}

# --check 는 점검만 하고 끝낸다. 예전 doctor.sh 가 하던 일이다.
if [ "$CHECK" -eq 1 ]; then
  preflight
  say
  # 설치된 링크가 아직 살아 있는지도 본다. 깨지면 skill 이 조용히 사라지기 때문이다.
  "$REPO/shared/scripts/check-install.sh" "$DEST"; INST=$?
  say
  # doc-write 가 hwp/hwpx 를 읽고 그림을 PNG 로 만들 때 쓰는 실행 파일. 없어도 나머지 skill 은 동작한다.
  say "[문서 도구] doc-write 가 쓰는 why-hwp"
  FW="$DEST/skills/doc-write/scripts/fetch-why-hwp.sh"
  [ -f "$FW" ] || FW="$REPO/doc-write/scripts/fetch-why-hwp.sh"
  bash "$FW" --check || pf_warn "why-hwp 없음 - doc-write 의 hwp 읽기·변환과 SVG -> PNG 를 못 합니다"
  say
  if [ "$PF_FAIL" -gt 0 ]; then
    say "필수 항목 ${PF_FAIL}개가 빠졌습니다. 주의 ${PF_WARN}개."
    exit 1
  fi
  say "필수 항목은 전부 있습니다. 주의 ${PF_WARN}개."
  [ "$INST" -eq 1 ] && exit 1
  exit 0
fi

# --- python·jq·sshpass 가 없으면 설치할지 묻는다 ---
# python 이 없으면 훅(lang-guard, until-guard, kill-guard, report-guard, default-guard, remind-guard)을 못 쓰고, 지난 세션 검색은 jq 로 대신 돈다.
# jq 는 eval(verify-impl/evals)과, python 이 없을 때 지난 세션 검색(session-grep.sh)에 쓴다.
# sshpass 는 verify-impl 이 비밀번호로 SSH 접속할 때 쓴다. Windows 는 winget 판, Linux 는 배포판 패키지, macOS 는 brew.
# python: Windows 는 winget, Linux 는 /etc/os-release 로 배포판 계열을 보고 그 패키지 관리자, macOS 는 brew.
# jq: Windows 는 winget 이 있으면 winget, 그 밖에는 jq 릴리스의 최신 안정판 실행 파일을 받아 체크섬을 확인하고 둔다.
# 설치할 명령을 보여 주고 물은 뒤에만 한다. 묻지 못하는 실행(--yes, 터미널 아님)에서는 명령만 보여준다.
win_local() {
  local la="${LOCALAPPDATA:-$HOME/AppData/Local}"
  command -v cygpath >/dev/null 2>&1 && la=$(cygpath -u "$la")
  printf '%s' "$la"
}
find_win_python() { # 설치 위치의 python.exe (새 버전 먼저). Store 가짜는 Programs 아래에 없다
  local d
  while IFS= read -r d; do
    [ -x "$d/python.exe" ] && "$d/python.exe" -c 'import sys' >/dev/null 2>&1 && { printf '%s' "$d/python.exe"; return 0; }
  done < <(ls -d "$(win_local)"/Programs/Python/Python3* 2>/dev/null | sort -rV)
  return 1
}
find_python() { # PATH 에서 실제로 도는 python
  local c
  for c in python3 python py; do
    command -v "$c" >/dev/null 2>&1 && "$c" -c 'import sys' >/dev/null 2>&1 && { printf '%s' "$c"; return 0; }
  done
  return 1
}
# jq 를 둘 곳. Linux·macOS 는 ~/.local/bin, Windows(Git Bash)는 Git Bash 가 PATH 에 넣는 ~/bin
jq_bin_dir() { if is_windows; then printf '%s' "$HOME/bin"; else printf '%s' "$HOME/.local/bin"; fi; }
find_jq() { # PATH, 내가 두는 곳, winget 설치 위치 순. 찾으면 이번 실행의 PATH 에 넣는다
  local d
  command -v jq >/dev/null 2>&1 && return 0
  for d in "$(jq_bin_dir)" "$(win_local)"/Microsoft/WinGet/Links "$(win_local)"/Microsoft/WinGet/Packages/jqlang.jq_*; do
    { [ -x "$d/jq" ] || [ -x "$d/jq.exe" ]; } && { PATH="$d:$PATH"; export PATH; return 0; }
  done
  return 1
}
confirm() { # <설치 명령 설명> - 물어서 그렇다고 하면 0
  local a
  if [ "$DRY" -eq 1 ]; then say "  (dry-run) 이 명령으로 설치할지 물었을 것입니다: $1"; return 1; fi
  if ! ask; then say "  묻지 않는 실행이라 설치하지 않았습니다. 직접 설치: $1"; return 1; fi
  say "  설치 명령: $1"
  printf '%s' "  설치할까요? [Y/n]: "; read -r a || a=n
  case "${a:-y}" in [Nn]*) say "  설치하지 않았습니다."; return 1 ;; esac
}
SUDO=""
need_root() { # 패키지 설치에 붙일 sudo. root 면 없음. sudo 도 없으면 1
  if [ "$(id -u 2>/dev/null)" = 0 ]; then SUDO=""; return 0; fi
  command -v sudo >/dev/null 2>&1 || return 1
  SUDO="sudo "
}
linux_pkg_cmd() { # <패키지 이름> - 배포판 계열에 맞는 설치 명령 (sudo 없이). arch 는 python 을 python3 대신 python 으로 받는다
  local pkg="$1" apkg="$1" id="" like="" f
  [ "$pkg" = python3 ] && apkg=python
  [ -r /etc/os-release ] && { id=$(. /etc/os-release; printf '%s' "${ID:-}"); like=$(. /etc/os-release; printf '%s' "${ID_LIKE:-}"); }
  for f in $id $like; do
    case "$f" in
      # tzdata 같은 의존 패키지가 터미널에 질문을 띄우고 멈춘다(깨끗한 ubuntu 컨테이너에서 시간대 질문). 묻지 않게 한다
      debian|ubuntu) printf '%s' "apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y $pkg"; return 0 ;;
      fedora|rhel|centos|rocky|almalinux|ol|amzn)
        local dnf=dnf; command -v dnf >/dev/null 2>&1 || dnf=yum
        # RHEL 계열(rocky·alma 등)은 sshpass 가 EPEL 에 있다. fedora 는 기본 저장소에 있다
        case "$pkg:$id" in sshpass:rhel|sshpass:centos|sshpass:rocky|sshpass:almalinux|sshpass:ol)
          printf '%s' "$dnf install -y epel-release && $dnf install -y $pkg"; return 0 ;;
        esac
        printf '%s' "$dnf install -y $pkg"; return 0 ;;
      suse|opensuse|opensuse-leap|opensuse-tumbleweed|sles) printf '%s' "zypper --non-interactive install $pkg"; return 0 ;;
      # Arch 는 부분 업그레이드(-Sy 뒤 설치)를 지원하지 않는다. 컨테이너에서 openssl 파일 충돌로 실패했다. 시스템 전체를 같이 올린다
      arch|manjaro) printf '%s' "pacman -Syu --needed --noconfirm $apkg"; return 0 ;;
      alpine) printf '%s' "apk add --no-cache $pkg"; return 0 ;;
    esac
  done
  return 1
}
linux_install() { # <패키지 이름> - 물어보고 설치. 0 이면 설치 명령이 성공했다
  local cmd
  cmd=$(linux_pkg_cmd "$1") || { say "  배포판을 알아보지 못했습니다 (/etc/os-release). 배포판의 패키지 관리자로 $1 를 설치하세요."; return 1; }
  need_root || { say "  root 가 아니고 sudo 도 없어 설치하지 않습니다. root 로 실행: $cmd"; return 1; }
  confirm "${SUDO}sh -c '$cmd'" || return 1
  # 설치 명령이 사용자 터미널 입력을 읽지 않게 막는다 (apt 가 터미널에 쌓인 입력을 먹었다). sudo 비밀번호는 /dev/tty 로 받는다
  ${SUDO}sh -c "$cmd" </dev/null || { say "  설치가 실패했습니다."; return 1; }
}
offer_python() { # 0 이면 PY 를 새로 정했다
  local cmd _p
  say
  say "python 이 없습니다. 훅(lang-guard, until-guard, kill-guard, report-guard, default-guard, remind-guard)에 씁니다. 지난 세션 검색은 jq 로도 됩니다."
  if is_windows; then
    if _p=$(find_win_python); then   # 깔려 있지만 PATH 에 없는 python. 훅에도 이 경로를 넣는다
      PY="$_p"; say "  PATH 에는 없지만 설치 위치에 있어 이것을 씁니다: $PY"; return 0
    fi
    command -v winget >/dev/null 2>&1 || { say "  winget 이 없습니다. https://www.python.org/downloads/ 에서 설치한 뒤 다시 돌리세요."; return 1; }
    cmd="winget install --id Python.Python.3.13 -e --scope user --accept-source-agreements --accept-package-agreements"
    confirm "$cmd" || return 1
    $cmd || { say "  winget 설치가 실패했습니다."; return 1; }
    if _p=$(find_win_python); then
      PY="$_p"; HOOK_PY="python"   # 새로 열리는 셸은 PATH 로 python 을 찾는다. 버전이 바뀌어도 훅이 안 깨진다
      say "  설치했습니다: $PY"; return 0
    fi
    say "  설치는 끝났지만 python.exe 를 찾지 못했습니다. 터미널을 다시 열고 이 스크립트를 다시 돌리세요."; return 1
  fi
  case "$(uname -s 2>/dev/null)" in
    Darwin*)
      command -v brew >/dev/null 2>&1 || { say "  brew 가 없습니다. https://brew.sh 로 brew 를 깔거나 https://www.python.org/downloads/ 에서 설치하세요."; return 1; }
      cmd="brew install python"
      confirm "$cmd" || return 1
      brew install python </dev/null || { say "  brew 설치가 실패했습니다."; return 1; } ;;
    *) linux_install python3 || return 1 ;;
  esac
  hash -r 2>/dev/null
  if _p=$(find_python); then PY="$_p"; say "  설치했습니다: $(command -v "$PY")"; return 0; fi
  say "  설치는 끝났지만 python 을 찾지 못했습니다. 터미널을 다시 열고 이 스크립트를 다시 돌리세요."; return 1
}
fetch() { # <URL> <저장 경로>
  if command -v curl >/dev/null 2>&1; then curl -fsSL --connect-timeout 15 --max-time 300 -o "$2" "$1"
  elif command -v wget >/dev/null 2>&1; then wget -q -T 60 -O "$2" "$1"
  else return 2; fi
}
latest_jq_tag() { # releases/latest 가 넘겨주는 주소에서 최신 안정판 태그를 읽는다 (사전 릴리스는 안 잡힌다)
  local u
  if command -v curl >/dev/null 2>&1; then
    u=$(curl -fsSLI -o /dev/null -w '%{url_effective}' --connect-timeout 15 --max-time 60 https://github.com/jqlang/jq/releases/latest) || return 1
  else
    u=$(wget -q -T 60 --max-redirect=5 -S --spider https://github.com/jqlang/jq/releases/latest 2>&1 | sed -n 's/^ *[Ll]ocation: *//p' | tail -1 | tr -d '\r')
  fi
  u="${u##*/tag/}"
  case "$u" in jq-[0-9]*) printf '%s' "$u" ;; *) return 1 ;; esac
}
jq_asset() { # 이 OS·아키텍처의 실행 파일 이름
  local os arch
  case "$(uname -s 2>/dev/null)" in
    Linux*) os=linux ;; Darwin*) os=macos ;; MINGW*|MSYS*|CYGWIN*) os=windows ;; *) return 1 ;;
  esac
  case "$(uname -m 2>/dev/null)" in
    x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; armv7l|armv7*) arch=armhf ;; i?86) arch=i386 ;; *) return 1 ;;
  esac
  [ "$os" = macos ] && [ "$arch" != amd64 ] && [ "$arch" != arm64 ] && return 1
  [ "$os" = windows ] && { printf '%s' "jq-windows-$arch.exe"; return 0; }
  printf '%s' "jq-$os-$arch"
}
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1
  else return 1; fi
}
install_jq_binary() { # 최신 안정판 실행 파일을 받아 체크섬이 맞을 때만 둔다
  local tag asset dir tmp want got name rc=1
  asset=$(jq_asset) || { say "  이 OS·아키텍처($(uname -s) $(uname -m))용 jq 실행 파일이 릴리스에 없습니다."; return 1; }
  tag=$(latest_jq_tag) || { say "  jq 최신 릴리스를 확인하지 못했습니다 (네트워크). 직접 받기: https://github.com/jqlang/jq/releases/latest"; return 1; }
  dir=$(jq_bin_dir); name=jq; is_windows && name=jq.exe
  confirm "https://github.com/jqlang/jq/releases/download/$tag/$asset 를 받아 sha256sum.txt 로 확인한 뒤 $dir/$name 에 둔다" || return 1
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/jq-dl.XXXXXX") || return 1
  if ! fetch "https://github.com/jqlang/jq/releases/download/$tag/$asset" "$tmp/$asset" \
     || ! fetch "https://github.com/jqlang/jq/releases/download/$tag/sha256sum.txt" "$tmp/sha256sum.txt"; then
    say "  내려받지 못했습니다 (curl 이나 wget, 네트워크를 확인하세요)."
  else
    # awk 가 없는 배포판이 있어(opensuse 컨테이너) 셸로 읽는다. 줄 모양: <해시>  <파일> 또는 <해시> *<파일>
    want=""
    while read -r h f; do [ "${f#\*}" = "$asset" ] && { want="$h"; break; }; done < "$tmp/sha256sum.txt"
    got=$(sha256_of "$tmp/$asset")
    if [ -z "$want" ] || [ -z "$got" ] || [ "$want" != "$got" ]; then
      say "  체크섬이 맞지 않아 버렸습니다 (기대 ${want:-없음}, 받은 것 ${got:-계산 못 함})."
    elif mkdir -p "$dir" && cp "$tmp/$asset" "$dir/$name" && chmod 755 "$dir/$name" && "$dir/$name" --version >/dev/null 2>&1; then
      rc=0
    else
      say "  $dir/$name 에 두지 못했거나 실행되지 않습니다."
    fi
  fi
  # 받은 파일은 이름을 적어 지운다
  rm -f "$tmp/$asset" "$tmp/sha256sum.txt"; rmdir "$tmp" 2>/dev/null
  [ "$rc" -eq 0 ] || return 1
  case ":$PATH:" in *":$dir:"*) ;; *)
    PATH="$dir:$PATH"; export PATH
    say "  $dir 가 PATH 에 없어 이번 실행에만 붙였습니다. 셸 설정(~/.bashrc 등)에 export PATH=\"$dir:\$PATH\" 를 넣으세요." ;;
  esac
  say "  설치했습니다: $dir/$name ($("$dir/$name" --version 2>/dev/null))"
}
offer_jq() {
  say
  say "jq 가 없습니다. eval(verify-impl/evals)과, python 이 없을 때 지난 세션 검색에 씁니다."
  if is_windows && command -v winget >/dev/null 2>&1; then
    local cmd="winget install --id jqlang.jq -e --accept-source-agreements --accept-package-agreements"
    confirm "$cmd" || return 1
    $cmd || { say "  winget 설치가 실패했습니다."; return 1; }
    find_jq && { say "  설치했습니다: $(command -v jq)"; return 0; }
    say "  설치는 끝났지만 jq.exe 를 찾지 못했습니다. 터미널을 다시 열면 잡힙니다."; return 1
  fi
  install_jq_binary
}
find_sshpass() { # PATH 또는 winget 설치 위치. 찾으면 이번 실행의 PATH 에 넣는다
  local d
  usable sshpass && return 0
  is_windows || return 1
  for d in "$(win_local)"/Microsoft/WinGet/Links "$(win_local)"/Microsoft/WinGet/Packages/xhcoding.sshpass-win32_*; do
    [ -x "$d/sshpass.exe" ] && { PATH="$d:$PATH"; export PATH; usable sshpass && return 0; }
  done
  return 1
}
offer_sshpass() {
  say
  say "sshpass 가 없습니다. verify-impl 이 비밀번호로 SSH 접속할 때 씁니다. SSH 키(VH_KEY)만 쓰면 필요 없습니다."
  if is_windows; then
    # Windows 는 winget 판(sshpass-win32)만 쓴다 (2026-11-13 결정). Git Bash 의 ssh 와는 물리지 않아 ssh-run.sh 가 Windows OpenSSH 를 고른다
    command -v winget >/dev/null 2>&1 || { say "  winget 이 없어 설치하지 않습니다. SSH 키(VH_KEY)를 쓰세요."; return 1; }
    local cmd="winget install --id xhcoding.sshpass-win32 -e --accept-source-agreements --accept-package-agreements"
    confirm "$cmd" || return 1
    $cmd || { say "  winget 설치가 실패했습니다."; return 1; }
    find_sshpass && { say "  설치했습니다: $(command -v sshpass)"; return 0; }
    say "  설치는 끝났지만 sshpass.exe 를 찾지 못했습니다. 터미널을 다시 열면 잡힙니다."; return 1
  fi
  case "$(uname -s 2>/dev/null)" in
    Darwin*)
      command -v brew >/dev/null 2>&1 || { say "  brew 가 없습니다. https://brew.sh 로 brew 를 깐 뒤 brew install sshpass 를 하거나 SSH 키(VH_KEY)를 쓰세요."; return 1; }
      confirm "brew install sshpass" || return 1
      brew install sshpass </dev/null || { say "  brew 설치가 실패했습니다."; return 1; } ;;
    *) linux_install sshpass || return 1 ;;
  esac
  hash -r 2>/dev/null
  usable sshpass && { say "  설치했습니다: $(command -v sshpass)"; return 0; }
  say "  설치는 끝났지만 sshpass 를 찾지 못했습니다."; return 1
}
HOOK_PY=""
[ -n "$PY" ] || offer_python
find_jq || offer_jq
find_sshpass || offer_sshpass

# 설치 전에 점검한다. 필수가 빠진 채로 깔아 두면 검증 도중에 알게 된다.
preflight
if [ "$PF_FAIL" -gt 0 ]; then
  say "필수 항목 ${PF_FAIL}개가 빠졌습니다. 위를 갖춘 뒤 다시 실행하세요."
  exit 1
fi

if [ -z "$MODE" ] && [ "$DRY" -eq 0 ]; then
  if symlink_works "$DEST"; then
    MODE="link"
  else
    link_failed_notice
    if ! ask; then
      say "복사로 설치하려면 --copy 를 붙여 다시 실행하세요."
      exit 1
    fi
    say "  1) 여기서 멈춥니다. 위 안내대로 조치한 뒤 다시 실행하세요 (권장)"
    if [ "$SCOPE" = global ]; then
      say "  2) 전역 대신 프로젝트 안에 복사로 설치합니다"
    else
      say "  2) 이 위치에 복사로 설치합니다"
    fi
    say "     복사는 링크가 아니라서 git pull 만으로는 반영되지 않습니다."
    say "     세션 시작 훅을 걸면 repo 를 당긴 뒤 다시 복사하고, 안 걸면 pull 한 뒤 이 스크립트를 다시 돌려야 합니다."
    say
    printf '선택 [1/2] (기본 1): '
    a=""; read -r a || a=""
    case "$a" in
      2) MODE=copy
         if [ "$SCOPE" = global ]; then
           printf '프로젝트 경로 (기본 %s): ' "$PWD"
           p=""; read -r p || p=""
           PROJDIR=$(cd "${p:-$PWD}" 2>/dev/null && pwd -P) || { echo "경로 없음" >&2; exit 2; }
           SCOPE=project; DEST="$PROJDIR/.claude"; MANIFEST="$DEST/$MANIFEST_NAME"
           say "  -> $DEST 에 복사로 설치합니다"
         fi ;;
      *) exit 1 ;;
    esac
    say
  fi
fi
[ -z "$MODE" ] && MODE="link"

# --- 설치 ---
PLACED=()
mine() { # <설치된 경로> <원본> - 이 repo 가 놓은 것인가
  local d="$1" src="$2" rel="${1#$DEST/}"
  # 링크 설치는 링크인지로 판단한다. 사용자가 링크를 지우고 자기 파일을 둔 경우
  # 설치 기록만 믿고 덮어쓰면 그 파일이 사라진다. 그건 충돌로 봐야 한다.
  if [ "$MODE" = link ]; then
    [ -L "$d" ] && [ "$(readlink -f "$d" 2>/dev/null)" = "$(readlink -f "$src" 2>/dev/null)" ] && return 0
    return 1
  fi
  # 복사 설치는 비교할 링크가 없다. 직전에 이 스크립트가 복사한 것만 갱신 대상이다.
  grep -qxF "mode=copy" "$MANIFEST" 2>/dev/null || return 1
  grep -qxF "path=$rel" "$MANIFEST" 2>/dev/null && return 0
  return 1
}

place_one(){ # <repo 상대경로> <설치 상대경로>
  local src="$REPO/$1" dst="$DEST/$2"
  [ -e "$src" ] || { say "  건너뜀 $2   (원본 없음: $1)"; return; }
  run mkdir -p "$(dirname "$dst")"

  if [ -e "$dst" ] || [ -L "$dst" ]; then
    if mine "$dst" "$src"; then
      say "  갱신   $2"
      run rm -rf "$dst"
    elif [ "$FORCE" -eq 1 ]; then
      say "  대체   $2   (기존 것을 $2.bak.$STAMP 로 옮김)"
      run mv "$dst" "$dst.bak.$STAMP"
    else
      say "  충돌   $2   (이 repo 가 놓은 것이 아닌 파일이 이미 있음)"
      CONFLICT=1
      return
    fi
  else
    say "  생성   $2"
  fi

  if [ "$MODE" = link ]; then
    run ln -sfn "$src" "$dst"
    # 링크가 됐는지 확인한다. 복사로 떨어지면 갱신이 안 되는데 모르고 지나간다.
    if [ "$DRY" -eq 0 ] && [ ! -L "$dst" ]; then
      say "  실패   $2   (링크가 아니라 복사가 됐습니다)"
      CONFLICT=1
      return
    fi
  else
    run cp -R "$src" "$dst"
  fi
  PLACED+=("$2")
}

say "설치: $REPO -> $DEST"
say "  범위: $([ "$SCOPE" = project ] && echo "프로젝트 ($PROJDIR)" || echo "전역")"
say "  방식: $([ "$MODE" = copy ] && echo "복사 (세션 시작 훅이 없으면 git pull 후 재실행 필요)" || echo "심볼릭 링크")"
say

for e in "${LINKS[@]}"; do place_one "${e%%:*}" "${e##*:}"; done

if [ "$CONFLICT" -eq 1 ]; then
  say
  say "일부를 설치하지 못했습니다."
  say "기존 것을 살펴본 뒤, 덮어써도 되면: $0 --force"
  exit 1
fi

if [ "$DRY" -eq 1 ]; then
  say
  say "  (dry-run) doc-write 가 쓰는 why-hwp 를 릴리즈에서 받았을 것입니다 (doc-write/scripts/fetch-why-hwp.sh)"
  say
  say "dry-run 이라 아무것도 바꾸지 않았습니다."
  exit 0
fi

# --- 설치 기록 ---
# --uninstall 이 무엇을 지울지 여기서만 정한다. 이름 규칙으로 추측하지 않는다.
# commit= 은 복사 설치가 어느 커밋을 복사했는지다. self-update.sh 가 repo 와 비교해 다시 깔지 정한다.
# autoupdate= 는 사용자가 손으로 넣는 줄이라 다시 설치해도 지킨다.
AUTOUPDATE=$(sed -n 's/^autoupdate=//p' "$MANIFEST" 2>/dev/null | head -1)
# hook-asked= 는 물어본 훅의 기록이다. 다시 설치해도 지킨다. 다시 묻지 않으려고 남긴다.
ASKED=$(sed -n 's/^hook-asked=//p' "$MANIFEST" 2>/dev/null)
COMMIT=$(git -C "$REPO" rev-parse -q --verify HEAD 2>/dev/null)
{
  echo "# jolla-s-super-skills 설치 기록. --uninstall 이 이 목록만 지운다."
  echo "mode=$MODE"
  echo "repo=$REPO"
  echo "scope=$SCOPE"
  [ -n "$COMMIT" ] && echo "commit=$COMMIT"
  [ -n "$AUTOUPDATE" ] && echo "autoupdate=$AUTOUPDATE"
  for a in $ASKED; do echo "hook-asked=$a"; done
  for p in "${PLACED[@]}"; do echo "path=$p"; done
} > "$MANIFEST"

# --- SessionStart 훅 (물어보고 넣는다) ---
# 커밋 훅과 같은 관례다 - 묻지 않고 깔지 않는다.
SET="$DEST/settings.json"
if grep -q "check-install.sh" "$SET" 2>/dev/null; then
  # 이미 걸려 있다. 다시 묻지 않는다. 기록은 위에서 새로 썼으므로 내 훅이라는 줄을 다시 적는다.
  # 예전 설치가 넣은 명령이면 새 명령으로 갈아 끼운다. 다른 훅은 그대로 둔다.
  echo "hook=SessionStart" >> "$MANIFEST"
  hook_edit "$SET" add SessionStart check-install.sh "$(hook_cmd "$DEST")"
  case $? in
    0)  say
        say "  SessionStart 훅을 새 명령으로 바꿨습니다: $SET"
        say "  이제 링크 검사 뒤에 자동 업데이트(self-update.sh)도 부릅니다. 끄려면 $MANIFEST 에 autoupdate=off" ;;
    10) : ;;
    *)  say
        say "  SessionStart 훅을 새 명령으로 바꾸지 못했습니다 (설정 파일을 읽을 수 없거나 도구가 없습니다)."
        say "  hooks.SessionStart 의 check-install.sh 항목을 이 명령으로 바꾸세요:"
        say "    $(hook_cmd "$DEST")" ;;
  esac
elif [ "$DRY" -eq 1 ]; then
  say
  say "  (dry-run) SessionStart 훅을 걸지 물었을 것입니다"
else
  say
  say "설치가 깨졌는지 알리고 skills 를 원격에 맞춰 두는 훅을 세션 시작 때 걸 수 있습니다."
  say "  하는 일: 설치한 ${#PLACED[@]}개가 살아 있는지 본다 (읽기만)"
  say "           1시간에 한 번 뒤에서 git fetch 하고, 받아 둔 origin/main 보다 뒤처졌으면"
  say "           main 이고 커밋 안 한 변경·앞선 로컬 커밋이 없을 때만 git merge --ff-only 로 당긴다"
  say "  깨졌거나 업데이트했거나 못 했을 때만 말합니다. 자동 업데이트만 끄려면 $MANIFEST 에 autoupdate=off"
  if [ -z "$PY" ] && [ -z "$PS" ]; then
    say
    say "  python 도 powershell 도 없어 $SET 을 안전하게 고칠 수 없습니다. 직접 넣으세요:"
    say "  hooks.SessionStart 에 type=command 로:"
    say "    $(hook_cmd "$DEST")"
  elif ! ask; then
    # 물어볼 수가 없어서 안 넣은 것이지 거절한 것이 아니다. 둘을 가려서 말한다.
    say
    if [ "$YES" -eq 1 ]; then say "  --yes 라 묻지 않고 건너뛰었습니다."
    else                      say "  터미널이 아니라 물어볼 수 없어 건너뛰었습니다."; fi
    say "  걸려면 터미널에서: $0 $([ "$SCOPE" = project ] && echo "--project $PROJDIR ")"
  else
    a=y
    printf '%s' "  $SET 에 넣을까요? [Y/n]: "; read -r a || a=""
    case "${a:-y}" in
      [Nn]*) say "  넣지 않았습니다. 직접 볼 때: $DEST/skills/shared/scripts/check-install.sh" ;;
      *)     if hook_edit "$SET" add SessionStart check-install.sh "$(hook_cmd "$DEST")"; then
               echo "hook=SessionStart" >> "$MANIFEST"
               say "  넣었습니다: $SET"
             else
               say "  넣지 못했습니다 (설정 파일을 읽을 수 없거나 도구가 없습니다). 그대로 두었습니다."
             fi ;;
    esac
  fi
fi

# --- 고를 수 있는 훅 (물어보고 넣는다) ---
# 훅 하나를 건다. 이미 걸려 있으면 지금 판의 명령으로 고쳐 쓰고 기록을 다시 적는다(기록은 위에서 새로 썼다).
# 한 번 물어본 훅(거절했거나 자동 업데이트가 알린 것)은 다시 묻지 않는다. --hook 으로 주면 건다.
# python 으로 기록·명령을 읽는 훅들이라 python 이 있을 때만 건다.
opt_hook() { # <이름>
  local name="$1" a cmd
  hook_info "$name" || return 0
  cmd=$("$HI_CMDF" "$DEST")
  if grep -q "$name.py" "$SET" 2>/dev/null; then
    echo "hook=$HI_KEY" >> "$MANIFEST"  # 이미 걸려 있다. 새로 쓴 기록에 다시 적는다
    [ "$DRY" -eq 1 ] && return 0
    hook_refresh "$name"
    case $? in
      0)  say; say "  $HI_TITLE($name)을 지금 판의 명령으로 고쳐 썼습니다: $SET" ;;
      10) : ;;
      *)  say; say "  $HI_TITLE($name)을 지금 판으로 고쳐 쓰지 못했습니다 (설정 파일을 읽을 수 없거나 도구가 없습니다). 옛 명령 그대로입니다." ;;
    esac
  elif [ "$DRY" -eq 1 ]; then
    say
    say "  (dry-run) $HI_TITLE($HI_EV)을 걸지 물었을 것입니다"
  elif [ -z "$PY" ]; then
    say
    say "  python 이 없어 $HI_TITLE($name)은 걸지 않습니다."
  elif [[ "$HOOKS" == *" $name "* ]]; then
    say
    hook_add "$name" "$cmd"; a=$?
    if [ "$a" -eq 0 ] || [ "$a" -eq 10 ]; then
      echo "hook=$HI_KEY" >> "$MANIFEST"; say "  --hook $name: $HI_TITLE을 넣었습니다: $SET"
    else say "  --hook $name: 넣지 못했습니다 (설정 파일을 읽을 수 없거나 도구가 없습니다)."; fi
  elif hook_asked "$name"; then
    say
    say "  $HI_TITLE($name)은 전에 물어본 훅이라 다시 묻지 않습니다. 걸려면 --hook $name 를 주세요."
  else
    say
    say "$HI_INTRO"
    say "  하는 일: $HI_WHAT"
    say "  $HI_NOTE"
    if ! ask; then
      say
      if [ "$YES" -eq 1 ]; then say "  --yes 라 묻지 않고 건너뛰었습니다. 걸려면 --hook $name 를 같이 주세요."
      else                      say "  터미널이 아니라 물어볼 수 없어 건너뛰었습니다."; fi
    else
      a=y
      printf '%s' "  $SET 에 넣을까요? [Y/n]: "; read -r a || a=""
      case "${a:-y}" in
        [Nn]*) echo "hook-asked=$name" >> "$MANIFEST"
               say "  넣지 않았습니다. 다음 설치부터는 묻지 않습니다. 걸려면 --hook $name 를 주세요." ;;
        *)     hook_add "$name" "$cmd"; a=$?
               if [ "$a" -eq 0 ] || [ "$a" -eq 10 ]; then
                 echo "hook=$HI_KEY" >> "$MANIFEST"
                 say "  넣었습니다: $SET"
               else
                 say "  넣지 못했습니다 (설정 파일을 읽을 수 없거나 도구가 없습니다). 그대로 두었습니다."
               fi ;;
      esac
    fi
  fi
}

for _h in $OPT_HOOKS; do opt_hook "$_h"; done
wrap_statusline

# --- 문서 도구 (why-hwp) ---
# doc-write 가 hwp/hwpx 를 읽고 그림을 PNG 로 만들 때 쓴다. 실행 파일은 repo 에 넣지 않고 여기서 받는다.
# 못 받아도 설치는 끝낸다. 나머지 skill 과 doc-write 의 다른 문서 작업은 이것 없이 된다.
say
say "[문서 도구] doc-write 가 쓰는 why-hwp"
FW="$DEST/skills/doc-write/scripts/fetch-why-hwp.sh"
if [ ! -f "$FW" ]; then
  say "  건너뜀 (doc-write 가 설치되지 않았습니다)"
elif ! bash "$FW"; then
  say "  why-hwp 를 받지 못했습니다. 설치는 그대로 끝냅니다."
  say "  hwp/hwpx 읽기·변환과 SVG -> PNG 만 못 하고, 다른 문서 작업은 됩니다."
  say "  나중에 받기: bash $FW"
fi

# --- 확인 ---
say
say "[확인]"
OK=1
for e in "${LINKS[@]}"; do
  d="$DEST/${e##*:}"
  if [ -e "$d" ]; then say "  ok   ${e##*:}"; else say "  실패 ${e##*:}"; OK=0; fi
done

say
if [ "$OK" -eq 1 ]; then
  if [ "$MODE" = link ]; then
    say "완료. 링크라서 이 repo 를 git pull 하면 바로 반영됩니다."
    grep -qxF "hook=SessionStart" "$MANIFEST" && say "세션 시작 훅이 조건이 맞을 때 알아서 당깁니다."
  elif grep -qxF "hook=SessionStart" "$MANIFEST"; then
    say "완료. 복사본이지만 세션 시작 훅이 repo 를 당긴 뒤 다시 복사합니다."
  else
    say "완료. 복사본이라 자동 반영되지 않습니다."
    say "갱신: cd $REPO && git pull && $0 $([ "$SCOPE" = project ] && echo "--project $PROJDIR" || echo "--global") --copy"
  fi
else
  say "일부가 설치되지 않았습니다. 위 목록을 확인하세요."
fi

if [ "$SCOPE" = project ]; then
  say
  say "이 프로젝트에서만 적용됩니다: $DEST"
  say "문서에 적힌 ~/.claude/skills/... 경로는 전역 설치 기준입니다."
  say "프로젝트 설치에서는 $DEST/skills/... 로 읽으세요."
  if [ "$MODE" = copy ]; then
    say
    say "복사본을 커밋하고 싶지 않으면 $PROJDIR/.gitignore 에 넣으세요:"
    say "  .claude/skills/"
    say "  .claude/agents/"
    say "  .claude/$MANIFEST_NAME"
  fi
fi

say
say "필요할 때만 쓰는 명령입니다. 지금 해야 할 것은 없습니다."
say "  커밋 훅     고칠 repo 마다 한 번. 시크릿·표기 규칙을 커밋 전에 거른다"
say "              $DEST/skills/hooks/install-hooks.sh <repo>"
say "  repo 프로필 그 repo 의 커밋 스타일을 읽어 기록한다"
say "              $DEST/skills/shared/scripts/repo-profile.sh <repo>"
say "  why-hwp     doc-write 의 hwp 도구. 못 받았을 때 다시, 새 릴리즈로 바꿀 때는 --force"
say "              bash $DEST/skills/doc-write/scripts/fetch-why-hwp.sh"
say "  설치 점검   링크가 깨졌는지 본다. 이상해 보일 때"
say "              $0 $([ "$SCOPE" = project ] && echo "--project $PROJDIR ")--check"
say "  해제        $0 $([ "$SCOPE" = project ] && echo "--project $PROJDIR ")--uninstall"
[ "$OK" -eq 1 ] || exit 1

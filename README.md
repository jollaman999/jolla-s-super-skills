<div align="center">

# The Super Power of jolla

**Claude Code 를 내 방식대로 일하게 만드는 규칙, skill, 훅 모음입니다.**

</div>

---

## 왜 만들었나

Claude Code 는 유능하지만 매번 같은 방식으로 일하지는 않습니다.
확인하지 않은 것을 단정하고, 시키지 않은 범위를 고치고, repo 마다 다른 커밋 스타일을 무시하고,
"에러가 없다" 를 "동작한다" 로 보고합니다.

이 repo 는 그 편차를 없앱니다.
좋은 습관을 매번 부탁하는 대신, **지킬 수밖에 없는 구조로 바꿔 두는 것**이 목표입니다.

문서에만 적힌 규칙은 세션이 바뀌면 지켜지기도 하고 안 지켜지기도 합니다.
그래서 훅이나 스크립트로 막을 수 있는 것은 문서에 맡기지 않습니다.

| 층위 | 무엇을 | 어떻게 |
|------|--------|--------|
| **규칙** | 추정 금지, 범위 준수, 응답 형식 | 모든 세션에 항상 로드됩니다. |
| **절차** | 실증 검증, 배포 반영 확인 | 승인 없이는 다음 단계로 못 넘어갑니다. |
| **차단** | 시크릿 유출, 커밋 메시지 규칙 | git 훅이 커밋 자체를 막습니다. |
| **근거** | repo 별 커밋·코드 스타일 | 스크립트가 로그에서 뽑아 표로 냅니다. |

## 설치

```sh
git clone https://github.com/jollaman999/jolla-s-super-skills.git ~/ai/skills
cd ~/ai/skills
./install.sh
```

클론 위치는 자유입니다. 실행하면 **어디에 설치할지 물어봅니다.**

**Windows 에서 cmd 나 탐색기로 시작했다면** `install.sh` 대신 `install.bat` 을 쓰세요.
Git Bash 를 찾아 넘겨주며, 아래 옵션은 그대로 전달됩니다. 자세한 것은 [Windows](#windows) 절에 있습니다.

| 범위 | 위치 | 적용 대상 |
|------|------|-----------|
| 전역 | `~/.claude` | 모든 프로젝트 |
| 프로젝트 | `<프로젝트>/.claude` | 그 프로젝트만 |

전역이 기본입니다. 전역 설정을 건드리기 싫거나, 팀 repo 에 규칙을 같이 두고 싶을 때
프로젝트를 고르세요. 파이프나 CI 처럼 물어볼 수 없는 자리에서는 전역으로 갑니다.

```sh
./install.sh --global                # 묻지 않고 전역
./install.sh --project ~/work/api    # 그 프로젝트에만
./install.sh --copy                  # 링크 대신 복사 (링크를 못 만드는 환경)
./install.sh --check                 # 환경과 설치 상태를 봅니다. 아무것도 안 바꿉니다.
./install.sh --dry-run               # 무엇을 할지만 봅니다.
./install.sh --force                 # 기존 파일을 .bak 으로 옮기고 덮어씁니다.
./install.sh --uninstall             # 이 스크립트가 설치한 것만 지웁니다.
```

심볼릭 링크로 걸기 때문에 repo 를 `git pull` 하면 바로 반영됩니다.
링크가 아닌 파일이 이미 있으면 건드리지 않고 멈춥니다.

**링크가 깨지면 아무 경고 없이 사라집니다.** repo 를 옮기거나 지우면 링크가 전부 끊기는데,
`ls` 로 봐도 링크는 멀쩡해 보이고 세션은 조용히 시작합니다. 없어진 skill 은 목록에서 그냥 빠지고,
`CLAUDE.md` 가 끊기면 작업 규칙 전체가 사라집니다.

```sh
./install.sh --check                                   # 지금 살아 있는지 본다
~/.claude/skills/shared/scripts/check-install.sh       # 같은 검사만 따로
```

설치 끝에 **세션 시작 때 이걸 자동으로 보는 훅을 걸지 물어봅니다.** 링크 검사는 읽기만 하고
깨졌을 때만 알립니다. 정상이면 아무 말도 안 합니다. 같은 훅이 이어서 [자동 업데이트](#업데이트)를 합니다.
`--uninstall` 이 이 훅도 지웁니다.

이어서 **답하는 언어가 어긋나면 바로 알려주는 훅**(`shared/scripts/lang-guard.py`, PostToolUse)을 걸지 물어봅니다.
도구를 부를 때마다 바로 앞 글을 보고, 사용자가 한국어로 쓰는데 그 글이 영어 문장이면 같은 턴 안에서
모델에게 알립니다. 규칙 문서에 적어 두었는데도 짧은 진행 줄("Now let me check ...")이 영어로 새서 넣었습니다.
코드 블록·경로·한 낱말짜리 조각은 보지 않고, 맞으면 아무 말도 안 합니다. python 이 있어야 합니다.
사용자가 `ㄱㄱ` 처럼 낱자로만 답해도 한국어로 봅니다. 긴 작업 중 사용자 발화가 기록 끝에서 멀어지면 그 세션에서 앞서 본 언어로 판정합니다.
도구를 부르지 않고 끝나는 마지막 답은 보지 않습니다. 판정은 `shared/scripts/test-lang-guard.sh` 로 시험합니다.

이어서 **횟수 상한 없는 대기 루프를 실행 전에 막는 훅**(`shared/scripts/until-guard.py`, PreToolUse, Bash 에만)을 걸지 물어봅니다.
Bash 명령에 상한 없는 `until` 루프나 `sleep` 이 든 `while` 루프가 있으면 실행하지 않고, 카운터를 넣는 법을
모델에게 돌려줍니다. 기다리던 대상이 죽으면 그런 루프는 세션이 끝날 때까지 남는데, 규칙 문서에 적어 둔 뒤에도
계속 나와서 넣었습니다. 루프 안의 수 비교(`[ $n -ge 60 ]`)나 루프 전체를 감싼 `timeout 600 bash -c '...'` 가 있으면 통과입니다.
조건 안의 `timeout`(`until timeout 20 ssh ...`)은 한 번 시도의 상한이라 통과시키지 않습니다. python 이 있어야 합니다.
같은 훅이 **검증 명령(`go test`·`make`·`pytest`·`bash -n` 등)과 `git commit` 을 한 호출에 넣은 것**도 막습니다.
`(go test ...; echo rc=$?) && git commit` 이나 `make | tail && git commit` 은 검증이 실패해도 커밋돼서, 실패한 커밋이 실제로 남았습니다.
판정은 `shared/scripts/test-until-guard.sh` 로 시험합니다.

이어서 **돌고 있는 작업을 거느린 프로세스를 끝내기 전에 확인받게 하는 훅**(`shared/scripts/kill-guard.py`, PreToolUse, Bash 에만)을 걸지 물어봅니다.
`kill`·`pkill`·`killall` 의 대상 아래에 돌고 있는 프로세스가 있으면 실행 전에 확인 창을 띄웁니다.
`timeout` 같은 감싸는 프로세스만 끝내면 안쪽은 산다고 믿고 끝냈다가 안쪽 시험까지 같이 끝난 일이 있었고,
규칙 문서로는 막히지 않아서 넣었습니다. 권한 확인을 건너뛰는 모드에서도 확인 창이 뜨고, `claude -p` 처럼 물을 사람이 없으면
실행하지 않고 이유를 모델에게 돌려줍니다. `/proc` 를 보므로 리눅스에서만 동작하고, 대상을 정할 수 없는 명령(`kill $PID`)은 통과시킵니다.
판정은 `shared/scripts/test-kill-guard.sh` 로 시험합니다.

이어서 **무언가를 기다리며 끝나는 응답의 끝 줄을 `대기 중:` 으로 채우게 하는 훅**(`shared/scripts/report-guard.py`, Stop)을 걸지 물어봅니다.
응답 끝 부분에 결정을 묻는 말("정해 주세요", "~할까요?", a/b 선택지)이 있거나 백그라운드 작업이 돌고 있는데 끝 줄이 `대기 중:` 이 아니면,
응답을 끝내지 못하게 하고 `대기 중: <무엇을 기다리는지>` 한 줄을 덧붙이게 합니다. 한 응답에 한 번만 알립니다.
백그라운드 작업을 기다리는데 언제 끝날지(`약 20분 뒤`, `15:00 쯤`, 모르면 모르는 이유)가 없으면 `대기 중:` 줄이 있어도 그것을 덧붙이게 합니다.
상태를 되물은 43건 중 9건이 "진행 중입니다" 뒤의 "얼마나 걸릴꺼 같아?" 였기 때문입니다.
보고 규칙 문서에 적어 두었지만 일주일치 보고 384건에서 이 줄이 한 번도 안 나왔고, "다 끝난거야?" 를 다시 묻는 일이 이어져서 넣었습니다.
판정은 `shared/scripts/test-report-guard.sh` 로 시험합니다.

이어서 **의도대로 도는 기본값·기능 스위치를 바꾸기 전에 확인받게 하는 훅**(`shared/scripts/default-guard.py`, PreToolUse, Edit·Write·MultiEdit·Bash)을 걸지 물어봅니다.
파일 수정이 설정 값(설정 파일의 key, 최상위 상수), 명령줄 플래그의 기본값, 참/거짓 스위치를 바꾸거나 지우면 실행 전에 확인 창을 띄웁니다.
Bash 로는 `git commit` 직전에 `git diff HEAD` 를 봅니다. heredoc·`sed -i` 로 고친 것은 이 단계에서야 잡힙니다.
"운영망에 문제 없게 고쳐줘" 에 결함만이 아니라 위험해 보이는 기능까지 묻지 않고 꺼 버린 일이 있었고, 규칙 문서로는 막히지 않아서 넣었습니다.
리터럴 값만 보고(다른 변수를 넣는 대입은 안 봄), 문서·스타일·번역 파일과 새로 만들거나 지운 파일은 보지 않습니다.
판정은 `shared/scripts/test-default-guard.sh` 로 시험합니다.

이어서 **미리 해 둔 지시를 잊지 않게 하는 훅**(`shared/scripts/remind-guard.py`, UserPromptSubmit)을 걸지 물어봅니다.
사용자 메시지에서 "끝나면 ~해", "~하면서 해", "앞으로", "병렬로", "이 브랜치에", "A 말고 B 쪽에" 같은 지시를 세션별로 모아 두고,
메시지가 올 때마다 Claude 에게 "이 세션에서 미리 해 둔 지시" 로 다시 보여 줍니다. 질문(물음표로 끝남)과 "계속해" 같은 진행 말, 붙여 넣은 글은 모으지 않습니다.
세션마다 오래된 것부터 8개, 24시간 안의 것만 설정 폴더의 `remind/` 에 둡니다. 대화가 길어져 요약돼도 파일에 남습니다.
2주치 세션에서 "끝나면 새버전으로 띄워" 를 한 세션에서 다섯 번 보내는 것처럼 같은 지시를 다시 보낸 경우가 18건 있어서 넣었습니다.
같은 목록을 메시지마다 붙이면 긴 세션에서 맥락에 쌓이므로, 새 지시가 생긴 메시지와 그 뒤 네 메시지마다 한 번만 붙입니다.
사용 한도(5시간·주간 중 큰 쪽)가 80% 를 넘으면 한도·초기화 시각과 이 PC 의 다른 Claude 세션 목록을 같이 붙입니다.
80% 부터는 팀원·eval·병렬 작업을 줄이고 큰 작업 전에 묻게, 90% 부터는 새로 띄우지 말고 알리게 합니다. 그 아래에서는 아무것도 붙이지 않습니다.
한도는 훅 입력에 없고 상태줄 입력에만 있어서, 상태줄 명령을 `shared/scripts/usage-tap.py` 로 감싸야 읽힙니다.
`python3 ~/.claude/skills/shared/scripts/usage-tap.py --wrap` 으로 감싸고 `--unwrap` 으로 되돌립니다. 감싸도 상태줄 모양은 그대로이고(원래 명령을 그대로 부름),
모델을 부르지 않으니 토큰을 쓰지 않습니다. `install.sh --uninstall` 은 감싼 것을 먼저 되돌립니다. 시험은 `shared/scripts/test-usage-tap.sh` 입니다.
판정은 `shared/scripts/test-remind-guard.sh` 로 시험합니다.

`--yes` 로 설치하면 이 여섯 훅은 묻지 않고 건너뜁니다. 같이 걸려면 `--hook lang-guard`, `--hook until-guard`, `--hook kill-guard`, `--hook report-guard`, `--hook default-guard`, `--hook remind-guard` 를 줍니다.

**python·jq·sshpass 가 없으면 설치할지 물어봅니다.** 실행할 명령을 보여 주고 `[Y/n]` 로 묻습니다.

| 무엇 | 쓰는 곳 | Windows | Linux | macOS |
|------|---------|---------|-------|-------|
| python | 위 훅들, 지난 세션 검색 (없으면 jq 로 대신 찾음) | winget (사용자 범위) | `/etc/os-release` 로 배포판 계열을 보고 apt·dnf(yum)·zypper·pacman(`-Syu`)·apk | brew |
| jq | eval(`verify-impl/evals`), python 이 없을 때 지난 세션 검색. 그 밖의 skill 은 jq 없이 동작 | winget, 없으면 실행 파일 | jq 릴리스의 최신 안정판 실행 파일을 `~/.local/bin` 에 | 실행 파일 |
| sshpass | verify-impl 의 비밀번호 SSH. SSH 키만 쓰면 필요 없음 | winget 판 `xhcoding.sshpass-win32` | 배포판 패키지 (RHEL 계열은 EPEL 을 먼저) | brew |

- 리눅스 패키지 설치는 root 가 아니면 `sudo` 를 붙입니다. sudo 가 없으면 명령만 보여줍니다.
- jq 실행 파일은 같은 릴리스의 `sha256sum.txt` 로 확인하고, 맞지 않으면 버립니다. Windows 는 Git Bash 가 PATH 에 넣는 `~/bin` 에 둡니다.
- winget 으로 깐 것은 터미널을 다시 열어야 PATH 에 잡혀서, 설치 위치에서 찾아 그 실행에 바로 씁니다.
- `--yes` 나 터미널이 아닌 실행에서는 설치하지 않고 명령만 보여줍니다.
이미 설치한 다른 PC 는 자동 업데이트가 새 훅을 알려 줍니다(아래 [업데이트](#업데이트) 2). 거는 것은 그 알림에 적힌 `install.sh --hook <이름>` 으로 합니다.

`install.sh` 를 다시 돌리면 훅마다 이렇게 합니다.

| 그 훅이 | 하는 것 |
|---------|---------|
| 이미 걸려 있음 | 지금 판의 명령·대상 도구·시간 제한으로 고쳐 씁니다. 같으면 손대지 않습니다. 명령이 부르는 python 이름은 원래 것을 그대로 둡니다 |
| 안 걸렸고 처음 봄 | 걸지 묻습니다 (터미널일 때) |
| 안 걸렸고 전에 물어봄 | 묻지 않습니다. 설치 때 "n" 으로 거절했거나 자동 업데이트가 알린 훅입니다. 설치 기록에 `hook-asked=<이름>` 으로 남고, 걸려면 `--hook <이름>` 을 줍니다 |

훅은 `settings.json` 에 넣습니다. 사용자 파일이라 **묻지 않고 넣지 않고**, 이미 있는 다른 훅은
그대로 둡니다. JSON 병합에는 `python` 을, 없으면 `powershell` 을 씁니다 (Windows Git Bash).
둘 다 없으면 넣을 명령만 출력합니다 - 손으로 자르지 않습니다.

마지막으로 **`doc-write` 가 쓰는 why-hwp 실행 파일을 받습니다.** hwp/hwpx 를 읽고 변환하는 도구라
repo 에 넣지 않고 GitHub 릴리즈에서 받아 SHA256SUMS 로 확인한 뒤 `doc-write/bin/` 에 둡니다.
못 받아도 설치는 끝나고 안내만 나옵니다. 폐쇄망이면 `WHY_HWP_BIN` 으로 직접 옮긴 파일을 가리킵니다
(자세한 것은 [`doc-write/README.md`](doc-write/README.md)).

**프로젝트 설치를 쓰면** 문서에 적힌 `~/.claude/skills/...` 경로를
`<프로젝트>/.claude/skills/...` 로 바꿔 읽으세요. 배치는 같습니다.

## 업데이트

세션 시작 훅을 걸었으면 skills 가 원격(`origin/main`)을 알아서 따라갑니다.
훅을 안 걸었으면(`--yes` 로 설치하면 안 걸립니다) 예전처럼 repo 에서 `git pull` 합니다.

세션이 시작될 때 훅은 링크 검사에 이어 `shared/scripts/self-update.sh` 를 부릅니다.
네트워크를 기다리지 않으므로 세션 시작이 늦어지지 않습니다.

1. 이미 받아 둔 `origin/main` 보다 뒤처졌으면, 아래가 모두 맞을 때만 `git merge --ff-only` 로 당깁니다.
   - 브랜치가 `main` 이다
   - 추적 파일에 커밋하지 않은 변경이 없다
   - `origin/main` 에 없는 로컬 커밋이 없다
   - 다른 세션이 업데이트하는 중이 아니다
2. 복사 설치(`--copy`)면 당긴 뒤 같은 범위로 `install.sh --copy` 를 뒤에서 다시 돌립니다.
   링크 설치면 `doc-write` 의 why-hwp 가 없거나 새 최소 버전보다 낮을 때만 뒤에서 다시 받습니다.
   어느 쪽이든 당긴 뒤(복사 설치는 다시 깐 뒤) `install.sh --refresh-hooks` 로 훅을 맞춥니다.
   걸린 훅은 지금 판으로 고쳐 쓰고, 안 걸렸고 처음 보는 훅은 화면에서 물을 수 없으므로 알리기만 합니다.
   한 번 알린 훅은 다시 알리지 않습니다. Claude 도 같은 알림을 받으므로, 대화에서 걸지 물어볼 수 있습니다.
3. 마지막 원격 확인이 1시간보다 오래됐으면 `git fetch` 를 뒤에서 띄웁니다 (최대 60초).
   받아 오면 그 자리에서 1·2 를 똑같이 합니다. 그래서 세션이 시작되고 몇 초 뒤 repo 가 새 커밋이 됩니다.
   이때 낸 알림은 화면에 쓸 수 없어서 `.jolla-skills.pending` 에 남겨 두었다가 다음 세션 시작 때 냅니다.
   그 세션은 시작 때 읽은 옛 `CLAUDE.md` 를 그대로 쓰고, 그 뒤에 여는 skill 파일은 새것을 읽을 수 있습니다.

뒤에서 받아 왔지만 그때 조건이 안 맞아 못 당긴 것은 다음 세션 시작의 1 이 마저 당깁니다.
주기를 바꾸려면 환경 변수 `SELF_UPDATE_CHECK_SEC` 에 초를 줍니다 (기본 3600).

조건이 하나라도 안 맞으면 아무것도 바꾸지 않고 이유만 알립니다. `reset`·`stash` 같은 강제 맞춤은 하지 않습니다.
repo 에서 직접 고치는 중인 작업(다른 세션의 커밋 안 한 변경 포함)을 날리지 않기 위해서입니다.
fast-forward 는 조건이 맞으면 잃는 것이 없습니다.

최신이면 아무 말도 안 하고, 바뀌었거나 못 바꿨을 때만 이런 한 줄이 나옵니다.

```
skills 를 1d19bef → c0d83b1 로 업데이트했습니다 (커밋 2개)
skills 가 원격보다 2커밋 뒤처졌지만 추적 파일에 커밋하지 않은 변경이 있어서 업데이트하지 않았습니다. 직접: git -C <repo> pull --ff-only
새 훅이 생겼습니다: 기본값 변경 확인 훅(default-guard). 하는 일: 파일 수정이나 git commit 이 ... 확인 창을 띄운다. 걸지는 사용자가 정합니다. 걸려면: <repo>/install.sh --global --yes --hook default-guard
```

이 줄은 세션 화면 위쪽에 뜨고, Claude 도 같은 내용을 받습니다. 훅이 평문을 내면 Claude 에게만 가고
화면에는 안 뜨기 때문에 `self-update.sh` 는 훅으로 불릴 때 알림을 Claude Code 훅 JSON
(`systemMessage` 는 화면에, `hookSpecificOutput.additionalContext` 는 Claude 에게)으로 냅니다.
훅으로 불린 것은 `CLAUDE_PROJECT_DIR` 가 있고 출력이 터미널이 아닌 것으로 가립니다.
터미널에서 `--quiet` 로 돌리면 예전처럼 평문입니다. 바뀐 것은 이 스크립트뿐이라 예전에 건 훅도
자동 업데이트로 이 동작을 받습니다. 다시 설치하지 않아도 됩니다. 다만 이 동작이 들어오는 바로 그 업데이트는
당기기 전의 옛 스크립트가 알리므로 그 한 번은 화면에 안 뜹니다.

링크 검사가 깨졌다는 알림도 같은 JSON 에 실립니다. 훅 출력에 JSON 이 둘이면 Claude Code 가 못 읽기 때문에
`check-install.sh` 는 훅으로 불릴 때 알림을 바로 내지 않고 `.jolla-skills.broken` 에 넘기고,
이어서 도는 `self-update.sh` 가 업데이트 알림 앞에 붙여 하나로 냅니다. `self-update.sh` 를 부를 수 없으면
(파일이 없거나, 그 기능 전에 건 훅이라 안 부르면) `check-install.sh` 가 스스로 JSON 으로 냅니다.
이것도 스크립트만 바뀐 것이라 다시 설치하지 않아도 됩니다.

검사 스크립트에 아예 닿지 못할 때(repo 를 옮기거나 지움)의 알림은 `settings.json` 의 훅 명령 안에 들어 있습니다.
**이 경우는 각 PC 에서 `install.sh` 를 한 번 다시 돌려야 화면에 뜹니다.** 다시 돌리기 전에는 예전처럼 Claude 에게만 갑니다.

못 당겼다는 알림은 같은 원격 커밋에 대해 한 번만 나옵니다. 원격에 새 커밋이 생기면 다시 나옵니다.

뒤에서 돈 원격 확인(`git fetch`)이 실패하면 다음 세션 시작 때 git 이 낸 첫 줄(인증 거부, 이름 풀이 실패,
시간 초과 등)을 한 줄 알립니다. 같은 실패가 이어지는 동안은 한 번만 알리고, 한 번 성공하면 다시 셉니다.

```
skills 원격 확인(git fetch)에 실패했습니다: git@github.com: Permission denied (publickey). (로그: ~/.claude/.jolla-skills.fetch.log)
```

주기를 기다리지 않고 지금 받아서 비교하려면:

```sh
~/.claude/skills/shared/scripts/self-update.sh --now
```

**끄려면** 설치 기록 `~/.claude/.jolla-skills.manifest` 에 한 줄을 넣습니다. 다시 설치해도 이 줄은 남고,
링크 검사는 그대로 합니다.

```
autoupdate=off
```

**이 기능이 생기기 전에 훅을 걸었다면 `install.sh` 를 한 번 다시 돌려야 합니다.** 훅 명령은 `settings.json`
에 들어 있어서 repo 를 당겨도 바뀌지 않습니다. 다시 설치하면 이 repo 가 넣은 훅만 새 명령으로 바꾸고,
다른 훅은 그대로 둡니다. 이미 훅을 걸겠다고 답한 설치라 다시 묻지 않습니다.

설정 디렉터리에는 `.jolla-skills.` 로 시작하는 파일이 생깁니다. 마지막 확인 시각(`lastcheck`), 알린 것(`notified`),
아직 못 낸 알림(`pending`), 링크 검사가 넘긴 알림(`broken`), 원격 확인 실패 이유(`fetchfail`), 잠금(`lock`),
뒤에서 돈 작업의 로그(`fetch.log`, `install.log`)입니다. `--uninstall` 이 같이 지웁니다.
원격 확인 실패를 한 번 알린 뒤에도 계속 뒤처져 있으면 `.jolla-skills.fetch.log` 를 보세요.

## Windows

네이티브 Windows 에서는 **Git for Windows 가 필요합니다.**
Claude Code 는 Git for Windows 가 있으면 Bash 도구를 Git Bash 로 실행하고,
없으면 PowerShell 만 씁니다. 이 repo 는 전부 bash 스크립트라 Git Bash 가 있어야 동작합니다.

**Cygwin 과 MSYS2 는 지원 대상이 아닙니다.** Claude Code 가 셸로 쓰는 것은 Git Bash 와
PowerShell 둘뿐입니다. Cygwin 은 경로 표기도 다릅니다 (`/cygdrive/c/...` 대 `/c/...`).

WSL 을 쓰신다면 리눅스와 같습니다. 아래는 네이티브 Windows 기준입니다.

**설치는 어느 쪽이든 결국 Git Bash 에서 돌아갑니다.** 여는 방법만 둘입니다.

- Git Bash 를 직접 열었다면 거기서 `./install.sh` 를 실행하세요.
- cmd 나 탐색기에서 시작했다면 `install.bat` 을 실행하세요. Git Bash 를 찾아 `install.sh` 로 넘겨줍니다.

`install.bat` 이 Git Bash 를 못 찾으면 무엇을 설치해야 하는지 알려주고 멈춥니다.
탐색기에서 더블클릭했을 때는 그 안내를 읽을 수 있도록 마지막에 키 입력을 기다립니다.
한글이 깨지지 않게 그 창의 코드페이지를 UTF-8(65001)로 바꾸고 **되돌리지 않습니다** -
되돌리는 순간 콘솔 버퍼가 지워져 방금 낸 안내가 통째로 사라지기 때문입니다.
바뀐 것은 그 창 하나뿐이고, 창을 닫으면 원래대로 돌아옵니다.

**`install.bat` 이 내는 안내만 영문입니다.** 코드페이지를 바꾼 배치 파일에 한글이 들어 있으면
cmd 가 파일 위치 계산을 놓쳐 뒤쪽 줄을 중간부터 실행합니다. 그래서 이 파일은 ASCII 로만 씁니다.
한글 안내는 Git Bash 로 넘어간 뒤 `install.sh` 가 냅니다.

설치했는데도 못 찾으면 경로를 직접 지정하세요.

```
set "CLAUDE_CODE_GIT_BASH_PATH=C:\Program Files\Git\bin\bash.exe"
```

같은 변수를 Claude Code 도 씁니다. 정식 설치본이 아닌 곳에 Git 을 두었다면
`settings.json` 의 `env` 에도 같이 넣어야 Bash 도구가 Git Bash 를 찾습니다.

문서에 적힌 `~/.claude/...` 는 Windows 에서 `C:\Users\<이름>\.claude\...` 입니다.
Git Bash 안에서는 `/c/Users/<이름>/.claude/...` 로 보입니다.

| 항목 | 필요 | 없으면 |
|------|------|--------|
| Git for Windows | 필수 | Bash 도구가 PowerShell 로 바뀌어 이 repo 의 스크립트가 하나도 실행되지 않습니다. |
| 심볼릭 링크 | 개발자 모드 또는 관리자 권한 | 설치 스크립트가 켜는 법을 알려주고, 복사로 설치할지 물어봅니다. |
| SSH 키 (`VH_KEY`) | 원격 검증을 쓸 때. Windows 의 기본 인증 방식입니다. | 비밀번호 방식으로 가야 하는데, 그건 `sshpass` 가 있어야 합니다. |
| `sshpass` | 비밀번호 SSH 를 쓸 때만. `winget install -e --id xhcoding.sshpass-win32` 로 깔고, 이때 접속은 Windows OpenSSH(선택적 기능의 OpenSSH 클라이언트)로 나갑니다. | 해당 항목이 `unknown` 으로 나옵니다. **키를 쓰는 쪽이 정석입니다.** 상태는 `install.sh --check` (cmd 면 `install.bat --check`) 가 알려줍니다. |
| `ip` (iproute2) | 쓰지 않습니다. Windows 에는 포트 자체가 없습니다. | 접속 실패 시 VPN egress 진단만 생략됩니다. |
| Docker Desktop | 컨테이너 헬스 체크를 쓸 때만 | 그 항목만 건너뜁니다. |

## 무엇이 들어 있나

| 구성 | 하는 일 |
|------|---------|
| [`CLAUDE.md`](CLAUDE.md) | 모든 프로젝트에 적용되는 작업 규칙입니다. 설치하면 매 세션 자동으로 읽힙니다. |
| [`design-first/`](design-first/) | 만들기 전에 무엇을 만들지 합의합니다. 요청 크기를 갈래로 나눠 그만큼만 절차를 태우고, 승인 전에는 코드를 쓰지 않습니다. |
| [`doc-write/`](doc-write/) | 문서가 산출물인 일을 맡습니다. 자료를 전부 읽고 담당·독자·그림·파일명을 한 번에 물은 뒤 쓰고, 그림과 hwp·md·pptx 결과물을 만들어 검증합니다. |
| [`plan-run/`](plan-run/) | 승인받은 계획서를 작업 단위로 실행합니다. 작업마다 팀원을 띄우고 진행을 파일에 남겨 컨텍스트가 날아가도 이어갑니다. |
| [`verify-impl/`](verify-impl/) | 실노드에 붙어 구현이 정말 실행되는지 검증합니다. 서브에이전트가 탐색·검증·반증·진단을 나눠 맡아 동시에 확인합니다. 지금 코드의 보안·락·성능 결함을 찾는 경로(`hunt`)도 있습니다. |
| [`deploy-verify/`](deploy-verify/) | 빌드부터 재기동까지 배포합니다. 되돌리기 어려운 단계마다 먼저 물어봅니다. |
| [`release-cut/`](release-cut/) | 태그를 찍고 릴리즈 노트와 바이너리를 올립니다. 따라가야 할 다른 repo 가 있으면 알려줍니다. |
| [`session-restore/`](session-restore/) | 재부팅 전에 도는 Claude 세션들을 적어 두고, 재부팅 뒤 tmux 세션으로 같은 디렉터리에서 대화를 이어 엽니다. 저장도 복원도 먼저 묻습니다. Linux 전용입니다. |
| [`agents/`](agents/) | verify-impl 과 plan-run 이 불러 쓰는 서브에이전트들입니다. 탐색·검증·반증·진단, 결함 찾기, 구현·대조를 나눠 맡습니다. |
| [`shared/`](shared/) | 여러 skill 이 같이 쓰는 도구입니다. 동시 세션 감지, 스냅샷, repo 스타일 파악, 지난 세션 검색, 연동 repo 스캔을 합니다. |
| [`hooks/`](hooks/) | 시크릿 유출과 잘못된 커밋 메시지를 커밋 시점에 막습니다. |
| [`CONTRIBUTING.md`](CONTRIBUTING.md) | 이 repo 를 고칠 때의 규칙입니다. 설치해서 쓰는 데는 필요 없습니다. |

각 폴더의 README 에 자세한 내용이 있습니다.

## 세 가지 원칙

**추정을 사실로 말하지 않습니다.**
코드가 그렇게 쓰여 있다는 것과 실제로 그렇게 동작한다는 것은 다른 주장입니다.
실행한 명령의 출력, 직접 접속해서 본 것, `file:line` 중 하나가 없으면 단정하지 않습니다.

**"에러가 없다" 는 통과가 아닙니다.**
가장 흔한 실패는 예외가 아니라 조용히 틀린 값을 내는 무음 실패입니다.
기대한 동작의 흔적이 관측돼야 통과입니다. 통과 판정에는 반증을 한 번 더 붙입니다.

**범위를 넘지 않습니다.**
지시받은 대상 밖은 고칠 게 보여도 보고만 합니다. 고칠지는 사람이 정합니다.

## 라이선스

[Apache License 2.0](LICENSE)

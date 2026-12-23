---
name: release-cut
description: 태그를 찍고 릴리즈 노트를 쓰고 바이너리를 올린 뒤, 이 릴리즈를 따라가야 할 다른 repo 가 어디인지 보고하는 데까지 간다. TRIGGER - "릴리즈 찍어줘", "태그 찍고 릴리즈", "vX.Y.Z 로 올려", "릴리즈 때리고 배포해". SKIP - 노드에 반영만 필요할 때(deploy-verify), 커밋·푸시만 할 때.
---

# release-cut

버전 갱신 → 변경 목록 → **릴리즈 노트 승인** → 커밋·태그 → **릴리즈 생성·바이너리** → CD 이미지 대기 → 연동 repo 보고 → 배포.

`deploy-verify` 와 짝이다. 이 skill 이 릴리즈를 만들고, `deploy-verify` 가 노드에 반영한다.
마지막 단계에서 넘긴다.

## 절대 규칙

1. **릴리즈는 승인 대상이다.** 태그를 찍기 전에 묻는다. 되돌리려면 태그 삭제 + force push 가 필요하다.
   > "릴리즈는 **내가 말하면 해**" / "릴리즈는 **제일 나중에** 찍어 지금은 임시로하고"
2. **릴리즈 노트는 공개된다.** 내부 IP·호스트명·사내 제품명·계정을 넣지 않는다. 커밋 훅은 커밋만 막고
   릴리즈 본문은 못 막는다. 여기서 걸러야 한다.
3. **버전이 여러 곳에 있으면 전부 올린다.** 하나만 올리고 릴리즈하면 실행 파일이 옛 버전을 보고한다.
4. **이전 릴리즈 형식을 그대로 따른다.** 내가 형식을 새로 정하지 않는다.
5. **릴리즈 전에 검증할 게 있으면 먼저 한다.** 태그는 검증 뒤에 찍는다.
6. **버전 커밋과 태그는 맨 마지막이다.** 코드·README·데모 GIF·측정 그래프처럼 이번 릴리즈에 들어갈 것이 모두 커밋된 뒤에 찍는다. 빌드나 녹화에 새 버전 표시가 필요하면 버전 값만 워킹트리에서 올려 두고 커밋은 미룬다.
7. **릴리즈 빌드를 시작하기 전에 실행 파일에 들어갈 커밋 해시를 확인한다.** 빌드 명령을 치기 직전에 `git rev-parse --short HEAD` 가 태그 커밋(마지막 커밋)과 같은지, 빌드에 넘길 해시 값(`FLOE_COMMIT` 같은 것)이 그 해시인지 보고, 그 두 줄을 사용자에게 보인 뒤에 빌드한다. 다르면 빌드하지 않는다.
   그래서 릴리즈 빌드는 마지막 커밋 뒤에 돌린다. 커밋이 남은 상태에서 미리 빌드하지 않는다. 빌드 캐시만 데우는 것도 해시가 다른 실행 파일을 만드는 일이라 하지 않는다.
   근거를 확인하지 않고 "미리 빌드해 두면 빨라진다" 고만 알렸다가, 커밋 해시가 달라지지 않느냐는 질문을 받고서야 Makefile 과 build.rs 를 읽은 적이 있다.

## 실행 그래프

| # | 단계 | 의존 | 게이트(통과조건) |
|---|------|------|------------------|
| 0 | **동시 세션 확인** | - | 다른 세션 없음 |
| 1 | **릴리즈 범위 확정** | 0 | 어느 repo 들, 어느 버전, 무엇부터 무엇까지 |
| 2 | 이전 릴리즈 형식 조사 | 1 | 노트 구조·분류·인용 대상 확보 |
| 3 | **버전이 적힌 곳 모두 갱신** | 1 | 코드·설정에 적힌 버전이 전부 새 값 |
| 4 | 변경 목록 수집 | 2 | 이전 태그 이후 커밋을 분류 |
| 5 | **노트 초안 승인** (블로킹) | 3,4 | 사용자가 본문을 확인 |
| 6 | 커밋 · 태그 · push | 5 | 태그가 원격에 올라감 |
| 7 | 릴리즈 생성 · 바이너리 첨부 | 6 | 릴리즈가 만들어지고 에셋 목록이 이전과 같음 |
| 8 | CD 이미지 대기 | 6 | 레지스트리에 새 태그가 보임 |
| 9 | **연동 repo 보고** | 8 | 따라가야 할 곳과 고칠 자리를 보고. 지목받았을 때만 반영 |
| 10 | 배포 | 9 | `deploy-verify` 로 넘긴다. |

## 0. 동시 세션 확인

태그와 릴리즈는 되돌리기 어렵다. 남이 같은 repo 에서 작업 중이면 내가 안 넣은 커밋이 태그에 들어간다.

```sh
~/.claude/skills/shared/scripts/session-guard.sh <repo> 10
git status --porcelain | head
```

| 상황 | 행동 |
|------|------|
| 다른 세션 없음 | 진행 |
| 있음, 또는 **확인 불가(exit 2)** | `git add -A` 를 쓰지 않는다. 경로를 지정해 add 하고, 태그에 무엇이 들어가는지 먼저 보여준다. |
| 워킹트리에 남의 미커밋 변경 | 그 분량은 빼고 간다. 태그는 커밋된 것만 가리킨다. |

절차 → `../shared/references/concurrent-sessions.md`

## 1. 릴리즈 범위 확정

여러 repo 를 한 번에 올리는 일이 잦다.

확인할 것:
- 어느 repo 들, 각각 어느 버전
- **기준 구간** - `v0.5.0 부터 지금까지` 인지 `직전 태그 이후` 인지. 여기서 갈리면 노트 전체가 어긋난다.
- 이미 있는 태그를 다시 찍는 것인지 (`태그 다시 찍어서 force push`) - 그러면 별도 승인이다.
- 릴리즈 전에 검증할 게 있는지

## 2. 이전 릴리즈 형식 확인

**먼저 릴리즈를 누가 만드는지 본다.** 6~8절이 여기서 갈린다.

```sh
grep -ln "tags:" .github/workflows/*.y*ml 2>/dev/null                  # 태그 push 로 도는 workflow 가 있나
grep -n "for-each-ref\|tag -l --format\|contents\|gh release create" .github/workflows/*.y*ml   # 노트를 어디서 읽나
command -v gh || echo "gh 없음"
```

| 본 것 | 릴리즈를 만드는 쪽 | 6절 태그 | 7절 | 8절 대기 |
|-------|--------------------|----------|-----|----------|
| 태그 push 로 도는 workflow 가 태그 메시지를 노트로 씀 (예: why-hwp) | Actions | `git tag -a <vX.Y.Z> --cleanup=verbatim -F <노트파일>`. 가벼운 태그면 노트가 비어 workflow 가 실패한다 | 하지 않는다. 직접 만들면 workflow 와 겹친다 | workflow 가 끝나고 릴리즈가 생길 때까지 |
| workflow 가 없거나 릴리즈를 안 만듦 | 내가 `gh release create` | `git tag <vX.Y.Z>` | 아래대로 | CD 가 있으면 그것 |

**`gh` 가 없는 PC 도 있다.** 그때 조회는 GitHub API 를 `curl` 로 본다 (공개 repo 는 토큰 없이 된다).

```sh
curl -fsS https://api.github.com/repos/<owner>/<repo>/releases/latest | python3 -c 'import json,sys;d=json.load(sys.stdin);print(d["tag_name"],[a["name"] for a in d["assets"]])'
curl -fsS "https://api.github.com/repos/<owner>/<repo>/actions/runs?per_page=1" | python3 -c 'import json,sys;r=json.load(sys.stdin)["workflow_runs"][0];print(r["status"],r["conclusion"])'
```

**형식을 지어내지 않는다.** 그 repo 의 직전 릴리즈를 그대로 본다.

```sh
gh release view --repo <owner>/<repo> "$(gh release list --repo <owner>/<repo> -L1 --json tagName -q '.[0].tagName')"
git tag --sort=-v:refname | head -5
git log --oneline -20 --format='%s'        # 커밋 제목 스타일(언어·접두사)
```

세션에서 실제로 쓰인 구조 → `references/notes.md`. 섹션 이름이 바뀐 전례가 있으니
**직전 릴리즈를 정본으로 삼는다.**

옛 섹션 이름과 이미 없어진 모듈을 노트에 그대로 적었다가 고친 적이 있다.

## 3. 버전이 적힌 곳 모두 갱신

버전은 코드 안에도 적혀 있다. 태그만 찍으면 실행 파일은 옛 버전을 그대로 말한다.

```sh
grep -rIn "v\?$OLD" --include='*.go' --include='*.yaml' --include='*.yml' \
  --include='*.json' --include='Makefile' --include='*.txt' . | grep -v vendor/ | head -20
```

| 형태 | 예 |
|------|-----|
| 실행 파일 버전 상수 | `agent/cmd/<name>/main.go` 의 버전 변수 |
| 버전 파일 | `edge-telegraf_version.txt` 같은 빌드 입력 |
| compose·차트의 자기 이미지 태그 | `docker-compose.yaml` |

**하위 컴포넌트 버전을 먼저 올린다.** agent 가 있는 repo 는 agent 버전 커밋이 릴리즈보다 앞이다.
실제 커밋: `agent: Bump the version to v0.6.1`.

## 4. 변경 목록 수집

직전 태그 이후 커밋을 모아 분류한다.

```sh
git log --oneline "$PREV..HEAD" --no-merges --format='%h %s'
```

이전 릴리즈의 분류를 그대로 쓴다 (세션에서 쓰인 것: New Features / Enhancements / Bug Fixes).
**분류를 못 하겠는 커밋은 묻는다.** 임의로 Bug Fixes 에 넣지 않는다.

머지 커밋과 남의 PR 커밋을 섞지 않는다. 그 repo 의 기존 노트가 어떻게 다뤘는지 본다.

## 5. 노트 초안 승인 (블로킹)

**본문 전체를 보여주고 승인받는다.** 승인 전에 태그를 찍지 않는다.

같이 짚을 것:
- `Tested With` 에 적는 연동 모듈 버전을 **어디 기준으로 썼는지** (실제 배포 스택 기준인 경우가 많다)
- 공개 노출 검사 결과 - 내부 IP·호스트명·사내 제품명·계정이 없다는 것
- AI 생성 문구, `🤖`, `## Summary` 같은 템플릿을 쓰지 않았다는 것

**같은 요청에 연동 repo PR(다른 repo 의 버전 올림 등)이나 공지 메일이 함께 있으면, 노트 본문과 PR 제목·본문, 메일 초안을 여기서 한 번에 보여주고 한 번만 승인받는다.**
위 공개 노출 검사는 PR 본문과 메일 초안에도 같이 건다. 9절에서는 다시 묻지 않으므로 검사할 자리가 여기뿐이다.
9절에서 그 PR 을 만들 때 다시 묻지 않는다. 다만 승인 뒤에 PR 내용이 바뀌면(버전·대상이 달라짐) 다시 묻는다.
PR 을 만드는 시점은 그대로 9절의 **CD 가 이미지를 다 만든 뒤**다.

노트를 승인받은 뒤 PR 초안에서 또 멈춰 같은 건으로 승인을 두 번 받은 적이 있다.

## 6. 커밋 · 태그 · push

```sh
git add <경로들>          # git add -A 를 쓰지 않는다
git commit -m "<그 repo 스타일>"
git tag <vX.Y.Z>                    # Actions 가 태그 메시지로 릴리즈를 만들면 git tag -a <vX.Y.Z> --cleanup=verbatim -F <노트파일> (2절 표)
git push origin <branch> && git push origin <vX.Y.Z>
```

**태그를 찍기 직전에 아직 안 끝난 것(녹화, 문서, 팀원 작업, 실기 확인)이 있는지 본다.** 있으면 끝난 뒤에 찍는다.
CI 를 일찍 돌리려고 태그부터 찍지 않는다. 태그 없이 브랜치에서 돌린다. GIF 가 남았는데 태그를 먼저 옮기자고 했다가 순서를 다시 지시받은 적이 있다.

**버전 커밋 뒤, 릴리즈를 공개하기 전에 새 커밋이 생기면 버전 커밋이 다시 맨 위에 오게 한다.**
push 전이면 버전 커밋을 새 커밋 뒤로 옮기고 태그를 그 커밋에 찍는다. 이미 push 했으면 force push 가 필요하니 아래처럼 묻는다.

이미 있는 태그를 옮기는 것이면 **다시 묻는다.** 남이 그 태그를 이미 받아 갔을 수 있다.

## 7. 릴리즈 생성 · 바이너리 첨부

**승인받은 노트로 릴리즈를 만든다.** 2절에서 Actions 가 릴리즈를 만든다고 봤으면 이 절은 건너뛴다. 노트는 6절의 태그 메시지에 이미 들어갔다.
그렇지 않은 repo 는 태그만 밀면 릴리즈가 생기지 않는다.

```sh
gh release create <vX.Y.Z> --repo <owner>/<repo> --title "<vX.Y.Z>" --notes-file <노트파일>
```

릴리즈에 바이너리를 올리는 repo 가 있다. **이전 릴리즈의 에셋 목록과 같은 조합인지 대조한다.**

```sh
gh release view <이전태그> --repo <owner>/<repo> --json assets -q '.assets[].name'
```

빠진 아키텍처가 있으면 그대로 두지 말고 알린다. `arm64` 는 빌드는 되는데 배포 경로가 없던 전례가 있다.

**빌드 전 확인(절대 규칙 7)에 더해, 올린 실행 파일마다 안에 든 커밋 해시와 버전이 태그 커밋과 같은지 다시 대조한다.** `<실행 파일> --version` 이 해시를 내면 그것을, 아니면 `strings <파일> | grep -c <태그 커밋 짧은 해시>` 로 본다. 아키텍처마다 한다.
빌드 스크립트가 해시를 다시 읽는 조건(`rerun-if-changed=.git/HEAD` 처럼)이 같은 브랜치의 새 커밋에는 안 걸리면, 미리 돌린 빌드의 옛 해시가 그대로 남는다. `.git/HEAD` 는 브랜치를 바꿀 때만 바뀌고 커밋으로는 안 바뀐다.
그래서 "다시 빌드하니 해시도 새로 들어간다" 는 실행 파일에서 확인한 뒤에만 말한다. Makefile 이 해시를 넘긴다는 것만 읽고 말했다가 사용자에게 지적받은 적이 있다.

## 8. CD 이미지 대기

태그를 밀면 CD 가 이미지를 만든다. **완성 전에 연동 repo 를 갱신하면 없는 이미지를 가리킨다.**

```sh
gh run list --repo <owner>/<repo> -L3
for i in $(seq 1 40); do            # 40 × 30s = 20분 상한
  gh run list --repo <owner>/<repo> -L1 --json status,conclusion -q '.[0]|.status+" "+(.conclusion//"-")'
  sleep 30
done
```

`gh` 가 없으면 2절의 `actions/runs` 조회를 같은 상한으로 돌린다. Actions 가 릴리즈를 만드는 repo 는 run 이 끝난 뒤 `releases/latest` 의 태그와 에셋이 이전 릴리즈와 같은 조합인지 본다 (7절의 에셋 대조).

**상한 없는 폴링을 하지 않는다.** 상한에 걸리면 멈추고 알린다.

## 9. 연동 repo 보고

여기가 가장 자주 빠진다. 릴리즈는 됐는데 그 버전을 가리키는 곳을 안 고쳐서, 배포는 성공하고
노드는 옛 이미지로 계속 뜨는 상태가 된다.

```sh
~/.claude/skills/shared/scripts/downstream-scan.sh <repo> -q
```

**이 도구의 명령·옵션을 설명하는 skill 문서도 연동 대상이다.** 새 명령이 들어간 릴리즈인데 skill 문서에 그 명령이 없으면, skill 은 있는 기능을 모른 채 우회한다.
why-hwp 에 `extract` 가 들어가 릴리즈됐는데 doc-write 의 `references/hwp.md` 명령 표에 없었다. 그 표와 skill 의 `MIN_VERSION` 을 같이 본다.

**보고만 한다. 고치지 않는다.** 연동 repo 는 지시받은 범위 밖이다.
어디를 어떻게 고쳐야 하는지까지 적어서 올리고, 사용자가 그 repo 를 지목하면 그때 반영한다.
절차 → `../shared/references/downstream.md`

사용자가 그 repo 를 함께 지목했으면(예: 연동 repo 의 compose 파일에 새 이미지 태그를 넣으라고 했으면) 반영까지 간다. 그때도 **CD 가 이미지를 다 만든 뒤**다.
없는 이미지를 가리키는 커밋을 먼저 밀지 않는다.

## 10. 배포

`deploy-verify` 로 넘긴다. 반영 확인까지가 그쪽 몫이다.
실제로 새 버전이 실행되는지는 `verify-impl` 이 본다.

## 마무리 보고

**맨 앞에 판정 블록을 둔다.** 사용자가 시킨 단계(태그·릴리즈·에셋·연동 repo·배포)마다 한 줄씩
`됨` / `안 됨` / `확인 필요` 로 적는다. 시켰는데 안 한 단계도 `안 함` 과 이유를 적는다.
배포까지 이어졌으면 `deploy-verify` 의 판정 줄을 이 블록에 합쳐 하나로 낸다 → `../shared/references/reporting.md` 6절

## 하지 말 것

- 승인 없이 태그·릴리즈 생성
- 이전 릴리즈를 안 보고 노트 형식을 새로 만들기
- 릴리즈 노트에 내부 IP·호스트명·사내 제품명·계정 넣기
- AI 생성 문구·템플릿 (`## Summary`, `🤖 Generated with`)
- 하위 컴포넌트(agent 등) 버전을 안 올리고 릴리즈
- 코드에 박힌 버전을 놔두고 태그만 찍기
- CD 이미지 완성 전에 연동 repo 버전 갱신
- 상한 없는 CD 폴링
- 연동 repo 반영을 승인 없이 하기
- 검증이나 이번 릴리즈에 넣을 것(GIF·README·그래프)이 남았는데 버전 커밋·태그부터 찍기
- 릴리즈했다고만 하고 어디에 무엇이 올라갔는지 안 남기기

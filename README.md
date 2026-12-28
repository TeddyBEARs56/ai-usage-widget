# AI 사용량

Claude·ChatGPT(Codex)·Gemini(Antigravity) 사용 한도를 화면 위에 계속 띄워 두는 작은 창. Codex 펫처럼 다른 창 위에 늘 떠 있고, 눌러도 지금 쓰는 프로그램의 초점을 뺏지 않는다. 맥과 Windows 판이 있다.

| 폴더 | 내용 | 사용법 |
|---|---|---|
| [`mac/`](mac/) | 맥 앱(Swift). Dock 에서 켜고 끈다 | [mac/README.md](mac/README.md) |
| [`windows/`](windows/) | Windows 앱(C# .NET 10, 맥에서 빌드). 작업 표시줄에서 켜고 끈다. 실행 파일은 Releases | [windows/README.md](windows/README.md) |
| [`icon/`](icon/) | 아이콘 원본 스크립트. 그림을 고치면 `zsh icon/make-icons.sh` 로 두 판의 아이콘을 한 번에 다시 만든다 | |
| [`i18n/`](i18n/) | 화면 글자 번역(한국어·English·日本語·简体中文). 두 판이 같은 `strings.json` 을 쓴다 | [언어](#언어) |
| `release.sh` | 새 판을 Releases 에 올린다 → 깔린 앱이 알아서 받아 바꾼다 | [자동 업데이트](#자동-업데이트) |

## 받기

| | 버전 | 받기 | 설치 |
|---|---|---|---|
| 맥 (macOS 14 이상, 애플 칩·인텔) | 2.2.3 | [AIUsage-mac-2.2.3.zip](https://github.com/TeddyBEARs56/ai-usage-widget/releases/download/mac-v2.2.3/AIUsage-mac-2.2.3.zip) | 압축을 풀고 「읽어 주세요 (Read me).txt」대로: 터미널에 `zsh ` 를 치고 `설치.sh` 를 끌어다 놓은 뒤 Enter |
| Windows 10·11 (64비트) | 1.7.1 | [AIUsage.exe](https://github.com/TeddyBEARs56/ai-usage-widget/releases/download/windows-v1.7.1/AIUsage.exe) | 실행 → 「Windows의 PC 보호」가 뜨면 **추가 정보 → 실행** → 「이 PC에 설치할까요?」 **예** |

한 번 깔면 그 뒤로는 앱이 새 판을 알아서 받는다([자동 업데이트](#자동-업데이트)). 지난 판은 [Releases](https://github.com/TeddyBEARs56/ai-usage-widget/releases). 위 링크는 `release.sh` 가 새 판을 올릴 때 고친다.

## 보이는 것

| 칸 | 뜻 |
|---|---|
| Claude 5시간·주간 | 남은 비율과 초기화 시각(↺). 초록 50% 이상, 노랑 20% 이상, 빨강 20% 미만 — Claude Code 상태 표시줄과 같은 기준 |
| ChatGPT 주간 | ChatGPT 플랜의 Codex 한도. 플랜에 5시간 한도가 있으면(Plus 등) 5시간 줄이 생긴다 |
| Gemini 5시간·주간(맥 2.0·Windows 1.5.0 부터) | Antigravity(구글 AI 구독)의 Gemini 모델 한도. 「모델별 한도」를 켜면 Antigravity 안의 Claude·GPT 모델 한도(「Claude·GPT 5시간」·「Claude·GPT 주간」)도 보인다. 아직 안 쓴 창은 초기화 시각이 「–」. [Antigravity CLI(`agy`)](#값의-출처두-판-공통)가 깔려 있고 로그인돼 있어야 하고, 그런 컴퓨터에서만 처음부터 켜져 있다 |
| 오른쪽 위 「방금·n분 전」 | 그 값을 마지막으로 받은 때 |
| 세션(맥 판, Windows 1.4.1 부터) | 이 컴퓨터에서 연 Claude Code·Codex 세션(터미널과 데스크톱 앱 모두)이 작업 중인지, 끝났는지, 내 입력을 기다리는지. 맥 2.0.2·Windows 1.5.2 부터 Gemini(Antigravity 데스크톱 앱·`agy`) 대화도 — Windows 판은 Antigravity 가 WSL 에 붙어 있을 때 그 안의 대화까지. 줄을 누르면 그 대화가 열린다. 열린 세션이 없으면 칸이 없어진다. 자세한 것은 [mac/README.md](mac/README.md#세션-목록)·[windows/README.md](windows/README.md#세션) |

ChatGPT 대화(웹·앱) 자체의 한도는 밖에서 읽을 방법이 없어 Codex 한도만 보여 준다.

창을 오른쪽 클릭해 「모양」에서 배경 투명도, 창 크기, 글자 크기를 각각 고른다. 선택은 다음 실행에도 유지된다(맥 1.7·Windows 1.4.0 부터). 맥 2.2.0 부터는 배경이 뒤 화면을 비추는 유리로 바뀌고, 배경 블러와 유리 색도 고를 수 있다. 맥 2.2.1 부터는 Dock 과 같은 유리를 쓰고 「글래시 효과」도 고를 수 있다(Windows 는 아직 없음).

같은 메뉴의 「보기」에서 세션·Claude·ChatGPT·Gemini 칸을 켜고 끄고, 「보기 → 칸 순서」에서 「○○ 위로」를 눌러 칸 순서를 바꾼다(처음엔 세션 → Claude → ChatGPT → Gemini, 회사 칸을 모두 끌 수는 없다). 숨긴 칸은 알리지 않고, ChatGPT 칸을 끄면 codex 를, Claude 칸을 끄면 `claude /usage` 를, Gemini 칸을 끄면 `agy` 를 띄우지 않는다. 칸 머리줄을 누르면 그 칸이 접힌다(세션은 개수만, 회사 칸은 주간 막대와 % 한 줄). 모두 맥 1.8·Windows 1.4.2 부터 두 판이 같고, Gemini 칸은 맥 2.0·Windows 1.5.0 부터.

마우스: 끌면 옮기고, 오른쪽 한 번이면 메뉴(두 번째 클릭을 기다려 0.5초쯤 뒤에 열린다), 오른쪽 두 번이면 간단 모드로 바뀐다. 새로고침은 메뉴의 「지금 새로고침」(맥은 ⌘R 도).

**간단 모드**는 Windows의 작업 표시줄과 macOS의 메뉴 막대에 서비스별 잔량을 보여 줍니다. **설정…** 에서 서비스마다 한도를 고정하거나, 잔량이 가장 적은 한도를 자동으로 선택하거나, **All gauges** 로 모든 한도를 볼 수 있습니다. **모양** 에서 여섯 가지 스타일을 미리 볼 수 있습니다. 마우스를 올리면 그 한도의 이름·남은 %·초기화 시각이 뜨고, 한 번 클릭하면 세션 패널이 열리고 닫히며, 오른쪽 클릭하면 같은 메뉴. 떠 있는 창과 간단 모드 사이는 오른쪽 두 번 클릭으로 오간다. 입력이 필요한 세션이 있으면 게이지 맨 앞에 주황 「!」. 세션 줄을 누르면 그 대화(Claude·Codex 데스크톱 앱, 또는 그 세션을 띄운 터미널)가 열린다. 크기는 「모양」의 「작업 표시줄 크기」·「메뉴 막대 크기」(크게·작게). 자세한 것은 [Windows README](windows/README.md#작업-표시줄-간단-모드)·[맥 README](mac/README.md#메뉴-막대-간단-모드).

## 값의 출처(두 판 공통)

- **Claude**: 세 곳에서 읽고, 가장 나중에 받은 값을 쓴다. Claude Code 로그인 토큰은 읽지 않는다.
  - **`claude /usage`(Windows 1.3.2·맥 1.8 부터)**: Codex 처럼 Claude Code 에게 직접 묻는다 — `claude -p "/usage" --output-format json --no-session-persistence --strict-mcp-config` 를 창 없이 잠깐 띄운다(2~5초). `--strict-mcp-config`(맥 2.1·Windows 1.6.0 부터)는 사용자가 설정한 MCP 서버(ssh·node 등)를 띄우지 않게 한다 — `/usage` 에는 필요 없는데 5분마다 접속하고 있었다. 환경 변수 `DISABLE_AUTOUPDATER=1` 로 이 실행에서는 Claude Code 가 스스로 업데이트하지 않는다(업데이트는 [CLI 자동 업데이트](#cli-자동-업데이트)가 쉬는 틈에 한다). `/usage` 는 모델을 부르지 않는 Claude Code 안의 명령이라 한도를 쓰지 않고, 인증은 Claude Code 가 한다. 대화 기록도 남기지 않는다(`~/.cache/ai-usage/claude-usage` 폴더에서 띄우므로 `~/.claude.json` 에 그 폴더 항목 하나가 생긴다). 받은 값은 상태 표시줄 기록과 같은 모양으로 `~/.cache/ai-usage/claude/usage-command.json` 에 남겨 같은 규칙으로 합치고, 초기화 시각도 있다. 모델별 주간 한도(예: 「Current week (Fable)」)가 있으면 주간 아래에 그 모델 이름으로 한 줄 더 보인다(Windows 1.3.3·맥 1.8 부터, 1시간 안에 받은 /usage 값일 때만).
    - **언제 묻나**: 앱을 켤 때, 이 PC 에서 Claude Code 가 응답했을 때(CLI·데스크톱 앱 Code 탭 모두 — `~/.claude/projects` 의 대화 기록이 바뀌는 것을 지켜본다: 응답이 끝나고 5초 잠잠하면, 긴 작업이면 30초마다, 두 번 사이는 1분 이상), 그리고 5분마다(claude.ai 웹·모바일·데스크톱 앱 Chat 처럼 이 PC 에 흔적이 없는 사용 몫). 「지금 새로고침」 하면 바로.
    - **어느 claude 를 쓰나**: Windows 는 `~\.local\bin\claude.exe`·npm 의 `claude.cmd`·PATH, 맥은 `~/.local/bin/claude`·`/opt/homebrew/bin`·`/usr/local/bin`·PATH. 없으면 Claude 데스크톱 앱이 품은 것(Windows `Claude-Data\claude_<id>\claude-code\<버전>\…\claude.exe`, 맥 `~/Library/Application Support/Claude…/claude-code/<버전>/…/claude.app`, 가장 높은 버전) — 그래서 데스크톱 앱만 써도 된다.
    - **안전장치**: 답에 모델을 부른 흔적(`num_turns`·비용 > 0)이 있으면 값을 버리고 `~/.cache/ai-usage/claude-usage-disabled`를 남긴다. 이 파일을 지우면 다시 묻는다. 파일을 쓸 수 없으면 현재 프로세스에서 조회를 멈추고 진단에 저장 실패 이유를 표시한다.
    - **기록**: 값이 바뀌었거나 실패했을 때만 `~/.cache/ai-usage/claude-usage.log` 에 계기(시작·활동·5분·새로고침)와 함께 한 줄. 오른쪽 클릭 메뉴에 「Claude /usage 확인 <시각>」과 실패 이유, `AIUsageStatus.exe --print` 에 결과·걸린 시간·쓴 claude 경로가 나온다.
    - **끄기**: Windows 는 레지스트리 `HKCU\Software\AIUsage` 의 `ClaudeUsage`(DWORD)=0, 맥은 `defaults write com.local.ai-usage-pet claudeUsage -bool false`. 두 판 모두 환경 변수 `AIUSAGE_CLAUDE_USAGE=0` 도 된다.
    - 결과는 사람이 읽는 영어 문장(`Current session: 8% used · resets Nov 20, 3:10pm (Asia/Seoul)`)이라 Claude Code 업데이트로 바뀔 수 있다. 2.1.347 부터는 `Current session: 37% used · 3h 16m of 5h · resets …` 처럼 사이에 칸이 더 붙는데, 맥 2.1·Windows 1.6.0 부터 그 칸을 건너뛰고 읽는다(그 전 판은 5시간·주간을 못 읽고 모델별 줄만 읽는다). 못 읽으면 「/usage 결과 형식을 읽지 못했습니다」로 알리고 나머지 두 출처만 쓴다.
  - **Claude Code 상태 표시줄**: 상태 표시줄이 받는 `rate_limits` 를 세션마다 `~/.cache/ai-usage/claude/<세션>.json` 에 남기고(맥은 앱의 `--statusline` 또는 `statusline.sh` 에서 그 옵션을 호출하는 한 줄, Windows 는 `AIUsageStatus.exe`), 창은 가장 최근 창(초기화 시각이 가장 늦은 것)에서 가장 많이 쓴 값을 쓴다. 초기화 시각이 있다. 다만 10분 안에 받은 `/usage` 값이 있으면, 같은 창에서 그보다 5포인트 넘게 높은 상태 표시줄 값은 낡은 값으로 빼고 쓴다(맥 2.0.1·Windows 1.5.1 부터). 한도가 예정보다 일찍 초기화돼도 서버가 주는 초기화 시각은 그대로라, 초기화 전 값이나 대화 없이 열린 세션이 다시 쓴 옛 값이 이겨 「1% 남음」에 멈추던 것을 막는다.
  - **Claude 데스크톱 앱 기록**: 데스크톱 앱이 사용량을 서버에서 받을 때마다 남기는 `plan-usage-history.json`(맥 `~/Library/Application Support/` 밑 `Claude-Data`·`Claude`·`Claude-3p` 와 그 하위 폴더, Windows 는 요즘 판(Microsoft Store 판 포함) `%LOCALAPPDATA%\Claude-Data\claude_<id>\`, 옛 판 `%APPDATA%\Claude\`). 데스크톱 앱을 쓰는 동안에만 쌓이고(4.5분에 한 번까지), 초기화 시각이 없다. 데스크톱 앱은 트레이(메뉴 막대) 아이콘을 오른쪽 클릭한 뒤 24시간 동안만 사용량을 계속 받고, 그 밖에는 앱을 켤 때 한 번만 받아 기록이 멈춘다 — 그럴 때 오른쪽 클릭 메뉴에 그렇게 알린다(맥은 1.8 부터). Claude Code 가 로그인한 조직(`~/.claude.json` 의 `oauthAccount.organizationUuid`)과 다른 계정의 기록은 쓰지 않는다. 상태 표시줄이 본 창이 그 기록 때도 열려 있었으면 그 초기화 시각을 이어 쓴다.
  - `/usage` 로 5분마다 묻기 때문에 claude.ai 웹·모바일에서 쓴 양도 5분 안에 반영된다(맥 1.7 이하는 Claude Code 도 데스크톱 앱도 한동안 안 쓰면 값이 멈춰 있었다).
  - 값이 하나도 없으면 Claude 칸에 이유를 쓴다: Claude Code 없음 / 상태 표시줄 연결 안 됨 / 연결이 끊김(앱을 옮김 등) / 상태 표시줄은 도는데 한도 값이 안 옴(구독 로그인이 아님 등) / 아직 대화 전. 상태 표시줄은 돌 때마다 `~/.cache/ai-usage/claude-statusline.json` 에 그 시각과 한도 값이 왔는지 남긴다.
  - `/usage` 글과 두 파일 모두 공식 문서에 없는 형식이라 Claude Code·데스크톱 앱 업데이트로 바뀔 수 있다.
- **계정을 바꿨을 때**: 한도는 계정마다 따로라 지금 로그인한 계정 값만 쓴다.
  - Claude: 상태 표시줄이 한도를 남길 때 그때 Claude Code 에 로그인한 계정(`~/.claude.json` 의 `oauthAccount` 사용자 id|조직 id)을 `account` 로 함께 적고, 창은 지금 계정과 같은 것만 쓴다. 계정이 안 적힌 옛 기록(1.5 이전, 또는 직접 만든 `statusline.sh` 의 jq 줄)은 지금 계정이 적힌 기록이 하나도 없을 때만, 그것도 계정을 바꾼 뒤 쓰인 것만 쓴다. 바뀐 때는 `~/.cache/ai-usage/accounts.json` 에 남는다.
  - ChatGPT: Codex 기록 첫 줄의 `creator_account_id` 가 지금 로그인(`~/.codex/auth.json` 의 `tokens.account_id` 만 읽는다)과 같은 기록만 쓴다. 15초마다 보다가 계정이 바뀌면 앞 계정 값을 버리고 5분을 기다리지 않고 바로 서버에 다시 묻는다.
  - Gemini: 마지막으로 받은 값에 적힌 계정(이메일의 SHA-256)으로 기록·알림을 나눈다. agy 에서 로그아웃하면 값을 쓰지 않는다.
  - 그래서 계정을 바꾼 직후 Claude 칸은 새 계정으로 Claude Code 에서 한 번 대화할 때까지 비어 있을 수 있다(앞 계정 값을 보여 주지 않는다). 로그아웃 상태면 어느 계정 값도 쓰지 않는다.
- **ChatGPT**: 5분마다 `codex app-server` 를 잠깐 띄워 `account/rateLimits/read` 로 묻는다(1초 정도, 인증은 codex 가 처리). Codex 를 쓰는 동안은 `~/.codex/sessions` 기록에 찍히는 값을 15초마다 읽는다. 둘 중 나중에 확인한 값을 쓴다.
- **Gemini(맥 2.0·Windows 1.5.0 부터)**: 5분마다(그리고 「지금 새로고침」·Gemini 칸을 켤 때) Antigravity CLI 에게 묻는다 — `agy -p "/quota" --output-format json --print-timeout 30s` 를 창 없이 잠깐 띄운다(5초쯤). `/quota` 는 모델을 부르지 않는 agy 안의 명령이라 한도를 쓰지 않고(토큰 0), 인증은 agy 가 한다. Gemini CLI 는 개인 구글 계정을 막아서 Antigravity CLI 를 쓴다.
  - **설치·로그인**: Antigravity CLI 를 깔고 터미널에서 `agy` 를 한 번 실행해 구글 계정으로 로그인한다. 앱은 맥 `~/.local/bin/agy`·`/opt/homebrew/bin`·`/usr/local/bin`·PATH, Windows `~\.local\bin\agy.exe`·PATH 에서 찾는다(맥의 cmux 처럼 앱 안에 둔 감싸개는 건너뛴다).
  - **로그인 전이면 묻지 않는다**(로그인 창이 뜨지 않게): agy 가 남기는 자격 증명 항목이 있는지만 본다 — 맥은 키체인의 `gemini`/`antigravity` 항목, Windows 는 자격 증명 관리자의 `gemini:antigravity`. 비밀값은 쓰지 않는다. agy 가 없거나 로그인 전이면 Gemini 칸에 그 이유가 나온다.
  - **받은 값**: `~/.cache/ai-usage/gemini.json`. 남은 비율(`remaining_fraction`)을 사용률로 바꾸고, 「Gemini Models」 묶음이 칸의 5시간·주간 줄, 「Claude and GPT models」 묶음이 「Claude·GPT」 모델별 줄이 된다. 아직 안 쓴 창은 agy 가 초기화 시각을 1970-01-01 로 주므로 모름(「–」)으로 둔다.
  - **계정**: agy 의 기록(`--log-file` 로 `~/.cache/ai-usage/gemini-agy.log` 에 받고 읽은 뒤 바로 지운다)에서 로그인한 이메일을 찾아 SHA-256 만 남긴다(이메일 자체는 남기지 않는다). 계정마다 기록·알림을 나누는 데만 쓴다. agy 자신의 기록 폴더(`~/.gemini/antigravity-cli/log`)에는 실행마다 파일이 쌓이지 않는다.
  - **안전장치**: 답에 모델을 부른 흔적(`num_turns`·`total_tokens` > 0)이 있으면 값을 버리고 `~/.cache/ai-usage/gemini-quota-disabled` 를 남긴다. 이 파일을 지우면 다시 묻는다. 오른쪽 클릭 메뉴 「자세히」에 「Antigravity /quota 확인 <시각>」과 실패 이유, `--print`(Windows `AIUsageStatus.exe --print`)에 결과·걸린 시간·쓴 agy 경로가 나온다.
  - `/quota` 의 JSON 도 공식 문서에 없는 형식이라 agy 업데이트로 바뀔 수 있다. 못 읽으면 「Antigravity 한도를 읽지 못했습니다」로 알린다.
  - **agy 스스로 업데이트하지 않게**(맥 2.1·Windows 1.6.0 부터): agy 는 마지막 확인이 15분 넘었으면 실행될 때마다 뒤에서 업데이트 도우미(`agy --bg-updater`)를 띄우고, 그것이 새 콘솔로 `agy --version` 을 돌린다. Windows 에서 기본 터미널이 Windows Terminal 이면 그 콘솔이 터미널 창으로 넘어가 순간 반짝이며 초점을 가져갔다(15~20분마다). 그래서 `/quota` 를 물을 때는 환경 변수 `AGY_CLI_DISABLE_AUTO_UPDATE=true` 를 주고, 업데이트는 [CLI 자동 업데이트](#cli-자동-업데이트)가 쉬는 틈에 `agy update` 로 한다.

규칙을 바꿀 때는 두 판을 같이 고친다: 맥 `mac/AIUsagePet.swift`, Windows `windows/Shared/Usage.cs`.

**창 없이 띄우기(Windows 1.6.0 부터)**: claude·codex·agy(와 그 업데이트)는 화면에 없는 데스크톱(`AIUsageHidden`)에서 띄운다(`windows/Shared/HiddenProcess.cs`). 그 CLI 가 다시 띄우는 프로그램이 창을 만들어도 지금 화면에 나오지 않고 초점도 가져가지 못한다. 다만 새 콘솔이 Windows Terminal 로 넘어가는 것은 터미널이 제 화면에 열어서 이것으로 막지 못한다 — 그래서 위처럼 그런 것을 띄우는 자동 업데이트를 끈다. 데스크톱을 만들지 못하면 예전처럼(`CreateNoWindow`) 띄우고 `~\.cache\ai-usage\hidden-desktop.log` 에 남긴다. 시험: 환경 변수 `AIUSAGE_HIDDEN_DESKTOP=0` 이면 예전처럼.

## 한도 알림과 사용 추이

맥 1.7·Windows 1.4.0 부터 창을 오른쪽 클릭해 「한도 알림」을 켜거나 끈다. 기본값은 켜짐이다. Gemini 5시간·주간도 맥 2.0·Windows 1.5.0 부터 같은 규칙으로 알린다(「Gemini 5시간 한도 8% 남음」). 5시간·주간 등 각 한도에서 처음 10% 이하로 남으면 한 번 알린다. 초기화 시각을 알면 그 시각부터 60분 이내에 확인한 초기화도 한 번 알린다. 초기화 시각을 모르면 첫 알림의 관측 시각에서 창 길이가 지난 뒤 새 관측부터 남은 한도를 다시 판단한다.

Windows 1.4.0·맥 1.8 부터 「모델별 한도 보이기 (Fable 등)」는 처음에 켜져 있어 작은 창과 메뉴 상세에 모델별 주간 한도가 표시된다. 「모델별 한도도 알림」은 처음에 꺼져 있다. 「한도 알림」이 켜져 있으면 모델 줄을 숨긴 상태에서도 모델별 알림을 받을 수 있다. Gemini 의 「Claude·GPT 5시간」·「Claude·GPT 주간」도 모델별 줄이라 이 스위치를 따른다. 사용 추이와 35일 기록에는 전체 주간 한도만 들어간다.

「사용 추이…」를 열면 현재 계정의 주간 한도를 볼 수 있다(켜 둔 회사마다 한 장 — Gemini 주간도 맥 2.0·Windows 1.5.0 부터, 카드가 셋이면 창이 한 장만큼 높아진다). 「이번 주」는 지금까지의 사용률과 예상 소진 시각을, 「지난 4주」는 하루에 쓴 비율을 보여 준다. 흐린 막대는 대략적인 값이며 ↺는 초기화된 날이다. 한도가 예정보다 일찍 초기화되면 `/usage` 값이 그때까지의 최고보다 10포인트 넘게 떨어진 때부터 이번 주를 다시 세고, 그날에 ↺를 붙인다(맥 2.0.1·Windows 1.5.1 부터). 주간 기록은 `~/.cache/ai-usage/history.jsonl`에 35일간 보관한다. 창 크기는 두 판 모두 고정이고, Windows 판(1.4.2 부터)은 맥 판처럼 어두운 제목 줄과 둥근 모서리로 그린다.

## 언어

한국어·English·日本語·简体中文. 처음엔 맥·Windows 의 언어를 따르고(그 밖의 언어면 영어), 창 오른쪽 클릭 → 「언어 (Language)」 에서 고르면 기억한다. 창·메뉴·알림·Claude Code 상태 표시줄(이 앱을 상태 표시줄로 건 경우) 글자가 바뀐다. 맥은 Finder·Dock 의 앱 이름도 시스템 언어를 따른다(AI Usage · AI 使用量 · AI 用量). 맥 설치 묶음의 안내는 한국어·영어를 함께 쓴다.

- 번역은 [`i18n/strings.json`](i18n/strings.json) 하나: 코드가 쓰는 한국어 문장이 열쇠이고 `{0}` `{1}` 은 끼워 넣을 값. 맥은 앱 Resources 에, Windows 는 실행 파일 안에 들어간다.
- 문구를 고치거나 새로 넣으면 같은 열쇠로 `en`·`ja`·`zh-Hans` 를 함께 넣고 `zsh i18n/check.sh` 로 빠진 번역·`{0}` 자리를 확인한다. 번역이 없으면 영어, 그것도 없으면 한국어로 나온다.
- 고른 언어: 맥은 앱 설정 `language`, Windows 는 `%USERPROFILE%\.cache\ai-usage\language`(`auto` 또는 `ko`·`en`·`ja`·`zh-Hans`). 시험할 때는 `AIUSAGE_LANG=en` 으로 띄운다.
- 앱 파일 이름(`AI 사용량.app`)과 Windows 시작 메뉴 바로 가기 이름은 언어와 상관없이 그대로다(Claude Code 연결 경로·이미 깐 바로 가기가 어긋나지 않게).

## 자동 업데이트

앱은 켠 뒤 1분, 그 뒤 6시간마다 이 저장소의 Releases 를 본다(GitHub API, 로그인 없이). GitHub 이 조회 한도(인터넷 주소마다 시간당 60번)로 거절하면 한도가 풀리는 때, 연결이 안 되면 30분 뒤에 다시 본다(맥 2.2.3·Windows 1.7.2 부터). 자기 판보다 높은 판이 있으면 묻지 않고 받아서 바꾸고 다시 띄운다 — 창이 1~2초 사라졌다 같은 자리에 다시 뜬다. 메뉴 「업데이트 확인 (지금 <버전>)」을 누르면 바로 확인하고, 최신이면 그렇다고 알려 준다.

| | 맥 | Windows |
|---|---|---|
| 태그 · 올리는 파일 | `mac-v<버전>` · `AIUsage-mac-<버전>.zip`(설치 묶음 그대로) | `windows-v<버전>` · `AIUsage.exe` |
| 받은 뒤 검사 | SHA-256(GitHub 이 주는 값), 번들 id, 앱 버전 = 태그, 서명, `--version` 실행 | SHA-256, exe 파일 버전 = 태그 |
| 바꾸는 법 | 지금 앱을 같은 폴더 `.<이름>.app.old` 로 비키고 새 앱을 그 자리에 → 앱이 꺼지면 옛 것을 지우고 다시 띄움. 로그인 항목이었으면 새 앱이 다시 등록 | 받은 exe 를 `--apply-update <pid>` 로 띄움 → 지금 창이 꺼지면 받은 exe 가 설치 폴더에 자신을 복사하고 다시 띄움 |
| 바꾸지 않을 때 | `.app` 이 아니거나 쓸 수 없는 폴더·격리된 임시 위치에서 실행 중 | 설치 폴더(`%LOCALAPPDATA%\Programs\AIUsage`)가 아닌 곳에서 실행 중 |
| 끄기 | `defaults write com.local.ai-usage-pet autoUpdate -bool false` | 레지스트리 `HKCU\Software\AIUsage` 의 `AutoUpdate`(DWORD)=0 |
| 기록 | `~/.cache/ai-usage/update.log` | `%USERPROFILE%\.cache\ai-usage\update.log` |

맥 1.4·Windows 1.1.0 부터 들어 있다. 그 전 판은 한 번만 손으로 새 판을 깔면 된다.

**새 판 올리기**(맥에서): 버전을 올려 커밋·push 한 뒤

```bash
zsh release.sh mac "바뀐 점"        # mac/Info.plist 의 CFBundleShortVersionString(예 1.4 → 1.5)과 CFBundleVersion 을 먼저 올린다
zsh release.sh windows "바뀐 점"    # windows/AIUsage·AIUsageStatus 의 csproj <Version>(예 1.1.0 → 1.1.1)을 먼저 올린다
```

Windows 판은 Windows 에서도 올릴 수 있다(같은 검사·같은 순서, `gh` 필요): `powershell -ExecutionPolicy Bypass -File windows\release.ps1 "바뀐 점"`. 맥 판도 맥 없이 올릴 수 있다: `gh workflow run mac-release.yml -f notes="바뀐 점"` — GitHub 의 맥 머신이 `release.sh mac` 을 그대로 돌린다([`.github/workflows/mac-release.yml`](.github/workflows/mac-release.yml), 버전을 먼저 올려 push 해 둘 것). 이때는 README 받기 링크를 고치지 않으므로(`AIUSAGE_SKIP_README`), 올린 뒤 받기 표의 맥 줄을 새 판으로 고쳐 직접 커밋한다.

맥 판 빌드 확인은 Windows 에서도 된다: GitHub 의 맥 머신(Actions, 공개 저장소라 무료)이 [`.github/workflows/mac-build.yml`](.github/workflows/mac-build.yml) 로 컴파일하고, 설치 묶음 zip 과 창·세션 패널·메뉴 막대 게이지 캡처(예시 값)를 artifact `mac-build` 로 남긴다. `mac/`·`i18n/` 을 바꾼 push 마다 저절로 돌고, 손으로는 `gh workflow run mac-build.yml` → `gh run watch` → `gh run download -n mac-build`. 메뉴처럼 캡처되지 않는 화면은 맥에서 직접 봐야 한다.

`release.sh` 는 커밋 안 한 변경이 있거나 push 전이거나, 같은 버전·더 낮은 버전이면 멈춘다. 앱은 버전이 높을 때만 바꾸므로 버전을 안 올리고 올리면 아무도 안 바뀐다. 시험할 때는 `AIUSAGE_UPDATE_FEED`(Releases 목록 주소)·`AIUSAGE_UPDATE_DELAY`(첫 확인까지 초)로 바꿀 수 있다. 맥은 터미널에서 `AIUsagePet --check-update`(보기만)·`--update`(바로 바꾸기)도 된다.

## CLI 자동 업데이트

맥 2.1·Windows 1.6.0 부터 앱이 값을 묻는 CLI 세 개도 알아서 최신으로 둔다 — Claude Code(`claude update`), Codex(`codex update`), Antigravity(`agy update`). Claude Code 는 `~/.claude.json` 의 `autoUpdates` 가 꺼져 있거나, 쓰는 동안 실행 파일이 잠겨 있으면(Windows) 스스로 업데이트하지 못해 몇 주씩 뒤처지기도 한다.

- **언제**: 앱을 켠 뒤 10분, 그 뒤 도구마다 6시간마다 확인한다. Claude Code 는 거의 매일 새 판이 나와서 하루 몇 번이면 충분하고, 더 자주 보면 CLI 를 띄우는 횟수만 는다.
- **쉬고 있을 때만**: 그 도구의 [세션](#보이는-것)이 하나라도 「작업 중」·「입력 필요」(또는 「알 수 없음」)면 미루고, 모두 끝난 채로 5분이 지나면 그때 한다. 도구마다 따로다(Claude 세션이 작업 중이어도 agy 는 업데이트한다). 그 도구에 값을 묻는 중이면 끝나길 기다리고, 업데이트하는 동안은 그 도구에 값을 묻지 않는다. 한 번에 하나씩.
- **무엇을**: 값을 물을 때 쓰는 것과 같은 실행 파일 — 다만 앱 안에 든 것(Claude 데스크톱 앱이 품은 claude, ChatGPT·Codex 앱 안의 codex, Microsoft Store 판)은 그 앱이 업데이트하므로 건너뛴다. npm·Homebrew 로 깐 것은 각 CLI 의 `update` 가 그 패키지 관리자로 바꾼다.
- **창 없이**: 값을 물을 때와 같이 보이지 않게 띄운다(Windows 는 [화면에 없는 데스크톱](#값의-출처두-판-공통)). 앞뒤로 `--version` 을 물어 바뀐 판을 적는다.
- **기록**: `~/.cache/ai-usage/cli-update.log`(Windows `%USERPROFILE%\.cache\ai-usage\cli-update.log`)에 「Claude Code 2.1.329 → 2.1.347」「agy 최신 1.5.31」「Codex 실패(끝 코드 1): …」처럼 한 줄씩, 미루거나 건너뛸 때도 한 번씩. 메뉴 「설정」 → 「CLI 자동 업데이트」에 마우스를 올리면 도구마다 마지막 결과(없으면 다음 확인 시각)가 보인다.
- **끄기**: 메뉴 「설정」 → 「CLI 자동 업데이트 (Claude·Codex·agy)」 체크를 끈다(맥 `defaults write com.local.ai-usage-pet cliAutoUpdate -bool false`, Windows 레지스트리 `HKCU\Software\AIUsage` 의 `CliAutoUpdate`(DWORD)=0). 끄면 값을 물을 때 CLI 스스로의 업데이트도 꺼 둔 채라, 손으로 업데이트해야 한다.
- 시험: `AIUSAGE_CLI_UPDATE_DELAY`(첫 확인까지 초)·`AIUSAGE_CLI_IDLE`(쉬어야 하는 초).


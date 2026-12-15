# LidAwake

Claude Code, Antigravity, 로컬 AI가 일하는 동안에만 덮개를 닫은 MacBook을 깨워 두고, 작업이 끝나면 반드시 다시 잠들게 하는 개인용 도구입니다. 메뉴바 앱과 `lidawake` CLI로 이루어져 있습니다.

## 설치

```bash
bash scripts/install.sh
```

앱을 빌드해 `~/Applications/LidAwake.app`에 두고, CLI를 `~/.local/bin/lidawake`에 복사한 뒤 `lidawake install`을 실행합니다. 이 단계에서 sudoers 파일과 부팅 초기화 데몬을 등록하느라 관리자 비밀번호를 물으므로, 터미널에서 직접 실행하세요(이미 등록되어 있으면 다시 묻지 않습니다). Claude Code 훅(`~/.claude/settings.json` 및 Orca 프로필)과 Antigravity 훅(`~/.gemini/config/hooks.json`)에는 기존 훅을 지우지 않고 병합하며, 바꾸기 전에 백업을 만듭니다.

## 제거

```bash
~/.local/bin/lidawake uninstall
```

설치한 작업을 모두 되돌리고 마지막에 `disablesleep`을 0으로 돌려놓습니다. 앱은 `~/Applications/LidAwake.app`을 직접 지우세요.

## 동작 원리

- Claude Code 훅(`~/.claude/settings.json`)과 Antigravity 훅(`~/.gemini/config/hooks.json`)이 `lidawake hook`을 부르면 세션별 잠금이 생기고 지워집니다. 로컬 엔드포인트(`ai code` 등)에 붙은 세션은 `local-ai`로 구분해 표시합니다.
- 첫 잠금에서 `sudo pmset -a disablesleep 1`을 켜고, 마지막 잠금이 사라지면 0으로 되돌립니다.
- launchd 감시 프로세스가 20초마다 `lidawake enforce`를 실행해 해제 조건을 확인하고, 별도 훅이 없는 로컬 AI 작업(ComfyUI 큐, `llama-server` 활성 슬롯, `ollama`, LM Studio 백엔드, `mlx-lm`/`mlx-audio`, ACE-Step, `hf`/`lms`/`ollama pull`)을 자동 감지합니다. 대기 상태인 서버나 앱은 잠금을 잡지 않습니다.
- 일회성 로컬 AI 명령을 바로 감싸려면 `lidawake run [--agent <이름>] [--] <명령> [인자...]`를 씁니다.
- 부팅 때 root 데몬이 `disablesleep 0`을 한 번 실행합니다. 잠긴 채 재시작해도 로그인 화면에서 풀립니다.
- 메뉴바 앱은 상태 파일을 3초마다 읽어 보여 주고, "지금 모두 해제"와 "일시 중지/재개"만 호출합니다. 판단은 하지 않습니다. 처음 실행할 때 로그인 시 자동 실행을 켜며, 메뉴에서 끌 수 있습니다.

### 기본값

| 조건 | 기본값 | config.json 키 |
|------|--------|----------------|
| 신호 끊김 (실행 중인 도구 없음) | 15분 | `staleNoTool` (900초) |
| 신호 끊김 (실행 중인 도구 있음) | 60분 | `staleWithTool` (3600초) |
| `Stop` 뒤 유예 | 5분 | `stopGrace` (300초) |
| 최대 시간 (배터리) | 배터리로 바뀐 뒤 2시간 | `maxOnBattery` (7200초) |
| 최대 시간 (전원 연결) | 깨어 있기 시작한 뒤 8시간 | `maxOnAC` (28800초) |
| 배터리 하한 | 10% | `batteryFloorPercent` |
| 온도 | `critical`에서 해제 | |

`~/Library/Application Support/LidAwake/config.json`에 바꿀 값만 적으면 됩니다. 없는 키는 기본값을 씁니다.

```json
{
  "staleNoTool": 900,
  "staleWithTool": 3600,
  "stopGrace": 300,
  "maxOnBattery": 7200,
  "maxOnAC": 28800,
  "batteryFloorPercent": 10
}
```

## 로그

`~/Library/Logs/LidAwake.log`에 잠금, 해제, 사유, 배터리, 온도가 한 줄씩 남습니다. 아침에 `tail -50 ~/Library/Logs/LidAwake.log`로 밤새 상황을 볼 수 있습니다.

## 수동 검증 체크리스트

1. 배터리 상태에서 30분짜리 작업(20분 넘는 서브에이전트나 빌드 포함)을 걸고 덮개를 닫는다. 작업이 끝까지 진행되고, `Stop` 뒤 유예 5분이 지나고 1~2분 안에 맥이 잠든다.
2. 작업 도중 Wi-Fi를 끈다. 에이전트가 멈춘 지 15~16분 사이에 맥이 잠든다.
3. 잠금 상태에서 메뉴바 앱을 강제 종료하고 Claude Code도 죽인다. 15분 안에 감시 프로세스가 해제한다.
4. 잠금 상태에서 재부팅하고 로그인하지 않은 채 둔다. 다른 계정이나 SSH에서 `pmset -g`로 `SleepDisabled`가 0인지 확인한다.
5. 배터리가 10% 미만으로 떨어지면 1분 안에 해제된다.
6. 훅 하나당 실행 시간이 100ms 미만이다. CLI가 없거나 망가져도 Claude Code는 정상 동작한다.

## 문제 해결

맥이 잠들지 않거나 상태가 의심스러우면 먼저 임대(lease)를 풀어야 합니다.

```bash
~/.local/bin/lidawake release --all   # 또는 메뉴의 "지금 모두 해제" / "일시 중지"
pmset -g | grep SleepDisabled         # 여전히 1일 때만 아래를 실행
sudo pmset -a disablesleep 0
```

임대가 남아 있으면 감시 프로세스가 60초 안에 `disablesleep`을 다시 켭니다. 그래서 `sudo pmset`만 먼저 실행하면 되돌려집니다.

메뉴에 "권한 오류"가 보이면 `~/.local/bin/lidawake install`을 다시 실행하세요.

### 재설치 확인

`scripts/install.sh`로 재설치한 뒤 `~/.local/bin/lidawake status`가 종료 코드 0으로 끝나는지 확인합니다(`echo $?`). 서명된 바이너리를 같은 inode에 덮어쓰면 macOS가 SIGKILL(137)로 죽이기 때문에, 스크립트는 새 파일로 교체합니다.

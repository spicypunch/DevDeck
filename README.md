<p align="center"><img src="docs/icon.png" width="96" alt=""></p>
<h1 align="center">DevDeck</h1>
<p align="center">
  안드로이드 스튜디오를 켜지 않고<br>
  <b>빌드 · 로그 · 캡처 · 깃</b>을 한 창에서 쓰는 가벼운 맥 앱
</p>
<p align="center"><b>한국어</b> · <a href="README.en.md">English</a></p>

![DevDeck에서 앱을 빌드해 기기에 설치한 화면](docs/build.png)

## 한눈에 보기

| 기능 | 할 수 있는 일 |
|---|---|
| **빌드와 실행** | 기기와 빌드 종류를 골라 설치하고 실행 |
| **로그** | 앱, 레벨, 검색어로 걸러 보기 |
| **캡처와 녹화** | 저장하거나 클립보드에 바로 복사 |
| **깃** | 커밋, 브랜치, 머지, 충돌 해결 |
| **프로젝트 고정** | 자주 보는 프로젝트를 맨 위에 |

안드로이드, iOS, 플러터 프로젝트를 지원합니다.

## 만든 이유

요즘은 코드를 대부분 AI 도구로 작성해서 IDE의 편집기를 거의 쓰지 않습니다. 그런데도 로그를 보고, 화면을 캡처하고, 브랜치를 바꾸려고 안드로이드 스튜디오를 하루 종일 켜 두었습니다.

그러기에는 메모리가 아까웠습니다.

| | 메모리 |
|---|---|
| 안드로이드 스튜디오 | 약 2.9GB |
| **DevDeck** | **약 110MB** |

<sub>램 16GB Apple 실리콘 맥에서 같은 때 <code>footprint</code>로 한 번씩 잰 값입니다. 빌드할 때 Gradle과 Xcode가 쓰는 메모리는 따로 듭니다.</sub>

## 기능

### 로그

![로그 화면](docs/logs.png)

- 안드로이드 기기와 에뮬레이터, USB로 연결한 iPhone, iOS 시뮬레이터
- 검색에서 `-단어`는 제외, `tag:이름`은 태그 검색
- iOS의 `println` 출력도 표시
- 화면에는 최근 5만 줄, 전체는 파일로 저장

### 캡처와 녹화

![캡처한 화면을 미리 보고 저장하거나 복사](docs/capture.png)

- 기기 화면을 원본 해상도로 캡처하고 녹화
- 미리 본 뒤 저장하거나 클립보드에 복사
- 안드로이드도 3분 제한 없이 녹화

### 깃

![변경된 파일과 내용](docs/git.png)

- 변경 내용 확인, 파일별 선택, 커밋
- Fetch, Pull, Push
- 브랜치 만들기, 체크아웃, 머지, 삭제
- 충돌이 나면 어느 쪽을 쓸지 골라 해결
- 임시 보관(stash)과 커밋 되돌리기

### 빌드와 실행

- 안드로이드 스튜디오와 Xcode에 저장된 실행 구성을 그대로 읽음
- 실행이 끝나면 그 기기의 로그 화면으로 이동
- 플러터 핫 리로드와 핫 리스타트
- **오류 복사**로 실패한 부분만 복사해 AI 도구에 붙여 넣기

| 단축키 | 동작 |
|---|---|
| ⌘R | 실행, 플러터 실행 중에는 핫 리로드 |
| ⇧⌘R | 핫 리스타트 |
| ⌘. | 중지 |

<details>
<summary>프로젝트별로 읽는 실행 구성</summary>

<br>

| 프로젝트 | 읽는 것 |
|---|---|
| 안드로이드 | `.run`과 `.idea`에 저장된 Gradle 구성. 없으면 `installDebug` |
| iOS | Xcode 스킴과 그 빌드 구성 |
| 플러터 | 저장된 구성의 `--dart-define`과 flavor |

안드로이드는 ••• 메뉴의 **안드로이드 빌드 종류 모두 불러오기**로 나머지 빌드 종류도 가져올 수 있습니다.

</details>

## 설치

아직 내려받아 바로 쓰는 파일은 없습니다. 소스에서 빌드해 `/Applications`에 넣습니다.

```bash
git clone https://github.com/spicypunch/DevDeck.git
cd DevDeck
./scripts/build-app.sh --install
```

**필요한 것**

| 쓰는 곳 | 필요한 것 |
|---|---|
| 공통 | macOS 14 이상, Xcode |
| 안드로이드 | Android SDK, 빌드할 때는 JDK |
| iPhone | `brew install libimobiledevice` |
| 플러터 | Flutter SDK |

## 알아 둘 점

- 앱 화면은 한국어만 지원합니다.
- 디버거는 없습니다. 중단점과 성능 분석은 안드로이드 스튜디오나 Xcode를 쓰세요.
- iPhone에서 실행하려면 Xcode에 서명이 설정되어 있어야 합니다.
- 전체 로그는 `~/Library/Caches/DevDeck/Logs`에 3일 동안 남습니다. 공유할 때 주의하세요.

<details>
<summary>더 자세히</summary>

<br>

**빌드**
- 한 번에 한 프로젝트만 빌드합니다. 끝난 뒤 ••• 메뉴의 **Gradle 끄기**로 메모리를 비울 수 있습니다.
- `JAVA_HOME`이 없으면 설치된 JDK 중 프로젝트의 Gradle 버전이 지원하는 것을 고릅니다.
- `adb`는 `$ANDROID_HOME`, `~/Library/Android/sdk`, Homebrew 순서로 찾습니다.

**iPhone**
- `println` 출력은 시스템 로그에 남지 않습니다. **앱 실행 + println**을 눌러 앱을 다시 실행해야 보입니다.
- 캡처할 때 macOS가 카메라 권한을 묻습니다. 상태바 시각은 항상 9:41로 찍힙니다.
- 이름이 같은 iPhone을 두 대 연결했다면 캡처할 때는 하나만 연결해 주세요.

**로그**
- [Kermit](https://github.com/touchlab/Kermit)의 `println` 출력은 실제 레벨과 태그로 풀어 보여 줍니다.

**깃**
- 변경을 되돌리면 지금 파일을 먼저 휴지통에 옮겨 둡니다.
- 강제 푸시와 머지되지 않은 브랜치 강제 삭제는 일부러 넣지 않았습니다.

**네트워크와 서명**
- DevDeck이 스스로 보내는 네트워크 요청은 없습니다. 직접 실행한 깃 명령과 빌드만 네트워크를 씁니다.
- Apple Development 인증서가 있으면 그것으로 서명하고, 없으면 임시 서명을 씁니다.

</details>

## 개발

Swift, SwiftUI, AppKit으로 만들었고 외부 Swift 패키지는 쓰지 않습니다.

```bash
swift test                                          # 기본 테스트
DEVDECK_DEVICES=1 swift test --filter DeviceTests   # 연결된 기기로 녹화 확인
```

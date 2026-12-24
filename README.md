# DevDeck

**한국어** · [English](README.en.md)

안드로이드 스튜디오를 켜 두던 몇 가지 이유, **빌드와 실행·기기 로그·화면 캡처·화면 녹화·깃**만 모은 가벼운 맥 전용 앱입니다. 안드로이드, iOS, 플러터를 한 창에서 다룹니다.

![빌드 실패와 오류 복사](docs/build.jpg)

## 만든 이유

요즘은 코드를 대부분 AI 도구로 작성해서 IDE의 편집기를 쓸 일이 거의 없습니다. 그런데도 안드로이드 스튜디오를 하루 종일 켜 두었습니다. 쓰는 기능은 이 정도였습니다.

- 안드로이드와 iOS 로그 보기
- 화면을 캡처·녹화해서 저장하거나 클립보드에 복사하기
- 수정된 파일 확인, 브랜치 체크아웃과 머지
- 실행 버튼 누르기

이 기능만 쓰기에는 메모리가 아까웠습니다. 제 맥(Apple 실리콘, 램 16GB)에서 `footprint`로 같은 때 잰 값입니다.

| | 메모리 |
|---|---|
| 안드로이드 스튜디오 | 약 2.9GB |
| DevDeck | 약 110MB |

한 번씩 잰 값이라 엄밀한 성능 비교는 아닙니다. Gradle, 에뮬레이터, 시뮬레이터가 쓰는 메모리는 따로 듭니다.

## 기능

**빌드와 실행**

- 이미 있는 실행 구성을 읽으므로 따로 설정할 것이 없습니다.
  - 안드로이드: 안드로이드 스튜디오가 저장한 Gradle 구성(`.run`, `.idea`). 없으면 `installDebug`를 보여 주고, Gradle에 물어 모든 빌드 종류를 불러올 수도 있습니다
  - iOS: Xcode 스킴과 그 빌드 구성
  - 플러터: 저장된 구성의 `--dart-define`과 flavor, 그리고 debug·profile·release 모드
- 기기와 빌드 종류를 고르면 프로젝트와 플랫폼별로 마지막 선택을 기억
- 빌드, 설치, 실행이 끝나면 그 기기의 로그 화면으로 이동
- 플러터 핫 리로드와 핫 리스타트
- 단축키: 실행·핫 리로드 ⌘R, 핫 리스타트 ⇧⌘R, 중지 ⌘.
- **오류 복사**로 실패한 부분만 복사해 AI 도구에 바로 붙여 넣기

**로그**

- 안드로이드 기기와 에뮬레이터, USB로 연결한 iPhone, iOS 시뮬레이터
- 앱, 레벨, 검색어로 거르기. 띄어 쓴 단어는 모두 포함, `-단어`는 제외, `tag:이름`은 태그 검색
- [Kermit](https://github.com/touchlab/Kermit)의 `println` 출력(`Debug: (Tag) message`)을 풀어 실제 레벨과 태그로 표시
- iOS에서도 앱을 콘솔에 붙여 실행해 `println` 출력 표시
- 화면에는 최근 5만 줄만 두고 전체는 파일로 저장

![로그](docs/logs.jpg)

**캡처와 녹화**

- 안드로이드, iPhone, iOS 시뮬레이터를 원본 해상도로 지원
- 미리 본 뒤 저장하거나 클립보드에 복사
- 안드로이드 녹화는 `screenrecord`의 3분 제한을 넘겨도 이어지고, 화면이 멈춰 있어도 실제 시간대로 저장

**프로젝트 목록**

- 자주 보는 프로젝트는 핀을 눌러 맨 위에 고정. 끌어서 순서 바꾸기. 고정을 풀면 원래 자리로 돌아감

**깃**

- 변경 파일과 변경 내용 보기, 파일별 선택, 커밋, 마지막 커밋 수정
- Fetch, Pull(fast-forward·머지·리베이스), Push
- 브랜치 체크아웃, 만들기, 머지, 삭제
- 충돌이 나면 한쪽을 골라 해결하고, 머지를 이어서 완료하거나 중단
- 임시 보관(stash), 커밋 기록, 되돌리는 커밋

![깃: 머지 충돌 해결](docs/git.jpg)

## 필요한 것

- macOS 14 이상
- Xcode (앱 빌드와 iOS 기능에 필요)
- 안드로이드: Android SDK. 빌드에는 JDK도 필요하며, `JAVA_HOME`이 없으면 안드로이드 스튜디오에 든 것부터 살펴 프로젝트의 Gradle 버전이 지원하는 것을 고릅니다
- 플러터: Flutter SDK
- iPhone: [libimobiledevice](https://libimobiledevice.org) — `brew install libimobiledevice`

## 설치

아직 내려받아 바로 쓰는 파일은 없고, 소스에서 빌드합니다.

```bash
git clone https://github.com/spicypunch/DevDeck.git
cd DevDeck
./scripts/build-app.sh
open dist/DevDeck.app
```

`--install`을 붙이면 `/Applications`에도 복사합니다. Apple Development 인증서가 있으면 그것으로 서명하고, 없으면 임시 서명을 씁니다.

`adb`는 `$ANDROID_HOME`, `~/Library/Android/sdk`, Homebrew 순서로 찾습니다.

## 알아 둘 점

- 앱 화면은 아직 한국어만 지원합니다.
- iOS의 `println` 출력은 시스템 로그에 남지 않습니다. **앱 실행 + println**을 눌러 앱을 콘솔에 붙여 다시 실행해야 보입니다.
- 빌드는 `gradlew`, `xcodebuild`, `flutter run`을 실행하므로 그 도구들이 쓰는 메모리는 그대로 듭니다. 한 번에 한 프로젝트만 빌드하며, 끝난 뒤 ••• 메뉴의 **Gradle 끄기**로 메모리를 비울 수 있습니다.
- 디버거는 없습니다. 중단점이나 성능 분석은 안드로이드 스튜디오나 Xcode를 쓰세요.
- iPhone에서 실행하려면 Xcode에 서명이 이미 설정되어 있어야 합니다.
- iPhone 캡처는 QuickTime과 같은 방식을 씁니다. macOS가 카메라 권한을 묻고, 상태바 시각은 항상 9:41로 찍힙니다.
- 이름이 같은 iPhone을 두 대 연결했다면 캡처할 때는 하나만 연결해 주세요.
- 전체 로그는 `~/Library/Caches/DevDeck/Logs`에 3일 동안 남습니다. 앱이 남긴 내용이 그대로 들어 있으니 공유할 때 주의하세요.
- 변경을 되돌리면 지금 파일을 먼저 휴지통에 옮겨 둡니다.
- 강제 푸시와 머지되지 않은 브랜치 강제 삭제는 일부러 넣지 않았습니다.
- DevDeck이 스스로 보내는 네트워크 요청은 없습니다. 직접 실행한 깃 명령과 빌드만 네트워크를 씁니다.

## 개발

Swift, SwiftUI, AppKit으로 만들었고 외부 Swift 패키지는 쓰지 않습니다.

```bash
swift test                                          # 빌드 구성과 로그 해석, 임시 저장소로 깃 동작 확인
DEVDECK_DEVICES=1 swift test --filter DeviceTests   # 연결된 기기로 녹화 확인
```

| 경로 | 내용 |
|---|---|
| `Sources/DevDeckCore` | 명령 실행, 빌드, 로그 해석, 기기, 캡처, 깃 |
| `Sources/DevDeck` | 앱 화면 |
| `Tests` | 테스트 |

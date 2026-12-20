<p align="center">
  <img src="icon.png" width="180" alt="TextShot icon">
</p>

<h1 align="center">TextShot</h1>

<p align="center">
  화면 영역을 드래그하면 <b>인식된 텍스트가 곧바로 클립보드에</b>.<br>
  한국어·영어가 섞인 문서와 코드 스크린샷에 맞춰 튜닝된 macOS 도구.
</p>

```
⌘⇧1        영역 드래그 → 텍스트 복사
⌥⌘⇧1       영역 드래그 → 앞쪽 앱에 바로 붙여넣기
```

드래그 중 `Space`를 누르면 창 단위 캡처, `Esc`는 취소다.

---

## 왜 기존 OCR 워크플로우는 한글이 깨지나

Alfred의 Multi OCR을 비롯한 대부분의 macOS OCR 도구는 Vision 프레임워크를 쓰는데,
두 가지를 놓쳐서 한글이 망가진다.

1. **`recognitionLanguages`를 설정하지 않는다.** Vision의 기본값은 `["en_US"]`다.
   지정하지 않으면 한글을 영어로 강제 해독한다.
   (Alfred 소스: `~/Library/Application Support/Alfred/Automation/Tasks/`
   `com.alfredapp.automation.core/image-manipulation/.common/Resources/ocr.swift`)
2. **`ko-KR`은 `.accurate` 레벨에서만 존재한다.** `.fast`는 라틴 6개 언어
   (`en-US, fr-FR, it-IT, de-DE, es-ES, pt-BR`)뿐이라 한글을 아예 읽지 못한다.

같은 이미지로 측정한 결과:

| 설정 | 결과 |
|---|---|
| Alfred 기본값 (accurate, 언어 미지정) | 한글 줄이 통째로 누락되거나 `recognition bandages` 같은 오출력 |
| Alfred `Fast` | `oFa OCR E4IAE` — 전부 깨짐 |
| **TextShot** | `한글 OCR 정확도 테스트` — 정상 |

## 설정값을 어떻게 정했나

추측이 아니라 정답 텍스트 대비 편집거리(Levenshtein)로 측정해서 골랐다.

| 항목 | 선택 | 근거 |
|---|---|---|
| `recognitionLevel` | `.accurate` | `ko-KR`이 이 레벨에만 존재 |
| `automaticallyDetectsLanguage` | `true` | 명시 지정보다 항상 우위 (혼합 문서 100% vs 98.4%) |
| `recognitionLanguages` | `ko-KR, en-US` | 자동감지 켠 상태에서도 후보 힌트로 작동 |
| `usesLanguageCorrection` | `false` | 코드에서 우세, 한글 산문에선 동률 — 식별자를 보존 |
| 업스케일 | 글자가 작을 때만 | 20px 미만에서만 이득(97.3%→100%), 레티나에선 오히려 손해 |
| 대비/반전 전처리 | 기본 미적용 | 이득 1.5% 미만, 대비 보정은 97%→70%로 파괴적 |

측정된 정확도: 한글 산문 **99–100%**, 한글+코드 혼합 문서 **100%**,
다크모드 IDE 스크린샷 **97–98%**.

## Vision이 그대로 주지 않는 것들

Vision은 줄 단위 텍스트만 돌려주고 들여쓰기·빈 줄·읽기 순서는 버린다.
TextShot이 좌표에서 복원한다.

- **읽기 순서** — 관측값을 세로/가로로 정렬하고 같은 baseline은 한 줄로 병합
- **빈 줄** — 줄 간격이 평소보다 벌어지면 문단 구분으로 복원
- **코드 들여쓰기** — x좌표와 문자폭으로 원래 들여쓰기 칸 수를 계산해 복구
- **코드 문장부호 교정** — 아래 항목들. 모두 *코드로 판정된 줄에만* 적용된다

| 오인식 | 교정 | 안전장치 |
|---|---|---|
| `'클릭 ${n}회'` | `` `클릭 ${n}회` `` | `${`가 든 홑따옴표 문자열은 JS에서 무의미 |
| `luserId]` | `[userId]` | 대괄호 짝이 이미 안 맞는 줄에서만 |
| `$fuserId}` | `${userId}` | 중괄호 짝이 이미 안 맞는 줄에서만 |
| `—-frozen-lockfile` | `--frozen-lockfile` | 토큰 시작 + 바로 뒤 문자일 때만 |
| `1/ 캐시 미스` | `// 캐시 미스` | 캡처 안에 코드 줄이 2개 이상일 때만 |
| `}, [count]) ;` | `}, [count]);` | 줄 끝 공백+세미콜론 |
| `" " ' ' » ‹ …` | `" ' >> < ...` | 코드 줄의 활자체 인용부호 |

한글 산문 줄에는 이 교정이 전혀 적용되지 않는다 — 코드 줄에서 `—`는 거의 항상
`--`의 오인식이지만, 한국어 주석에서는 정상적인 문장부호이기 때문이다.

---

## 설치

```bash
./build.sh
```

유니버설 바이너리를 만들어 서명 후 `/Applications/TextShot.app`에 설치한다
(`/Applications`에 쓸 수 없으면 `~/Applications`, `TEXTSHOT_INSTALL_DIR`로 지정 가능).
Xcode 없이 Command Line Tools만으로 빌드된다. 내려받는 것은
[Sparkle](https://sparkle-project.org) 2.9.5 업데이트 프레임워크 하나뿐이고 고정된
SHA-256으로 검증한다. 오프라인이면 업데이트 기능 없이 빌드된다. 키체인에
`TechJuice Local Code Signing`(또는 `CODESIGN_IDENTITY`) 서명 인증서가 있으면 그것으로,
없으면 ad-hoc으로 서명한다.

핫키는 Karabiner-Elements 룰로 제공된다.

```sh
mkdir -p ~/.config/karabiner/assets/complex_modifications
cp karabiner/textshot.json ~/.config/karabiner/assets/complex_modifications/
```

그다음 Karabiner-Elements → Complex Modifications → Add predefined rule에서
"TextShot" 활성화. 기본 키는 <kbd>⌘⇧1</kbd> — 시스템 ⌘⇧3/4/5 스크린샷
패밀리 옆자리다.

### 권한

첫 실행 때 **화면 기록** 권한을 요청한다
(시스템 설정 → 개인정보 보호 및 보안 → 화면 및 시스템 오디오 기록).
`⌥⌘⇧1`(붙여넣기)를 쓰려면 **손쉬운 사용** 권한도 필요하다.

`build.sh`는 바이너리가 바뀌면 ad-hoc 서명 해시가 달라져 기존 권한이 조용히
무효화되므로, 서명 요구사항(designated requirement)이 바뀌었을 때만 TCC 기록을 리셋해
다음 실행에서 다시 묻게 한다. ad-hoc이면 코드가 바뀔 때마다, 고정 인증서면 재빌드해도
권한이 유지된다.

---

## 명령줄

```
textshot [옵션]

  --window        영역 대신 창 선택
  --screen        전체 화면
  --file <경로>    이미지 파일을 OCR
  --clipboard     클립보드에 있는 이미지를 OCR
  --lang a,b      인식 언어 힌트 (기본 ko-KR,en-US)
  --correct       언어 보정 켜기 (기본 꺼짐 — 식별자 보존)
  --raw           레이아웃·코드 교정 없이 Vision 원본 줄
  --no-indent     들여쓰기 복원 안 함
  --invert        반전 후 OCR (거의 불필요, 다크 캡처가 안 될 때)
  --mono          흑백화 후 OCR (거의 불필요, 컬러 터미널이 안 될 때)
  --paste         앞쪽 앱에 ⌘V까지 실행
  --print         표준출력으로 출력 (HUD 자동 끔)
  --hud/--no-hud  화면 확인 표시 강제 on/off
  --keep <디렉터리> 캡처한 PNG 보관
  --self-test     진단 출력
  --check-updates 지금 새 버전 확인
```

TextShot은 [Sparkle](https://sparkle-project.org)로 스스로 업데이트한다. "업데이트
확인…"을 걸어 둘 메뉴 막대 항목이 없으므로, 확인은 하루 한 번 백그라운드에서 —
캡처 후 확인 HUD가 떠 있는 동안 — 돌거나 `--check-updates`로 직접 실행한다.
피드는 이 저장소의 `appcast.xml`이고, 새 버전은 백그라운드에서 내려받아 TextShot이
끝난 뒤 조용히 설치한다(다시 실행하지는 않는다).

터미널에서 쓰려면:

```bash
ln -sf "/Applications/TextShot.app/Contents/MacOS/TextShot" ~/.local/bin/textshot
```

> 단, 터미널에서 직접 실행하면 화면 기록 권한 주체가 터미널이 된다.
> `--file`·`--clipboard`는 권한이 필요 없으니 영향 없다.

기본 언어를 바꾸려면 (재빌드 불필요):

```bash
defaults write com.techjuicelab.textshot languages -array ko-KR en-US ja-JP
```

---

## 다른 런처에 연결하기

**Alfred** — Hotkey 트리거 또는 Keyword 입력을 Run Script에 연결:

```bash
open -gna TextShot
```

**단축어(Shortcuts)** — "셸 스크립트 실행" 액션에 같은 명령을 넣고
단축어에 키보드 단축키를 지정하면 된다.

두 경우 모두 `open -gn`으로 앱을 띄우는 게 좋다. 바이너리를 직접 호출하면
화면 기록 권한이 런처 쪽에 귀속된다.

---

## 한계

Vision 자체의 한계라 후처리로 고칠 수 없는 것들:

- **대소문자** — 작은 글씨에서 `useState`가 `usestate`, `macOS`가 `macos`로 나올 수 있다
- **기호 글리프** — `▲ ✓ ⚠` 같은 문자는 `• 쇼` 등으로 바뀐다
- **`JSON.parse` → `JSON-parse`** — 마침표/하이픈 혼동. kebab-case 코드를 망가뜨릴
  위험이 있어 일부러 교정하지 않는다
- **단일 하이픈** — `--filter`가 `-filter`로 읽히는 경우. `find -name`처럼 진짜
  단일 하이픈 플래그가 있어 자동 교정이 불가능하다. `--mono`로 해결되는 경우가 있다
- PDF는 다루지 않는다. 페이지 단위 PDF OCR은 Alfred의 Multi OCR이 더 낫다

`/tmp/textshot.log`에 실행 기록이 남는다.

## 제거

```sh
rm -rf /Applications/TextShot.app ~/Applications/TextShot.app
rm -f  ~/.config/karabiner/assets/complex_modifications/textshot.json
defaults delete com.techjuicelab.textshot 2>/dev/null
```

그다음 Karabiner-Elements(또는 쓰던 런처)에서 "TextShot" 룰을 비활성화한다.

## 라이선스

[MIT](LICENSE) © TechJuiceLab

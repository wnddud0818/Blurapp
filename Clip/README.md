# 모자이크 앱 클립 · iOS 17+

사진 한 장 → 기기 내 얼굴 탐지 → 영역별 해제·직접 추가 → 결과 확인 → 가림을 적용한 JPEG 공유. 자동 탐지가 놓친 얼굴이 없는지 확인하세요.

## 로컬 확인

Xcode에서 `GarimClip` 스킴을 선택해 실행합니다. 본앱 `Garim` 빌드 후 `python3 scripts/check_app_clip.py /경로/Garim.app`으로 포함 여부와 버전을 검사합니다.

선택적 UI 테스트: 별도 임시 작업 트리에서 `scripts/QuickClipTests.swift` 내용을 기존 `GarimUITests` Swift 파일 끝에 붙인 뒤 본앱 스킴을 `build-for-testing` 합니다. Debug 시뮬레이터 빌드 산출물 `GarimClip.app` 안에 얼굴 3개가 있는 Garim/Assets.xcassets/FieldStudy.dataset/study.jpg를 `sample.jpg`로 복사하세요. `xcrun simctl install <UDID> <클립.app 경로>` 후 같은 스킴·기기·DerivedData로 `-parallel-testing-enabled NO -only-testing:GarimUITests/QuickClipTests/testSharing test-without-building`을 실행합니다. 공유 시트를 열기만 하며 외부로 보내지 않습니다. 테스트 사진은 배포하지 마세요.

## 공개 전

- 본앱 `com.wnddud0818.BlurApp` 및 하위 `com.wnddud0818.BlurApp.Clip`을 동일 팀에 등록하고 두 타깃의 서명과 프로비저닝을 확인합니다. ID 변경 시 양쪽 `.entitlements`의 대응 ID도 함께 바꾸세요. 버전·빌드 번호를 맞춥니다.
- 본앱과 함께 아카이브해 서명된 권한 및 용량을 확인합니다. App Store Connect에서 기본 앱 클립 경험(카드, 동작, 심사 정보)을 구성하고 Apple 제공 링크로 확인합니다. 별도 도메인 QR을 쓰려면 두 타깃의 Associated Domains와 서버 AASA의 appclips 항목, 고급 경험 URL을 구성합니다.
- 설치 전·후 링크 실행, 시스템 사진 선택기, 실제 공유 대상에서 결과 열기, 취소·재시도를 실기기에서 검증하세요. 시뮬레이터 직접 실행은 배포 링크 검증이 아닙니다.

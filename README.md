# Path of Building PoE2 for Mac — 한국어판

[stevschmid/PathOfBuilding-Mac](https://github.com/stevschmid/PathOfBuilding-Mac) 포크에 한국어 표시를 더한 비공식 버전입니다 (PoE2 전용).

- **한글 표시**: 렌더링 엔진(SimpleGraphic)이 ASCII만 그리던 것을 macOS CoreText로 한글을 그리도록 패치했습니다.
- **번역**: 아이템·유니크·젬·속성 문구·패시브 노드 이름은 게임 클라이언트의 한국어 텍스트(Exiled Exchange 2 데이터, MIT)를 사용하고, PoB 고유 UI는 직접 번역했습니다.
- **한국어 검색**: 패시브 트리, 아이템 DB, 젬 선택창에서 한국어로 검색할 수 있습니다.
- **업데이트**: PoB 본체 코드는 건드리지 않으므로 앱 안의 업데이트(Ctrl+U)로 공식 최신 버전을 그대로 받습니다. 번역 사전은 매주 자동 갱신되고 앱 실행 시 내려받습니다.

## 설치

1. [Releases](https://github.com/grrrbrrr/PathOfBuilding-Mac/releases)에서 `PathOfBuilding-Mac-PoE2-KR.dmg`를 받아 앱을 Applications로 옮깁니다.
2. 서명되지 않은 앱이라 처음 한 번 터미널에서 실행합니다:
   `xattr -cr "/Applications/Path of Building PoE2 KR.app"`

번역을 끄려면 `~/Library/Application Support/PathOfBuildingMacPoE2KR/ko_disabled` 파일을 만드세요.

---

# PathOfBuilding-Mac

Unofficial macOS port of Path of Building, an offline build planner for Path of Exile.

## Features

* Faithful port of Path of Building to macOS, with a focus on performance and user experience
* Supports both PoE 1 and PoE 2
* Native Apple Silicon (M1, M2 etc.) support
* Uses same engine as Windows (SimpleGraphic), with Metal backend via ANGLE
* Supports in-app updates (will update to latest version of the official PoB Lua core, i.e. passive tree etc.). The app itself is not auto-updated, but it notifies you when a new release is available.

## System requirements

* macOS 11 (Big Sur) or later
* Apple Silicon (M1+), Intel-based Macs are not supported

## Download

You can download the latest version from the [releases page](https://github.com/stevschmid/PathOfBuilding-Mac/releases).

* `PathOfBuilding-Mac.dmg` is the standalone app for Path of Building (Path of Exile 1).
* `PathOfBuilding-Mac-PoE2.dmg` is the standalone app for Path of Building (Path of Exile 2).

Download, open the DMG, drag the app to your Applications folder, and launch it from there.

## Credits

* [PathOfBuildingCommunity](https://github.com/PathOfBuildingCommunity) for the outstanding work on the upstream project
* [PR #98](https://github.com/PathOfBuildingCommunity/PathOfBuilding-SimpleGraphic/pull/98) by @velomeister for the Linux port that helped kickstart this project

## How to file issues

Please use this [repository](https://github.com/stevschmid/PathOfBuilding-Mac/issues) to report any bugs or suggest features (**do not use the official PoB repo**).
Please include what PathOfBuilding-Mac version you are using, plus your macOS version and which port you use (PoE 1 or PoE 2).

## License

[MIT](https://github.com/stevschmid/PathOfBuilding-Mac/blob/master/LICENSE)

For 3rd-party licenses of Path of Building, see [License.md](https://github.com/PathOfBuildingCommunity/PathOfBuilding/blob/dev/LICENSE.md).

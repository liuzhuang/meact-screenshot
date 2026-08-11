# meact-screenshot

![meact-screenshot logo](logo.svg)

`meact-screenshot` 是一款 macOS 菜单栏截屏工具，应用名称为 `MeactShotNote`，支持区域截屏、滚动截屏、OCR、复制、保存和上传。它优先使用 macOS 本机能力，不读取浏览器 DOM，不注入 JavaScript，不把截图交给云端模型识别。

`meact-screenshot` is a macOS menu bar screenshot utility whose app is named `MeactShotNote`. It supports region capture, scrolling capture, OCR, copy, save, and upload. It uses native macOS APIs where possible, does not read browser DOM, does not inject JavaScript, and does not send screenshots to cloud models for recognition.

## 中文

### 下载与安装

1. 从 GitHub Releases 下载最新的 `MeactShotNote.dmg`。
2. 打开 DMG，把 `MeactShotNote.app` 拖到 `Applications`。
3. 当前发布包未签名、未公证，因为项目暂时没有 Apple Developer 账号。首次运行时请在 Finder 里右键 `MeactShotNote.app`，选择“打开”，再确认打开。
4. 首次截屏时，在系统设置里授予 Screen Recording 权限。

### 功能

- 区域截屏和滚动截屏
- 自动拾取候选截图区域，用户确认后才截屏
- 使用 macOS Vision 做本机 OCR
- 复制、保存和可选上传
- 可回放的拼接测试和诊断工具

### 权限与隐私

- **Screen Recording**：只用于用户主动触发的截屏流程。
- **OCR**：使用 macOS Vision 在本机处理。
- **上传**：只在用户使用上传流程时发生。
- **自动拾取区域**：只生成候选区域，仍需要用户确认。

### 开发

需要 macOS、Xcode 15+ 和 Swift Package Manager。

```bash
open macosApp/MeactShotNote/MeactShotNote.xcodeproj
scripts/run_stitcher_test.sh

# 本地 Debug 一键重装（默认开启自动拾取诊断）
scripts/reinstall.sh
scripts/reinstall.sh --auto-region-logs off

# Release 开发包（默认开启自动拾取诊断）
scripts/package-release.sh --build
# 正式用户包必须显式关闭诊断
scripts/package-release.sh --build --auto-region-logs off
```

`--auto-region-logs` 汇总：

| 脚本 | 默认 | 作用 |
|------|------|------|
| `scripts/reinstall.sh` | `on` | 本地 Debug 重装到 `/Applications`；安装后写入 `AutoRegionDiagnosticsEnabled` |
| `scripts/package-release.sh` | `on` | Release DMG 打包；构建后写入并校验同一标记；正式用户包传 `off` |

取值只能是 `on` 或 `off`。开启后，自动拾取会话会写入应用 Documents 下的 `meact-screenshot/diagnostics/auto-region/`（含 `index.html` / `report.html`）。

项目结构：

```text
macosApp/MeactShotNote/   macOS App 和 Xcode 工程
StitcherKit/              可独立测试的 Swift Package
model-training/feed-card/ 内容卡片数据采集、训练、评估与模型导出工具
docs/                     公开文档和架构决策
scripts/                  本地开发、测试和打包脚本
```

训练工具的源码和测试已合并到主仓，但历史训练集、来源 URL、采集日志、训练运行目录和权重不随仓库发布。详见 [Feed Card Dataset Builder](model-training/feed-card/README.md)。

更多文档见 [docs/README.md](docs/README.md)。贡献前请阅读 [CONTRIBUTING.md](CONTRIBUTING.md)。安全问题请参考 [SECURITY.md](SECURITY.md)。

### 许可证

`meact-screenshot` 使用 `AGPL-3.0-only`。你可以使用、修改和二次分发；分发修改版或衍生作品时必须继续开放源码并使用同许可证，通过网络向用户提供修改版服务时也必须提供对应源代码。

## English

### Download And Install

1. Download the latest `MeactShotNote.dmg` from GitHub Releases.
2. Open the DMG and drag `MeactShotNote.app` to `Applications`.
3. Current release builds are unsigned and not notarized because the project does not have an Apple Developer account yet. On first launch, right-click `MeactShotNote.app` in Finder, choose "Open", then confirm.
4. Grant Screen Recording permission in System Settings the first time you capture the screen.

### Features

- Region capture and scrolling capture
- Candidate region picking with user confirmation
- Local OCR through macOS Vision
- Copy, save, and optional upload
- Replayable stitching tests and diagnostics

### Permissions And Privacy

- **Screen Recording**: used only for user-triggered capture flows.
- **OCR**: processed locally with macOS Vision.
- **Upload**: happens only when you use the upload flow.
- **Auto region picking**: suggests a region, then waits for confirmation.

### Development

You need macOS, Xcode 15+, and Swift Package Manager.

```bash
open macosApp/MeactShotNote/MeactShotNote.xcodeproj
scripts/run_stitcher_test.sh

# Local Debug reinstall (auto-region diagnostics on by default)
scripts/reinstall.sh
scripts/reinstall.sh --auto-region-logs off

# Release developer package (diagnostics on by default)
scripts/package-release.sh --build
# Formal user packages must disable diagnostics explicitly
scripts/package-release.sh --build --auto-region-logs off
```

`--auto-region-logs` summary:

| Script | Default | Role |
|--------|---------|------|
| `scripts/reinstall.sh` | `on` | Local Debug install to `/Applications`; writes `AutoRegionDiagnosticsEnabled` after install |
| `scripts/package-release.sh` | `on` | Release DMG packaging; writes and verifies the same flag; formal user packages pass `off` |

Accepted values are only `on` or `off`. When enabled, auto-region runs write under the app Documents path `meact-screenshot/diagnostics/auto-region/` (including `index.html` / `report.html`).

Repository layout:

```text
macosApp/MeactShotNote/   macOS app and Xcode project
StitcherKit/              standalone Swift package with tests
model-training/feed-card/ feed-card collection, training, evaluation, and export tools
docs/                     public docs and architecture decisions
scripts/                  local development, test, and packaging scripts
```

The training tools are included as source and tests only. Historical datasets, source URL lists, collection logs, training runs, and weights are excluded. See [Feed Card Dataset Builder](model-training/feed-card/README.md).

See [docs/README.md](docs/README.md) for more docs. Read [CONTRIBUTING.md](CONTRIBUTING.md) before contributing. See [SECURITY.md](SECURITY.md) for security reporting.

### License

`meact-screenshot` is licensed under `AGPL-3.0-only`. Use, modification, and redistribution are allowed; distributed modified versions or derivative works must remain open source under the same license, and modified versions offered over a network must make their corresponding source available to network users.

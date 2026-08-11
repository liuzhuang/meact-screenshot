# meact-screenshot

![meact-screenshot logo](logo.svg)

**截屏工具 · 将截图交付给你的 Agent**

`meact-screenshot` 是 `MeactShotNote` 的开源仓库：一款把截图直接交付给 Agent 的 macOS 菜单栏工具。它能自动拾取 x.com、微博、Product Hunt、知乎和 Reddit 的内容区域，也支持区域截屏、长截屏和本地 OCR；完成截图后，可将图片发送到你配置的 API。自动拾取和 OCR 在 Mac 本机完成，不读取网页 DOM，也不依赖云端识别；只有你完成截图并配置了上传地址时，图片才会发送。

[访问官网](https://meact-screenshot.vercel.app/) · [下载最新版本](https://github.com/liuzhuang/meact-screenshot/releases/latest) · [查看安装说明](website/doc/install.md)

**Screenshot utility · Hand captures to your Agent**

`meact-screenshot` is the open-source repository for `MeactShotNote`, a macOS menu bar app that picks content regions on supported social sites, captures regions or scrolling pages, runs OCR locally, and can send the finished image to an API you configure. Region picking and OCR stay on your Mac; an image is sent only after you finish the capture and configure an upload URL.

[Website](https://meact-screenshot.vercel.app/) · [Download latest release](https://github.com/liuzhuang/meact-screenshot/releases/latest) · [Installation guide](website/doc/install.md)

## 中文

### 下载与安装

1. 从 [GitHub Releases](https://github.com/liuzhuang/meact-screenshot/releases/latest) 下载最新的 `MeactShotNote.dmg`。当前版本仅支持 Apple Silicon 和 macOS 26.2+。
2. 打开 DMG，把 `MeactShotNote.app` 拖到 `Applications`。
3. DMG 未使用 Apple Developer ID 签名；App 仅使用 ad-hoc 签名，且未经过 Apple 公证。首次运行时请在 Finder 里右键 `MeactShotNote.app`，选择“打开”，再确认打开；如果仍被阻止，请在「系统设置 → 隐私与安全性 → 安全性」中选择「仍要打开」。
4. 首次截屏时，在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中启用 MeactShotNote，然后重新启动应用。

### 功能

#### 基础功能

- **区域截屏**：拖选任意区域，截取需要的画面。
- **长截屏**：选定区域后向下滚动，自动拼接成长图。
- **文字识别**：使用 macOS Vision 在本地识别简体中文和英文，结果直接复制到剪贴板。

#### 自动上传到 Agent API

在设置中填入 Agent 接收图片的 API 地址。点击「完成」后，图片自动发送，不用先保存、切换窗口，再手动上传。

#### 自动拾取帖子区域，不用手动拖拽

按下快捷键，MeactShotNote 会预选当前帖子或内容卡片。选区合适就确认，不合适仍可调整或重新框选。当前支持 x.com、weibo.com、producthunt.com、zhihu.com 和 reddit.com。

#### Core ML · 本机推理

自动拾取使用专门训练的图像模型，在 Mac 本机完成判断。它不读取网页 DOM，也不会为了选择区域上传页面画面；只有点击「完成」后，截图才会发送到你配置的 API。

### 权限与隐私

- **Screen Recording**：只用于用户主动触发的截屏流程。
- **OCR**：使用 macOS Vision 在本机处理。
- **上传**：只在用户使用上传流程时发生。
- **自动拾取区域**：只生成候选区域，仍需要用户确认。

### 技术栈

| 层 | 技术 |
|----|------|
| macOS App | Swift、SwiftUI、AppKit、ScreenCaptureKit、Vision、Core ML、URLSession |
| 截屏与拼接核心 | StitcherKit、Swift Package Manager、XCTest |
| 模型训练工具 | Python 3.10+、NumPy、Pillow；可选 Ultralytics、ONNX Runtime、coremltools |
| 官网 | 静态 HTML、CSS、原生 JavaScript；Vercel |
| CI | GitHub Actions（macos-26、Python 3.10 / 3.12） |

### 开发

macOS App 当前以 macOS 26.2 为 deployment target，需要 Xcode 26.2+；`StitcherKit` 可独立在 macOS 13+ 上构建和测试。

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

训练工具的源码和测试已合并到主仓，但历史训练集、来源 URL、采集日志、训练运行目录和权重不随仓库发布。App 运行时不读取浏览器 DOM；只有开发者主动运行的离线数据采集器会读取 Chrome DOM geometry。详见 [Feed Card Dataset Builder](model-training/feed-card/README.md)。

更多文档见 [docs/README.md](docs/README.md)。贡献前请阅读 [CONTRIBUTING.md](CONTRIBUTING.md)。安全问题请参考 [SECURITY.md](SECURITY.md)。

### 许可证

`meact-screenshot` 使用 `AGPL-3.0-only`。你可以使用、修改和二次分发；分发修改版或衍生作品时必须继续开放源码并使用同许可证，通过网络向用户提供修改版服务时也必须提供对应源代码。

## English

### Download And Install

1. Download the latest `MeactShotNote.dmg` from [GitHub Releases](https://github.com/liuzhuang/meact-screenshot/releases/latest). The current build requires Apple Silicon and macOS 26.2+.
2. Open the DMG and drag `MeactShotNote.app` to `Applications`.
3. The DMG is not Developer ID signed; the app uses an ad-hoc signature and is not notarized. On first launch, right-click `MeactShotNote.app` in Finder and choose "Open". If macOS still blocks it, use "Open Anyway" under System Settings → Privacy & Security → Security.
4. Before the first capture, enable MeactShotNote under System Settings → Privacy & Security → Screen & System Audio Recording, then restart the app.

### Features

#### The essentials

- **Region capture**: drag over any area you need.
- **Scrolling capture**: select a region, scroll, and stitch it into one image.
- **Text recognition**: recognize Simplified Chinese and English locally with macOS Vision, then copy the result.

#### Send finished captures to your Agent API

Configure the API endpoint that receives images for your Agent. After you click Finish, MeactShotNote sends the image without an extra save, window switch, or manual upload.

#### Pick post regions without manual dragging

Press the shortcut and MeactShotNote proposes the current post or content card. Confirm it, adjust it, or draw a different selection. Supported sites currently include x.com, weibo.com, producthunt.com, zhihu.com, and reddit.com.

#### Core ML · On-device inference

A purpose-trained image model picks regions on your Mac. It does not read browser DOM or upload the page to choose a region; only a finished capture can be sent to the API you configure.

### Permissions And Privacy

- **Screen Recording**: used only for user-triggered capture flows.
- **OCR**: processed locally with macOS Vision.
- **Upload**: happens only when you use the upload flow.
- **Auto region picking**: suggests a region, then waits for confirmation.

### Tech Stack

| Layer | Technologies |
|-------|--------------|
| macOS app | Swift, SwiftUI, AppKit, ScreenCaptureKit, Vision, Core ML, URLSession |
| Capture and stitching core | StitcherKit, Swift Package Manager, XCTest |
| Model tooling | Python 3.10+, NumPy, Pillow; optional Ultralytics, ONNX Runtime, coremltools |
| Website | Static HTML, CSS, vanilla JavaScript; Vercel |
| CI | GitHub Actions (macos-26, Python 3.10 / 3.12) |

### Development

The macOS app currently targets macOS 26.2 and requires Xcode 26.2+. `StitcherKit` can be built and tested independently on macOS 13+.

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

The training tools are included as source and tests only. Historical datasets, source URL lists, collection logs, training runs, and weights are excluded. The app never reads browser DOM at runtime; only the developer-run offline collector reads Chrome DOM geometry. See [Feed Card Dataset Builder](model-training/feed-card/README.md).

See [docs/README.md](docs/README.md) for more docs. Read [CONTRIBUTING.md](CONTRIBUTING.md) before contributing. See [SECURITY.md](SECURITY.md) for security reporting.

### License

`meact-screenshot` is licensed under `AGPL-3.0-only`. Use, modification, and redistribution are allowed; distributed modified versions or derivative works must remain open source under the same license, and modified versions offered over a network must make their corresponding source available to network users.

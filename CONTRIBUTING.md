# Contributing To meact-screenshot

## 中文

感谢你愿意贡献 `meact-screenshot`。这个仓库包含名为 `MeactShotNote` 的 macOS 菜单栏应用和一个可独立测试的 Swift Package。

### 开发环境

- macOS
- Xcode 15+
- Swift Package Manager

### 常用命令

```bash
open macosApp/MeactShotNote/MeactShotNote.xcodeproj
scripts/run_stitcher_test.sh
scripts/package-release.sh --build
```

### 代码约定

- Swift 遵循 Swift API Design Guidelines。
- SwiftUI 视图使用 `View` 后缀，AppKit 控制器使用 `Controller` 后缀。
- 可复用、可测试的截屏状态和拼接逻辑优先放进 `StitcherKit`。
- UI、权限和菜单栏行为保留在 macOS app target 中。
- 每个 PR 聚焦一个行为变更。

### 测试

修改 `StitcherKit` 逻辑时运行：

```bash
scripts/run_stitcher_test.sh
```

修改 UI、权限、菜单栏或 Screen Recording 流程时，还要手动验证 macOS 权限流程。不要尝试自动勾选 TCC 权限复选框，macOS 要求用户手动操作。

### Pull Request

PR 请包含：

- 变更摘要
- 影响范围：`macOS`、`StitcherKit`、`scripts`、`docs`
- 已运行的测试或手动验证
- UI 或截屏流程变更的截图或录屏

## English

Thanks for contributing to `meact-screenshot`. This repository contains the `MeactShotNote` macOS menu bar app and a standalone Swift package.

### Development Environment

- macOS
- Xcode 15+
- Swift Package Manager

### Common Commands

```bash
open macosApp/MeactShotNote/MeactShotNote.xcodeproj
scripts/run_stitcher_test.sh
scripts/package-release.sh --build
```

### Code Conventions

- Follow the Swift API Design Guidelines.
- Use the `View` suffix for SwiftUI views and `Controller` for AppKit controllers.
- Put reusable and testable capture state or stitching logic in `StitcherKit`.
- Keep UI, permissions, and menu bar behavior in the macOS app target.
- Keep each PR focused on one behavior change.

### Testing

When changing `StitcherKit`, run:

```bash
scripts/run_stitcher_test.sh
```

When changing UI, permissions, menu bar behavior, or Screen Recording flows, also verify the macOS permission flow manually. Do not try to automate checking TCC permission boxes; macOS requires a user action.

### Pull Requests

Please include:

- Summary
- Scope: `macOS`, `StitcherKit`, `scripts`, `docs`
- Tests or manual checks run
- Screenshots or recordings for UI and capture-flow changes

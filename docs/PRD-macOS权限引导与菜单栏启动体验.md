# PRD: macOS 权限引导与菜单栏启动体验

Label: ready-for-agent

## Problem Statement

用户在本地调试 ScreenshotApp 时，通过 Xcode 运行和通过 `reinstall.sh` 安装运行的行为不一致。脚本启动后曾出现权限拖拽图标消失、应用停留在 Dock、菜单栏图标不出现或颜色不适配的问题，导致用户无法稳定完成屏幕录制权限授权，也无法确认当前运行的是正确的菜单栏应用。

## Solution

让脚本安装版和 Xcode 调试版在关键用户体验上保持一致：启动后作为后台菜单栏应用运行，权限不足时自动打开屏幕录制设置页并展示可拖拽的 app 图标，用户可以把图标拖到系统设置权限列表中完成授权；菜单栏图标使用系统模板渲染，自动适配浅色、深色、透明菜单栏和高对比度外观。

## User Stories

1. As a ScreenshotApp user, I want the app to start as a menu bar utility, so that it does not stay in the Dock.
2. As a ScreenshotApp user, I want the installed app and Xcode-run app to behave consistently, so that debugging does not depend on launch method.
3. As a ScreenshotApp user, I want the menu bar icon to appear immediately after launch, so that I know the app is running.
4. As a ScreenshotApp user, I want the menu bar icon to adapt to light and dark menu bars, so that it remains visible.
5. As a ScreenshotApp user, I want the menu bar icon to follow macOS contrast settings, so that it stays readable in accessibility modes.
6. As a ScreenshotApp user, I want denied screen recording permission to show clear guidance, so that I know how to fix capture failures.
7. As a ScreenshotApp user, I want System Settings to open to Screen Recording, so that I do not need to search for the permission page.
8. As a ScreenshotApp user, I want a draggable ScreenshotApp icon, so that I can add the app to the permission list when macOS does not show it automatically.
9. As a ScreenshotApp user, I want the permission helper window to stay visible after System Settings opens, so that the drag target does not disappear.
10. As a ScreenshotApp user, I want the helper to use the installed app bundle, so that macOS grants permission to the correct app.
11. As a developer, I want `reinstall.sh` to install to a stable app path, so that TCC records permission against one bundle.
12. As a developer, I want stale Debug app copies removed during reinstall, so that Spotlight and System Settings do not show confusing duplicates.
13. As a developer, I want `reset-permissions.sh` to launch the permission helper directly, so that the reset flow is one command.
14. As a developer, I want scripts to explain their macOS permission limitations, so that future debugging does not chase impossible automation.
15. As a developer, I want the app to retain `LSUIElement`, so that the installed build is treated as a background menu bar app before runtime code runs.
16. As a developer, I want status item rendering to rely on native template images, so that macOS handles appearance adaptation.
17. As a developer, I want the permission helper to avoid custom drag protocols, so that System Settings receives a normal app file URL.
18. As a developer, I want a simple build verification, so that regressions in app startup code are caught quickly.

## Implementation Decisions

- The app remains a SwiftUI/AppKit menu bar application.
- The app declares itself as a UI element app at the bundle metadata level, not only through runtime activation policy.
- The menu bar status item uses SF Symbols rendered as template images.
- Hard-coded status item tint colors are avoided; macOS owns menu bar foreground contrast.
- Permission denial opens the Screen Recording settings pane using macOS settings URLs.
- Permission denial also shows a small floating helper panel.
- The helper panel stays visible when System Settings becomes active.
- The helper panel exposes the current app bundle URL as a draggable file item.
- The reset script launches the app with a dedicated argument that asks the app to show screen recording help.
- The reinstall script keeps the installed bundle name and display name stable.
- The reinstall script removes stale local Debug app copies where practical.
- No new dependency is introduced for permissions, dragging, or status item rendering.

## Testing Decisions

- Primary seam: run the local reinstall flow, then observe the installed app behavior as a user would.
- A good test checks external behavior: installed app metadata, background-only process status, visible menu bar item, permission helper launch path, and build success.
- Build verification uses the existing Xcode project build.
- Script verification uses shell syntax checks and the existing script entry points.
- Permission checkbox toggling is not automated because macOS TCC requires manual user action.
- UI drag success is validated by using a standard app bundle file URL on the pasteboard; no lower-level drag unit seam is needed unless the helper grows more logic.
- Prior art: the repo already uses `reinstall.sh`, `reset-permissions.sh`, `macos_acceptance.sh`, and XCTest for package-level logic.

## Out of Scope

- Automatically enabling Screen Recording permission.
- AppleScript or UI automation to click System Settings checkboxes.
- A full onboarding redesign.
- Custom permission database or TCC manipulation beyond `tccutil reset`.
- Replacing the menu bar app architecture.
- Adding a new UI test framework.

## Further Notes

- macOS permission behavior is path- and bundle-sensitive. Stable install paths reduce confusion.
- `LSUIElement` is required for script-installed builds to behave like a background menu bar app from launch.
- Template status images should normally be left untinted in menu bar apps.
- The issue tracker publish step could not be completed in this environment because GitHub CLI or another issue publishing tool is not available.

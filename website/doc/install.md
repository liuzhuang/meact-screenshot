# MeactShotNote 安装说明

## 下载

当前版本仅支持 Apple Silicon（arm64）Mac，系统要求为 macOS 26.2 或更高版本。

- [前往 GitHub Releases 查看最新版本](https://github.com/liuzhuang/meact-screenshot/releases/latest)
- [直接下载最新 DMG](https://github.com/liuzhuang/meact-screenshot/releases/latest/download/MeactShotNote.dmg)
- [下载 SHA-256 校验文件](https://github.com/liuzhuang/meact-screenshot/releases/latest/download/MeactShotNote.dmg.sha256)

DMG 和校验文件放在同一目录时，可以运行：

```bash
shasum -a 256 -c MeactShotNote.dmg.sha256
```

## 安装

1. 打开 DMG 文件。
2. 将 MeactShotNote 拖入「应用程序」文件夹。
3. 在 Finder 的「应用程序」中找到 MeactShotNote。

## 首次打开

DMG 未使用 Apple Developer ID 签名；App 仅使用 ad-hoc 签名，且未经过 Apple 公证。因此第一次启动时：

1. 右键 MeactShotNote，选择「打开」。
2. 在系统确认窗口中再次选择「打开」。
3. 如果仍被 macOS 阻止，请先尝试启动一次，再前往「系统设置 → 隐私与安全性 → 安全性」，点击「仍要打开（Open Anyway）」并确认。

完成首次信任后，可以直接双击启动应用。

## 屏幕录制权限

首次截屏前，需要在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中启用 MeactShotNote，然后重新启动应用。

该权限必须由使用者手动授予，安装工具或 Agent 不应尝试代替操作。

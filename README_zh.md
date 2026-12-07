# 架构检测器 (Framework Detector)

**中文** | [English](README.md)

<p align="center">
  <img src="Framework detector/Assets.xcassets/AppIcon.appiconset/app_icon.png" width="128" alt="App Icon">
</p>

架构检测器（Framework Detector）是一款强大且优雅的 macOS 原生应用程序，帮助你快速识别系统中已安装应用和命令行工具的 CPU 架构。

## ✨ 功能特性

- **深度架构检测**: 一键识别应用架构，轻松辨别应用是编译为 **Intel**、**Apple Silicon** 还是 **Universal**。
- **包管理器支持**: 完美支持扫描 **Homebrew** 与 **MacPorts** 软件包，可自动解析软链接读取底层的 Mach-O 二进制文件。
- **动态硬件图标**: “Apple Silicon”筛选标签会根据你当前使用的 Mac 型号（MacBook、Mac mini、Mac Studio、iMac、Mac Pro）自动显示对应的系统硬件图标。
- **多语言支持**: 完美内置**英文**、**简体中文**和**繁体中文**。
- **自动更新**: 内部整合了 **Sparkle** 框架，支持静默且安全的 OTA 自动升级。
- **快捷操作**: 右键点击任意应用或包，快速在 Finder 中显示文件或复制完整路径。

## 🚀 安装与使用

1. 在 [Releases](../../releases) 页面下载最新版本的 `.zip` 压缩包。
2. 解压并将 `Framework detector.app` 拖入你的 `/Applications` (应用程序) 文件夹。
3. 双击运行！

*(注意：如果遇到系统安全拦截提示“无法验证开发者”，请前往“系统设置 -> 隐私与安全性”中点击“仍要打开”)*

## 🛠️ 源码编译

1. 克隆此代码仓库:
   ```bash
   git clone https://github.com/Seamain/Framework-detector.git
   ```
2. 在 Xcode 15 或更高版本中打开 `Framework detector.xcodeproj`。
3. 确保你的目标设备（Target Device）选择的是 **My Mac**。
4. 按下 `Cmd + R` 编译并运行。

## 🔐 关于沙盒权限

由于 macOS 的沙盒安全机制，为了能够顺利扫描到 `/usr/local` 或 `/opt/homebrew` 内部的命令行工具，应用可能需要**完全磁盘访问权限 (Full Disk Access)**。
- 遇到权限不足时，应用会自动弹出友好的指引弹窗，协助你前往 `系统设置 -> 隐私与安全性` 中快速开启。

## 🔄 关于配置自动更新

本项目依赖 [Sparkle](https://sparkle-project.org) 提供 OTA 更新支持。
如果你想编译并二次分发这个项目：
1. 请确保在 Xcode 的 Swift Package Manager 中添加了 Sparkle 依赖。
2. 使用 Sparkle 的 `generate_keys` 工具生成 EdDSA 密钥对，并将生成的 **`SUPublicEDKey`** 添加到你的 `Info.plist` 中。
3. 将 `Info.plist` 中的 **`SUFeedURL`** 替换为你自己部署在 GitHub Pages 或私有服务器上的 `appcast.xml` 地址。

## 🤖 自动构建与发布

仓库的 `.github/workflows/` 下有两个 GitHub Actions 工作流：

- **`ci.yml`** —— 每次推送到 `master`/`develop` 以及每个 Pull Request 都会以 Release 配置编译 App，并用 `swift test` 运行单元测试。
- **`release.yml`** —— 负责编译、签名、公证并打包 DMG。

单元测试由 Xcode 测试目标与 `Package.swift` 共用。CI 通过 SwiftPM 运行它们，因为 GitHub 托管的 macOS runner 无法完成「App 宿主」测试握手；本地可以在 Xcode 里按 `⌘U`，或直接运行 `swift test`。

触发发布的方式：

| 触发方式 | 结果 |
| --- | --- |
| 推送形如 `v1.1.2` 的 tag | 创建 GitHub Release（内含 `Framework-detector-1.1.2.dmg`），并把刷新后的 `appcast.xml` 提交回默认分支（即 `SUFeedURL` 指向的 `https://fd.seamain.org/appcast.xml`） |
| *Actions → Release DMG → Run workflow* | 将 DMG 作为工作流产物上传；勾选 **publish** 可同时创建 Release |

版本号由 tag 决定：`v1.2.3` 会以 `MARKETING_VERSION = 1.2.3`、`CURRENT_PROJECT_VERSION = 10203` 构建 —— 后者是一个始终递增的构建号，Sparkle 正是用它来判断更新是否更新。

### 仓库 Secrets

| Secret | 用途 | 说明 |
| --- | --- | --- |
| `SPARKLE_PRIVATE_KEY` | 发布 | 与 `Framework-detector-Info.plist` 中 `SUPublicEDKey` 对应的 EdDSA 私钥（用 Sparkle 的 `generate_keys -x` 导出）。若与 App 内的公钥不匹配，工作流会拒绝发布。 |
| `MACOS_CERTIFICATE` | 签名 | *Developer ID Application* `.p12` 的 base64 |
| `MACOS_CERTIFICATE_PASSWORD` | 签名 | 该 `.p12` 的密码 |
| `APPLE_TEAM_ID` | 签名 | 可选 —— 留空时从证书中解析 |
| `APPLE_API_KEY_ID`、`APPLE_API_ISSUER_ID`、`APPLE_API_PRIVATE_KEY` | 公证 | App Store Connect API Key（`.p8` 的 base64） |

未配置证书相关 Secret 时依然会编译并打包，但仅做 ad-hoc 签名：首次启动时 Gatekeeper 会拦截提示，且未公证。未配置 `SPARKLE_PRIVATE_KEY` 时不会生成 appcast，且工作流会拒绝发布 Release —— 否则已安装的用户永远收不到更新。

## 📄 开源协议

本项目基于 MIT 协议开源。欢迎自由学习、修改和分发。

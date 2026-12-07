# 语砚 VoxStone

macOS 与 Windows 上的本地语音输入工具：快捷键录音，Whisper 本地识别，识别结果自动输入到当前应用。

[![macos-build](https://github.com/beichen7808/voxstone/actions/workflows/macos-build.yml/badge.svg)](https://github.com/beichen7808/voxstone/actions/workflows/macos-build.yml)
[![windows-build](https://github.com/beichen7808/voxstone/actions/workflows/windows-build.yml/badge.svg)](https://github.com/beichen7808/voxstone/actions/workflows/windows-build.yml)

## 功能

| 功能 | macOS | Windows |
| --- | --- | --- |
| 全局快捷键录音 | 支持 | 支持（按一次开始，再按一次结束） |
| 本地 Whisper 识别 | 支持 | 支持 |
| 识别结果自动上屏 | 支持 | 支持（SendInput + 剪贴板兜底） |
| 录音悬浮条（不抢焦点） | 支持 | 支持 |
| 悬浮条实时文字预览 | 支持 | 支持（增量预览，结束后整段校正） |
| 麦克风选择 | 支持 | 支持 |
| 设置、开机自启 | 支持 | 支持 |
| 说完自动发送（模拟回车） | 支持 | 支持 |
| 统计看板（次数 / 字数 / 节省时间） | 支持 | 支持 |
| 系统识别 + Whisper 双模式 | 支持 | 仅本地 Whisper |
| 历史记录、AI 润色、自定义词典 | 支持 | 规划中 |

Whisper 模式完全在本机识别；macOS 系统识别由系统处理，可能使用 Apple 服务。语言目前锁定中文，模型首次使用时下载。

## 目录结构

```
macos/    Swift + SwiftPM，菜单栏应用
windows/  C# + WinUI 3（.NET 8）
.github/  GitHub Actions 工作流
```

## 构建 macOS 版

要求：macOS 14+、Xcode 15+。

```bash
cd macos
./build.sh
```

产物安装到 `~/Applications/语砚 VoxStone.app`，为 arm64 + x86_64 通用二进制。可以这样确认：

```bash
lipo -info "~/Applications/语砚 VoxStone.app/Contents/MacOS/VoiceInput"
```

首次运行需要授予：

- 麦克风权限
- 辅助功能权限（用于把文字输入到当前应用）

## 构建 Windows 版

要求：Windows 10 1809+、.NET 8 SDK、Visual Studio 2022（安装 WinUI 应用开发工作负载）。

```bash
cd windows
dotnet test tests/VoxStone.Core.Tests/VoxStone.Core.Tests.csproj
```

在 Visual Studio 中打开 `windows/VoxStone.sln` 构建并运行 App。命令行发布：

```powershell
msbuild src/VoxStone.App/VoxStone.App.csproj /restore /t:Publish `
  /p:Configuration=Release /p:Platform=x64 /p:RuntimeIdentifier=win-x64 /p:SelfContained=true
```

默认快捷键为 `Ctrl+Alt+K`。

## CI 与下载

- `macos-build`：编译 Universal（arm64 + x86_64）、ad-hoc 签名、生成 DMG，上传为 `VoxStone-macos` artifact
- `windows-build`：构建、运行单元测试、发布 win-x64，上传为 `VoxStone-win-x64` artifact

在 Actions 对应运行页面底部下载产物。artifact 默认保留 90 天。

## 构建验证

最近一次 CI（手动触发，包含 Intel 验证）的结果：

- macOS arm64 runner：Universal 产物（arm64 + x86_64）构建通过，`lipo -archs` 校验通过；DMG 挂载、`codesign --verify`、版本检查均通过
- macOS Intel runner（`macos-15-intel`）：对同一 DMG 执行 `verify.sh --check-only`，架构与签名检查通过
- Windows：Core 构建和单元测试通过，win-x64 自包含发布成功

CI 每次构建后都会自动执行 `verify.sh --check-only`；Intel job 仅在打 tag 或手动触发时运行。

实机验收使用仓库内的验证脚本：

```bash
# 只检查架构、签名、版本和 Gatekeeper 预期
./macos/verify.sh --check-only ~/Downloads/VoxStone-macos.dmg

# 安装到 ~/Applications、启动，并按清单手动验证
./macos/verify.sh ~/Downloads/VoxStone-macos.dmg
```

脚本已在本机 arm64 上检查通过；Intel CI 只覆盖架构和签名，麦克风、辅助功能、快捷键上屏仍需在 Intel 实机手动验证。

## 发布版本

推送 `v*` 格式的 tag 会自动构建并创建 GitHub Release：

```bash
git tag v1.4.3
git push origin v1.4.3
```

工作流会把 tag 版本写入 App 的 `CFBundleShortVersionString`，并把 `VoxStone-macos.dmg` 附加到 Release。已发布版本见 [Releases](https://github.com/beichen7808/voxstone/releases)。

## 签名与分发

当前 macOS 产物为 **ad-hoc 签名、未公证**，首次打开会被 Gatekeeper 拦截：

1. 系统设置 → 隐私与安全性 → 仍要打开
2. 或在终端执行 `xattr -d com.apple.quarantine "/Applications/语砚 VoxStone.app"`

如需 Developer ID 签名和公证，需要 Apple Developer Program 账号，并在仓库中配置以下 secrets：

- `MACOS_CERT_P12_BASE64`
- `MACOS_CERT_PASSWORD`
- `NOTARY_API_KEY_BASE64`
- `NOTARY_KEY_ID`
- `NOTARY_ISSUER_ID`

配置后工作流会自动导入证书、签名、提交公证并 staple，无需修改代码。

# DSH Remote · iPhone 原版 Web 壳

这个 iOS App 不再重画聊天、历史、设置或插件界面。它是一个原生 **WKWebView 壳**，打开后直接加载云电脑上的原版 DeepSeek Harness Web：

```text
iPhone App（原生 WKWebView + Keychain 保存入口密码）
        │ HTTPS + Basic Auth
        ▼
公网网关（Caddy，密码保护）
        │ 反向隧道
        ▼
云电脑上的 DSH Web（原版网页 UI + 同一份 DSH_HOME 历史/预设/插件/MCP）
```

因此页面、历史记录、模型列表、插件、MCP 连接器、预设、设置页都是 DSH 自己渲染和更新的。电脑端 DSH Web 升级后，手机下次打开/刷新加载的就是新网页，不需要在 Swift 里追着重写功能。

## 当前可用入口

本机已有部署（`D:\DSHWeb`、`D:\DSHTunnel`）：

| 项 | 值 |
| --- | --- |
| 云电脑 Web 入口（App 已预填） | `https://dshweb.38-55-152-112.sslip.io/` |
| 入口用户名 | `yan` |
| 入口密码 | 见云电脑上的 `D:\DSHTunnel\入口密码.txt`，不写入公开仓库 |
| 电脑本地 DSH Web | `127.0.0.1:3081`（由 DSHWeb 计划任务监督） |
| 反向隧道 | 公网服务器 `:20892 →` 云电脑 `127.0.0.1:3081` |
| 公网网关 | Caddy Basic Auth，成功后下发网关记住 Cookie 与 DSH 签名会话 Cookie |

已实测：无密码公网请求返回 401；使用入口用户名/密码认证后，`dshweb.38-55-152-112.sslip.io` 返回 `DeepSeek Harness` 的 200 HTML 页面（9 个 script、含 DSH boot 数据）。`入口密码.txt` 里旧的 `dsh.38-55-152-112.sslip.io` 记录当前返回 502，App 默认使用可用的 `dshweb` 入口。

## 已产出的 IPA（可安装）

2026-12-24 02:26 由 GitHub Actions 的 `macos-26` + Xcode 26.6 实际 `xcodebuild` 编译成功（run `51406323098`，全部 9 个步骤 `success`，含 IPA 结构检查与 SHA-256 校验）：

```text
文件：DshRemote-unsigned.ipa
大小：284105 字节
SHA256：1a974784e7cc3b1130033d0b9f44393e58422a07b37d9ddd6322f1193c8235fd
固定下载：https://github.com/yanguoxing7-spec/dsh-remote-ios/releases/download/dsh-ios-latest/DshRemote-unsigned.ipa
```

本地产物副本也放在工作区 [`dsh-remote-ipa/`](../dsh-remote-ipa/)（含 `使用说明.txt` 与 `.sha256`）。

已验证内容：`Payload/DshRemote.app` 结构正确；主二进制 Mach-O `arm64`（CPU type 16777228），约 1.2 MB；`Info.plist` 为编译后的 `bplist00`；二进制内含默认入口 `dshweb.38-55-152-112.sslip.io`。IPA 未签名，用你自己的 Apple ID 重签后安装。

> 这个入口能让持有密码的人操作云电脑上的 DSH（DSH 有文件/终端等工具），请把密码当作电脑管理员密码保管。建议尽快为入口更换强密码，并只通过 HTTPS 使用。

## IPA 从哪来

`.github/workflows/build-ipa.yml` 在 GitHub Actions 的 macOS runner 上执行真实 `xcodebuild -sdk iphoneos`，不签名，然后：

1. 把 `DshRemote.app` 打成 `DshRemote-unsigned.ipa`；
2. 校验二进制架构、Info.plist 和 IPA 目录结构；
3. 作为 Actions artifact 上传；
4. 发布到 GitHub Release `dsh-ios-latest`，固定下载地址：

```text
https://github.com/yanguoxing7-spec/dsh-remote-ios/releases/download/dsh-ios-latest/DshRemote-unsigned.ipa
```

未签名 IPA 不能直接安装。用 AltStore / SideStore / Feather / 爱思助手等以你自己的 Apple ID 重签后安装；免费签名通常 7 天续签。Bundle ID 为 `com.example.dshremote`，最低 iOS 16。

构建日志也在 Actions 的 `xcodebuild-log-*` artifact 中。仓库的 Node 单测只用于原桌面桥接插件输入校验，不是 App 功能依赖。

## App 里怎么用

1. 第一次打开进入「DSH · 原版 Web」连接页；入口地址已预填，用户名已预填 `yan`。
2. 从云电脑的 `D:\DSHTunnel\入口密码.txt` 取出 `Password`，填入「入口访问密码」，点「连接并打开 DSH」。
3. 原生 WKWebView 会带 Basic Auth 访问公网 Caddy；Caddy 完成认证后下发 `dshweb_remember` 与 DSH 的 `dsh-auth-*` 会话 Cookie。
4. App 用 WebKit 默认持久数据存储保存 Cookie/本地存储，并由 iOS Keychain 保存入口地址、用户名、密码；下次直接进入原版网页。
5. 顶部原生条提供后退、前进、刷新、连接设置；其余页面区域全部是 DSH 原版网页。

### 更换入口

右上角齿轮 → 修改 URL / 用户名 / 密码 → 保存并重新连接。断开并清除只清 App 本机保存的入口与密码，不删除云电脑上的 DSH 会话；如需彻底退出共享登录态，还应清除 Safari/网站数据或在 DSH 中撤销设备会话。

## 原版能力与平台边界

- **显示与操作**：WKWebView 直接执行原版 DSH Web 前端，页面、历史列表、模型、工具、插件管理、MCP、预设均由云电脑的 DSH 提供。WebSocket、Cookie、下载、上传、剪贴板由 WebKit 按系统能力处理。
- **不是离线原生客户端**：iPhone 不运行 Electron/Node/PowerShell 插件；它显示并控制云电脑上那套真实 DSH。云电脑关机、断网、DSH Web 或隧道停了，App 会显示重试/检查入口。
- **Web 与桌面共用数据**：云电脑部署使用同一个 `DSH_HOME` 会话库，所以历史是同一份；桌面端专属预设已在 Web profile 里做了同名兼容别名，共享会话可继续。
- **不是字节级等同桌面壳**：iPhone 屏幕、iOS Safari/WebKit 的交互和桌面 Electron Chromium 不同；页面内容与后端是原装，不能保证桌面 Electron 的每个桌面专属行为（例如 Windows 本地弹窗、系统托盘）都在 iOS 出现。
- **同步更新**：网页更新由云电脑 DSH 更新自动生效；iOS 壳只在入口逻辑、权限或 WKWebView 兼容层需要变化时才要重新构建。App 不需要为每个桌面 UI 功能单独移植。
- **安全**：入口密码只保存在 Keychain（APK 风格的硬编码不存在于此 IPA），仓库不包含云电脑密码、DSH token、Cookie、API key 或私钥。请勿把这些值提交到 GitHub。
- **可复现构建的已知边界**：2026-12-23 夜间该账号的 macOS runner 曾多次排队 15 分钟后被取消（Ubuntu 正常），属临时容量问题；现在 `macos-26` 可正常分配。若再次长期排队，可按 `.github/workflows/build-ipa.yml` 的 fallback 只产出源码包，或用你自己的 Mac 运行同一条 `xcodebuild` 命令。

## 仓库结构

```text
.github/workflows/build-ipa.yml     # macos-26 xcodebuild → 未签名 IPA → Release
phone-remote-ios/
  DshRemote.xcodeproj/              # Xcode 工程
  DshRemote/App.swift               # ★ v2：WKWebView 壳、Keychain、Basic Auth、设置页
  DshRemote/ContentView.swift       # v1 原生遥控参考界面（当前未挂到入口）
  DshRemote/Models.swift, Network.swift, Speech.swift, ViewModel.swift
phone-remote/                       # v1 可选桌面桥接插件（原版 Web 壳不依赖它）
```

`phone-remote-ios` 里的旧原生遥控代码仍在工程编译集合中，但 `@main` 只启动新的 `WebGatewayRoot`。如果后续要删除旧界面，可只保留 `App.swift` 并同步从 Xcode 工程移除未使用的 Swift 文件。

## 本地构建/发布

推送到 `main` 或手动运行 workflow：

```bash
gh workflow run build-ipa.yml --repo yanguoxing7-spec/dsh-remote-ios
```

成功后:

```bash
curl -L -o DshRemote-unsigned.ipa \
  https://github.com/yanguoxing7-spec/dsh-remote-ios/releases/download/dsh-ios-latest/DshRemote-unsigned.ipa
```

桌面 Web 部署的本地脚本在云电脑 `D:\DSHWeb\start.ps1`、`tunnel.ps1`、`tasks.ps1`；计划任务 `DSHWeb` / `DSHWebTunnel` 已在运行。对外入口只应暴露经过认证的 HTTPS 网关，不要直接把 3081 或桌面 21080 映射到公网。

# DSH 手机遥控 · iOS 原生版

SwiftUI 原生实现，无 WebView。功能对齐 `phone-remote` 插件接口：

- 服务器地址 + 端口 + 令牌（存 Keychain，下次打开自动连）
- 聊天：`POST /message` 发送，SSE `/stream` 收回复（按 id 去重）
- 授权批准卡片：`POST /answer`
- 屏幕直播：`/stream.mjpeg`（MJPEG 解析成 UIImage），失败自动切 `/screen` 轮询
- 语音输入：系统 `SFSpeechRecognizer`（zh-CN）
- 连接状态：未连接 / 连接中 / 已连接 / 断线自动重连

## 编译运行

1. macOS 上打开 `DshRemote.xcodeproj`
2. Signing & Capabilities 勾选 Automatically manage signing，选一个 Team（免费 Apple ID 也行，7 天有效）
3. 把 `com.example.dshremote` 改成唯一 Bundle ID
4. 连 iPhone，点 ▶ 运行

## 打 IPA

- 本地签名：Xcode → Product → Archive → Distribute App
- 未签名 IPA（SideStore 用）：仓库根目录的 `.github/workflows/build-ios.yml`，
  macOS runner 上 `xcodebuild` + `CODE_SIGNING_ALLOWED=NO`，产出 `DshRemote-unsigned.ipa`
  作为 artifact 下载。

## 权限说明

Info.plist 已声明：局域网 HTTP（ATS 例外）、本地网络、麦克风、语音识别。首次使用
语音时会弹授权，允许即可。

# DSH Remote · iPhone 原生遥控端

把 Windows 上正在运行的 **DeepSeek Harness（DSH）** 接到 iPhone：

- **聊天使用原版 DSH 会话**：手机发出的每条消息进入电脑上的手机专用 agent，沿用默认预设、模型、全部工具、MCP、技能与已安装插件；执行仍在电脑上。
- **看电脑屏幕**：MJPEG 直播，失败时可切轮询模式。
- **直接控制鼠标键盘**：不是只让 AI 代点。iPhone 的触摸手势直接转成 Windows 鼠标移动、左右键、双击、拖拽、滚轮和 Unicode 文本/快捷键输入。
- **人工与 AI 共用同一台电脑**：屏幕页适合自己直接点；聊天页适合让 DSH 用它的全部工具完成多步任务。授权请求会推送到手机。

## 必须说清楚的边界

这是**原生 iOS 遥控客户端 + 桌面 DSH 桥接插件**，不是把 Electron/Node/PowerShell 插件重新编译成手机本地代码。

DSH 桌面端依赖 Windows 的进程、文件系统、CUA、本地 MCP、定时任务和 PowerShell 等能力；这些无法塞进 iOS App Sandbox 原样运行。因此电脑必须开机、解锁并运行 DSH 与 `phone-remote` 插件。手机端提供原版能力的完整远程入口，插件本身仍留在电脑上，不会因换手机而丢失。

## 功能与手势

| 场景 | 操作 |
| --- | --- |
| 让 DSH 做事 | 聊天页发送文字/语音/图片/视频；任务、工具和插件在电脑端执行 |
| 看屏幕 | 底部「屏幕遥控」标签，默认直播；可切轮询 |
| 左键 | 在屏幕上轻点 |
| 双击 | 双击 |
| 右键 | 在画面上长按约半秒 |
| 拖拽 | 单指按住并移动 |
| 滚轮 | 双指上下滑动 |
| 输入文字 | 屏幕下方文字框输入后点发送，文字进入电脑当前焦点窗口 |
| 快捷键 | Esc、Tab、退格、回车、方向键、Ctrl+C/V/Z、Alt+Tab、Win |
| 文件 | 文件页列出电脑 `phone-remote-uploads` 中由手机上传的图片/视频 |

## 安装到 iPhone

GitHub Actions 在 macOS runner 上用 Xcode 编译真机 `arm64` **未签名 IPA**：

1. 打开本仓库的 Actions，下载最新成功运行的 `DshRemote-unsigned-*.ipa`，或从 Releases 的 `dsh-ios-latest` 下载 `DshRemote-unsigned.ipa`。
2. 未签名 IPA 不能直接点安装。用 AltStore / SideStore / Feather / 爱思助手等工具，以你自己的 Apple ID 重签后安装到 iPhone（免费账号签名的 App 通常 7 天需续签）。
3. 在本机重新构建：运行 `gh workflow run build-ipa.yml` 或推送 `main`。

Bundle ID 目前是 `com.example.dshremote`；用自己的签名工具重签时可改为唯一 ID。App 最低 iOS 16。

## 启动桌面桥接

插件源码在 [`phone-remote/`](phone-remote/)，它作为 DSH profile 的本地 bundle 运行。将这一版文件更新到 DSH 已链接的插件目录，然后在 DSH 插件管理里重新加载/重启 DSH：

```text
phone-remote/
  index.js              # HTTP + SSE + MJPEG + /input 路由
  input.js              # 输入白名单与持久 PowerShell helper 管理
  input-helper.ps1      # Win32 鼠标/键盘执行器（仅 Windows）
  package.json
  cordis.patch.yml
  page.html, manifest.json, icon.svg, locale/
```

插件首次加载后会监听 `0.0.0.0:8787`。在**电脑浏览器**打开 `http://127.0.0.1:8787/pair` 查看二维码和 6 位配对码。

> 电脑上的 DSH 日志会输出一次性配对码，`/pair` 页面本身含配对令牌。只应在可信局域网或自己的 Tailscale 网络内使用；不要把 8787 端口直接映射到公网。跨网络建议两端登录同一 Tailscale，用电脑的 `100.x.x.x` 地址连接，链路由 Tailscale 加密。

iPhone 与电脑同一 Wi-Fi（或同一 Tailscale）后，在 App 里扫二维码，或手输：

```text
电脑地址：10.0.60.2（当前局域网）  或  100.78.149.31（当前 Tailscale）
端口：8787
凭证：配对页显示的 6 位配对码
```

内网地址可能随网络变化，以电脑 `ipconfig` / Tailscale 实际地址为准。配对成功后存入 iOS Keychain，下次自动连接。

## 插件配置

`phone-remote` 在 DSH cordis 配置行的 `config` 中支持：

| 键 | 默认 | 说明 |
| --- | --- | --- |
| `host` / `port` | `0.0.0.0` / `8787` | 桥接监听地址与端口 |
| `secret` | 自动生成 UUID | 强访问令牌；建议在配置里固定，二维码和 API 都会带它 |
| `consent` | `ask` | 电脑上的授权请求推到手机；`allow` 仅对纯 approval 自动同意 |
| `preset` / `workspace` | 默认预设 / 当前工作区 | 手机 agent 使用的 DSH 预设与工作目录 |
| `screenFps` | `3` | 直播帧率 1–15 |
| `screenCapture` | `true` | 是否允许抓屏 |
| `inputControl` | `true` | 是否允许原生端直接鼠标键盘注入；关闭后 `/input` 返回 403 |
| `answerTimeoutMs` | `120000` | 手机不在线时授权回退电脑端等待时间 |

手机专用 agent 的生命周期跟随插件；重启 DSH 后创建新会话。需要操作特定会话/文件时直接在聊天里说明路径或要求使用已有项目即可，DSH 的全部本地工具仍在电脑上。

## 原生输入协议

`POST /input` 需要同一个 `token`/`code` 或 `Authorization: Bearer`，支持：

```json
{"type":"move","x":0.5,"y":0.25}
{"type":"button","button":"left","action":"click"}
{"type":"wheel","deltaY":-2}
{"type":"key","key":"c","modifiers":["ctrl"]}
{"type":"text","text":"任意 Unicode 文本"}
```

`x`,`y` 是电脑画面内归一化坐标；桌面端按虚拟桌面真实尺寸还原为绝对坐标，处理了 DPI。`action` 可为 `down/up/click/double`，鼠标键 `left/right/middle`。`deltaY` 以滚轮格为单位，正上负下。输入事件经白名单校验后交给常驻 PowerShell helper，逐个确认；不经过 shell 字符串拼接，不执行任意代码。

## 实测状态与已知限制

- Windows 本机已验证：插件 HTTP 健康检查、屏幕抓取、SSE 聊天/授权协议；`input.js` 校验测试全部通过；Win32 helper 已成功编译并回传真实指针移动确认。
- iOS Swift 工程以 GitHub Actions 的 `xcodebuild` 实际结果为准；构建日志和 IPA 会作为 workflow artifact 上传。
- iPhone 锁屏、切到后台或电脑锁屏/UAC 安全桌面时，系统会暂停直播或禁止普通桌面输入注入；回到 App 并解锁电脑即可。
- 未签名包必须用户自行重签；仓库不包含任何 Apple 开发者证书、私钥或用户 DSH 密钥/会话数据。
- 直接触摸控制是独立的桌面输入通道；当 DSH agent 同时在操作鼠标时两者会竞争指针，建议人工接管屏幕时先让聊天任务停下。

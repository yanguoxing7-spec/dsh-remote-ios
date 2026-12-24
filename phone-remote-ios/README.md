# DSH iOS（原生版）

2026-12-24 起，本目录的 `DshRemote` 工程是**原生 SwiftUI 客户端**，替代之前的 WKWebView 套壳版（旧套壳源码文件 App.swift / ContentView.swift / Network.swift / Speech.swift / ViewModel.swift 仍保留在本目录，未被新工程引用）。

- 会话列表 / 聊天 / 模型选择 / 新建 / 改名 / 归档 / 设置，全部原生控件，主界面零 WKWebView
- 本地缓存会话与最近消息，打开先出缓存再后台刷新；流式输出逐字显示
- 工具调用与结果可展开，思考过程可折叠；断线自动重连
- 会话被电脑端占用时提示并可只读查看
- 密码存 iOS 钥匙串，首次填一次；入口地址可在设置里改
- 有正式图标（icon-1024.png.b64，构建时由工程脚本阶段解码进 Assets.xcassets）与启动屏

数据走云电脑 DSH 后端同一套接口（与 DSH Web 相同）：`POST /api/<endpoint>` RPC + `WS /api/remote.mux` 的 `session/follow` 流。历史、模型、插件、MCP 都在云电脑侧，手机与电脑共用同一份数据；插件和工具在云电脑上执行，App 只显示过程与结果。

编译：仓库已有 GitHub Actions workflow（.github/workflows/build-ipa.yml），push 到 main 且改动在 phone-remote-ios/** 时自动编译未签名 IPA 并发布到 Release `dsh-ios-latest`。SideStore/AltStore 自签安装，免费签名 7 天续签。
Bundle ID: cn.qinxiu365.dshnative

构建触发记录：2026-12-24 原生版首次编译排队被取消，重新触发。
构建触发记录：第二轮排队亦被取消，第三轮重新触发。
构建触发记录：第三轮排队亦被取消（GitHub macOS runner 容量短缺），第四轮重新触发。
构建触发记录：第5轮并发触发（多 run 同时排队提高拿到 macOS runner 概率）。
构建触发记录：第6轮并发触发（多 run 同时排队提高拿到 macOS runner 概率）。
构建触发记录：第7轮并发触发（多 run 同时排队提高拿到 macOS runner 概率）。
修复编译错误：可选绑定误用、AppStorage 改 Published+UserDefaults。
并发触发 1
并发触发 2
并发触发 3
修复 AppIcon 资源目录格式（universal/ios 单尺寸），并发触发 1
修复 AppIcon 资源目录格式（universal/ios 单尺寸），并发触发 2
修复 AppIcon 资源目录格式（universal/ios 单尺寸），并发触发 3

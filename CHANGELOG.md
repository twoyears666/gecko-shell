# Changelog

## [embed-kit-legacy] - 2026-12-03

## Verified changes since embed-kit

- feat: JIT attach 默认开启（框架该有的行为）+ legacy 分支机制 ([`451302f2`](https://github.com/twoyears666/gecko-shell/commit/451302f27fa42b6992baac1d26ac3e5f8b3fb8f3); `.github/workflows/build-dsh.yml`, `browser/GeckoShell/GSHShell.swift`, `docs/EMBEDDING.md`)
- docs: 补嵌入指南 + 自动安装工具（把踩过的坑固化下来） ([`15da435f`](https://github.com/twoyears666/gecko-shell/commit/15da435f52e6bca71357ac52f4802fd4577ad410); `docs/EMBEDDING.md`, `tools/embed/install-into-app.sh`)
- fix: 等真实尺寸再建 GeckoView + 按屏幕 scale 渲染（修糊 + 台前调度） ([`6e69b8de`](https://github.com/twoyears666/gecko-shell/commit/6e69b8dee21c0039674ead96ac69c840f7174315); `browser/GeckoShell/GSHShell.swift`)
- fix: FileHandle 用了 iOS 13.4+ API，部署目标是 13.0 ([`0d61eefd`](https://github.com/twoyears666/gecko-shell/commit/0d61eefd1a9f496a5b0e023de51d332ace21176b); `browser/GeckoShell/GSHShell.swift`)
- feat: GeckoShell 加完整渲染日志 + delegate，定位白屏 ([`ca876b1e`](https://github.com/twoyears666/gecko-shell/commit/ca876b1e924cc7510ea3746d1961322b039ed37a); `browser/GeckoShell/GSHShell.swift`)
- fix: GeckoShell 编译要带 bridging header 和 include 路径 ([`16ddb50d`](https://github.com/twoyears666/gecko-shell/commit/16ddb50deee061426df6e7c0b5dc3a4240bb3cc3); `.github/workflows/build.yml`)
- fix: swiftc 不认 -miphoneos-version-min（-target 已含最低版本） ([`beb9e41e`](https://github.com/twoyears666/gecko-shell/commit/beb9e41e0567d15bb1f8f4a9a957a8a57eb23f5b); `.github/workflows/build.yml`)
- feat: embed-kit 里带上 GeckoShell.framework（解决 Swift 模块版本不兼容） ([`913d011b`](https://github.com/twoyears666/gecko-shell/commit/913d011b8489c8a36bd731cb843a24051c654783); `.github/workflows/build.yml`, `browser/GeckoShell/GSHShell.swift`, `browser/GeckoShell/GeckoShell-Info.plist`)

[Inspect exact code changes](https://github.com/twoyears666/gecko-shell/compare/embed-kit...embed-kit-legacy)

## [embed-kit] - 2026-12-02

## Verified changes since project start

- fix: 打包步骤加 set -x 诊断（上次零输出无法定位） ([`5a3a5d05`](https://github.com/twoyears666/gecko-shell/commit/5a3a5d052c91510d865bc5215a8e5c99cb1a7c75); `.github/workflows/build.yml`)
- fix: xcodebuild 不能用 -derivedDataPath 配 -target ([`463c2869`](https://github.com/twoyears666/gecko-shell/commit/463c28690ed45476d58a57840108e3c7ec4c664d); `.github/workflows/build.yml`)
- feat: 只构建 dsh 需要的两个 target，跳过 318 文件的 App ([`7fb0ed93`](https://github.com/twoyears666/gecko-shell/commit/7fb0ed932ca116dabbeb0d3817f9aa9c2667578a); `.github/workflows/build.yml`)
- feat: 缓存 Gecko 构建产物，跳过 2.5 小时的 LTO 链接 ([`b04bd715`](https://github.com/twoyears666/gecko-shell/commit/b04bd7155f7faaea28a38a85d719c9b4449af4e0); `.github/workflows/build.yml`)
- fix: Swift 整模块编译 OOM —— 改成单文件编译 + 捕获真实错误 ([`1ca4aca1`](https://github.com/twoyears666/gecko-shell/commit/1ca4aca18b1f73837433fdf5e149b9cb976c5809); `.github/workflows/build.yml`, `browser/Reynard.xcodeproj/project.pbxproj`)
- fix: 修 auto-retry 触发方式 + 加磁盘清理诊断 ([`6086ccfd`](https://github.com/twoyears666/gecko-shell/commit/6086ccfd41c51b2df52d0bedd09478a5a3fe056f); `.github/workflows/auto-retry.yml`, `.github/workflows/build-dsh.yml`, `.github/workflows/build.yml`)
- ci: 把 build-dsh.yml 自己加进 paths，让改 workflow 能触发构建 ([`48b6cd81`](https://github.com/twoyears666/gecko-shell/commit/48b6cd81e62dcb590447e852eb48818e2d3a2d61); `.github/workflows/build-dsh.yml`)
- fix: 移除 caller job 的 timeout-minutes（reusable workflow 不支持，导致解析失败） ([`fd2438f7`](https://github.com/twoyears666/gecko-shell/commit/fd2438f7b77a33f95b5016337c4cbe0354cabce7); `.github/workflows/build-dsh.yml`)
- fix: auto-retry 只数 build-dsh.yml 自己的 run，排除 workflow 语法校验噪声 ([`b027210e`](https://github.com/twoyears666/gecko-shell/commit/b027210e86f28f7192b1aa5af149d6baa82a6f48); `.github/workflows/auto-retry.yml`)
- fix: build_bundled_companion 改回 true，否则 push 触发时 prepare 被跳过、整个构建不跑 ([`4ff52714`](https://github.com/twoyears666/gecko-shell/commit/4ff52714487e901e2dfbffe3abe5d874006423c8); `.github/workflows/build-dsh.yml`)
- feat: 产出「嵌入包」供 dsh 内嵌（C 方案） ([`de575bee`](https://github.com/twoyears666/gecko-shell/commit/de575bee76698d0b57a5619078caa5d83b5d40f9); `.github/workflows/build-dsh.yml`, `.github/workflows/build.yml`)
- feat: 真正的 Electron 化 —— 隐藏全部浏览器 chrome，内容铺满整屏 ([`e2040e9b`](https://github.com/twoyears666/gecko-shell/commit/e2040e9b98aeeba90e63e4a00ffabe00afb10677); `browser/Reynard/Client/Interface/BrowserViewController.swift`, `browser/Reynard/SceneDelegate.swift`)
- fix: 不设 MOZ_REQUIRE_SIGNING（上游改成布尔开关，=0 会报错） ([`d2d3f779`](https://github.com/twoyears666/gecko-shell/commit/d2d3f779acc470d9e9c1a1877607382b5217f9b4); `tools/development/build-gecko.sh`)
- fix: 恢复 shell 脚本可执行位（build-gecko.sh Permission denied） ([`26234093`](https://github.com/twoyears666/gecko-shell/commit/26234093eb4b366047a99acb6d4095613c51490d); `browser/Scripts/AddGecko.sh`, `tools/ci/gecko-engine-key.sh`, `tools/development/build-gecko.sh`)
- ci: workflow 改名为 gecko-shell ([`0306ee59`](https://github.com/twoyears666/gecko-shell/commit/0306ee599056257d10d5ad9b959e4b496e53e3aa); `.github/workflows/build-dsh.yml`)
- refactor: gecko-shell 纯框架化 —— 不编译 dsh、不起内核 ([`22e8a42b`](https://github.com/twoyears666/gecko-shell/commit/22e8a42b635f27dd09665ba225c6feef5c2a7e17); `browser/Reynard/DSHLauncher.swift`, `browser/Reynard/Resources/Info.plist`, `browser/Reynard/SceneDelegate.swift`)
- fix: Swift 编译错误（posix_spawn 类型用 Optional nil，typecheck 通过） ([`1a34cad7`](https://github.com/twoyears666/gecko-shell/commit/1a34cad7f286e5e839863a5625b3ccf4a5b84acd); `browser/Reynard/DSHLauncher.swift`)
- fix: Swift environ/strerror 编译问题（避免 1 小时编译后才发现） ([`f668469a`](https://github.com/twoyears666/gecko-shell/commit/f668469a0f87a13f2dcf90619f5d841568c78d53); `browser/Reynard/DSHLauncher.swift`)
- fix: 恢复 engine/firefox 和 support/idevice 的 submodule gitlink ([`216248df`](https://github.com/twoyears666/gecko-shell/commit/216248df3570156217e024c9f85ba45cd6ca6530); `engine/firefox`, `support/idevice`)
- ci: 加 build-dsh.yml 入口，绕过 owner 限制触发完整 iOS 构建 ([`30ac6464`](https://github.com/twoyears666/gecko-shell/commit/30ac64641b48e1b5401deb5e54f740fe7a5b6e7b); `.github/workflows/build-dsh.yml`)
- feat: Electron 化改造 —— 启动自动加载 dsh Web UI + 内置内核启动 ([`57a6338e`](https://github.com/twoyears666/gecko-shell/commit/57a6338e5fcc5b704d7d31b842ee3ea6a87adf35); `browser/Reynard/DSHLauncher.swift`, `browser/Reynard/SceneDelegate.swift`)

[Inspect exact code changes](https://github.com/twoyears666/gecko-shell/commits/embed-kit)

This log records verified, release-specific changes. The [Factual release changelog](.github/workflows/release-changelog.yml) GitHub Action adds entries based on the actual commits between published releases. Entries are not fabricated for older versions that have not been audited.


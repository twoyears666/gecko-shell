# 把 gecko-shell 嵌进你自己的 App

本文是**宿主 App** 的集成契约。gecko-shell 产出的 `embed-kit.zip` 只是一个
「零件包」，要让它在一个非 Reynard 的 App 里真正跑起来，宿主必须满足下面
每一条 —— 少一条就会白屏，而且**不会有任何错误提示**。

> 这些规则不是推导出来的，是在 dsh 的移植过程中一条条踩出来的。
> 每条后面都标了「症状」，方便对照排查。

---

## 1. embed-kit 里有什么

```
embed-kit/
  Frameworks/
    GeckoView.framework/        API 层（含 Modules/GeckoView.swiftmodule）
    GeckoShell.framework/       本仓库的封装层（GSHShell）
    XUL                         引擎主体（约 220MB）
    lib*.dylib                  9 个依赖（NSS / 媒体 / 图形）
  PlugIns/
    Reynard Helper.appex/       引擎渲染进程
  GIT_SHA
```

**appex 的路径必须保持 `PlugIns/Reynard Helper.appex`** —— Gecko 是写死路径找它的
（`NSExtensionUtils.mm` 里 `builtInPlugInsURL` + `"Reynard Helper.appex"`）。

---

## 2. 五条硬性要求

### 2.1 appex 的 `CFBundleIdentifier` 必须以宿主 bundle id 为前缀

```
宿主 App     CFBundleIdentifier = com.example.myapp
Helper.appex CFBundleIdentifier = com.example.myapp.Helper   ← 必须
```

上游 Reynard 的 appex 叫 `com.minh-ton.Reynard.Helper`，宿主是
`com.minh-ton.Reynard`，所以它天然合规。**你换成自己的 bundle id 之后就断了。**

- **症状**：白屏。`minimal.log` 里永远没有「子进程启动」。
- **原因**：iOS 要求 app extension 的 id 是宿主 id 的子域，否则拒绝注册/启动。
- **注意**：Gecko 只把 appex **自己的** id 传给 `NSExtension`，所以改 id 安全，
  不影响 Gecko 定位（它按路径找）。

### 2.2 appex 的可执行文件必须有 `x` 位

```
-rwxr-xr-x  PlugIns/Reynard Helper.appex/Reynard Helper
```

- **症状**：同上，白屏，扩展起不来。
- **坑**：`actions/upload-artifact` 之类的打包环节**会丢掉权限位**（755 → 644）。
  CI 里必须在打包步骤显式 `chmod 755`，不能指望它保留。
- **特别容易漏**：文件名带空格（`Reynard Helper`），用
  `for f in $(find ...)` 会被 shell 拆成两个词，chmod/ldid 静默失败。
  **必须用 `find -print0` + `while IFS= read -r -d ''`**。

### 2.3 appex 必须签名（ldid 伪签即可）

```sh
ldid -S<appex 的 entitlements> "PlugIns/Reynard Helper.appex/Reynard Helper"
```

- **症状**：`codesign -dv` 显示 `code object is not signed at all`，白屏。
- **顺序**：**先改 Info.plist（bundle id），再签名**。改 plist 会让已有签名失效。

### 2.4 装完必须 `pluginkit -a` 注册扩展

```sh
pluginkit -a "/path/to/YourApp.app/PlugIns/Reynard Helper.appex"
```

- **症状**：白屏。`uicache` 只注册 App 本身，**不会**注册 PlugIns 里的扩展。
- dpkg / 手动拷贝安装的 App，系统不会自动扫描扩展。
- 有时要重启 SpringBoard 才生效。

### 2.4b 宿主必须声明本地化，否则 Gecko 报 en-US

Gecko 的 `navigator.languages` 来自 **app bundle 的本地化声明**。
不声明的话它一律报 `en-US`，于是：

- 网页里的 `navigator.language` 是 `en-US`
- 任何按浏览器语言判断语种的逻辑（包括 dsh 的 locale 插件）都会走英文
- 用户在系统里设了中文，界面还是英文

宿主 `Info.plist` 里必须有：

```xml
<key>CFBundleDevelopmentRegion</key>
<string>zh-Hans</string>
<key>CFBundleLocalizations</key>
<array>
    <string>zh-Hans</string><string>zh-Hant</string>
    <string>en</string><string>ja</string><string>es</string>
    <string>fr</string><string>de</string><string>ru</string>
    <string>pt</string>
</array>
```

- **症状**：系统是中文，界面却是英文。
- 声明之后 `navigator.languages` 会跟随系统语言列表（按偏好排序）。
- `CFBundleDevelopmentRegion` 决定「系统语言不在列表里」时的兜底。

### 2.5 宿主要带这些 entitlement

```xml
com.apple.private.security.no-sandbox            = true
com.apple.private.security.no-container          = true
com.apple.private.security.container-required    = false
com.apple.private.persona-mgmt                   = true    ← JIT helper 要用
com.apple.developer.kernel.extended-virtual-addressing = true
com.apple.developer.kernel.increased-memory-limit      = true
com.apple.security.cs.allow-jit                  = true
com.apple.security.cs.allow-unsigned-executable-memory = true
com.apple.security.iokit-user-client-class       = [IOSurfaceRootUserClient, AGXDeviceUserClient, ...]
```

- `no-container = false` / `container-required = true` **会让 App 跑进容器沙盒，
  于是 exec 自己的子进程被拒（EPERM）** —— 如果宿主还要 spawn 别的东西
  （比如 node 内核），这两条必须是 true/false。
- `iokit-user-client-class` 缺了会退化成软件渲染，很卡。

---

## 3. 集成步骤

### 3.1 拷零件

```sh
cp -R embed-kit/Frameworks/.  YourApp.app/Frameworks/
cp -R embed-kit/PlugIns/.     YourApp.app/PlugIns/
```

### 3.2 改 appex 的 bundle id

```sh
HOST_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" YourApp.app/Info.plist)
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $HOST_ID.Helper" \
    "YourApp.app/PlugIns/Reynard Helper.appex/Info.plist"
```

### 3.3 恢复可执行位

```sh
find YourApp.app/Frameworks YourApp.app/PlugIns -type f -print0 \
  | while IFS= read -r -d '' f; do
        case "$f" in
            *.dylib|*/XUL|*/GeckoView|*/GeckoShell|*"Reynard Helper")
                chmod 755 "$f" ;;
        esac
    done
```

### 3.4 逐个签名

```sh
find YourApp.app/Frameworks YourApp.app/PlugIns -type f -print0 \
  | while IFS= read -r -d '' f; do
        case "$f" in
            *.dylib|*/XUL|*/GeckoView|*/GeckoShell|*"Reynard Helper")
                ldid -S"YourApp.app/entitlements.plist" "$f" ;;
        esac
    done
```

### 3.5 设备上注册扩展

```sh
pluginkit -a "/var/jb/Applications/YourApp.app/PlugIns/Reynard Helper.appex"
```

---

## 4. JIT：不接的话慢到不可用

Gecko 的渲染跑在子进程里（`gpu` / `tab` / `rdd`）。这些子进程**默认没有 JIT**，
跑在解释器模式，慢到基本没法用。

### 4.0 最简接法（推荐）

框架已经内置了 JIT attach，宿主只要在 `bootstrap` 之后调一次：

```objc
void (*enableJIT)(void) = dlsym(handle, "gsh_enable_jit");
if (enableJIT) enableJIT();
```

**默认是关闭的** —— 这样已经在宿主侧自己实现 JIT 的 App 不会被重复
attach 干扰，可以按自己的节奏切换。

开启后框架会自动：
- 监听 `GeckoRuntime.ChildProcessDidStart`
- 按 `userInfo["pid"]` 逐个 attach（**pid 是动态的，每次都不同**）
- 同一个 pid 只 attach 一次（去重）
- attach 前 `kill(pid, 0)` 探活，已退出就跳过
- 日志写 `gecko.log`

### 4.1 机制（自己实现时参考）

1. 宿主把 `jb_ptrace_jit`（或 `ts_ptrace_jit`）放进 App bundle，用
   `platform-application` + `no-sandbox` 的 entitlements 签名。
2. 监听通知 `GeckoRuntime.ChildProcessDidStart`，
   `userInfo["pid"]` 是子进程 pid，`userInfo["processType"]` 是 `gpu`/`tab`/`rdd`。
3. 以 **root** 身份 spawn `jb_ptrace_jit <pid>`：

```objc
posix_spawnattr_t attr;
posix_spawnattr_init(&attr);
posix_spawnattr_set_persona_np(&attr, 99, POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE);
posix_spawnattr_set_persona_uid_np(&attr, 0);
posix_spawnattr_set_persona_gid_np(&attr, 0);
posix_spawn(&helperPid, helperPath, NULL, &attr, argv, NULL);
waitpid(helperPid, &status, 0);
```

`POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE` 的值是 **1**（不是 0x40000000）。

### 4.2 两个必须做的检查（框架已内置）

```objc
// 1) 去重：同一个 pid 只 attach 一次。
//    Gecko 会为 gpu/tab/rdd 各起一个子进程，页面重载还会再起，
//    重复 spawn 只会互相干扰。
// 2) 探活：通知到处理之间子进程可能已经退出。
if (kill(pid, 0) != 0) return;
```

- **症状（没做检查）**：日志里反复给同一个 pid 开 JIT，越跑越卡。

---

## 5. 渲染层

### 5.1 用法

```objc
// main() 里，UIApplicationMain 之前，只调一次
gsh_bootstrap(argc, argv);   // ← 不会返回（内部 XRE_main 接管了 App 生命周期）

// 之后由 SceneDelegate 建窗口
Class c = NSClassFromString(@"GSHShell");
UIViewController *vc = [c performSelector:@selector(makeViewControllerWithURL:)
                               withObject:urlString];
```

### 5.2 必须用 SceneDelegate，不能用 AppDelegate

Gecko 的 `nsAppShell` 会自己调：

```objc
UIApplicationMain(1, argv, nil, @"AppShellDelegate");
```

**delegate 是 Gecko 的**。所以：

- 界面必须由 **SceneDelegate** 提供（iOS 通过 `UIApplicationSceneManifest`
  直接实例化它，与 delegate class 无关）
- `AppDelegate` 不要建窗口，否则会被覆盖
- `main()` 里 bootstrap 之后**不要**再调 `UIApplicationMain`（永远执行不到）

- **症状（没做）**：App 起来 13 秒后被看门狗杀掉（`termination.code = 0xDEAD10CC`），
  因为主线程被 Gecko 占着、又没有窗口。

### 5.3 尺寸与清晰度

GSHShell 内部已经处理，但宿主需要知道为什么：

- `GeckoSession` / `engineView` 必须在 **`viewDidAppear`**（window 就绪、
  bounds 真实）之后创建。在 `viewDidLoad` 里建时 bounds 是 0，
  Gecko 会按很小的表面渲染再被拉伸 —— **看起来发虚**。
- 渲染精度按窗口所在屏幕的 scale 设置：

```swift
engineView.contentScaleFactor = view.window?.screen.scale ?? UIScreen.main.scale
engineView.layer.contentsScale  = engineView.contentScaleFactor
```

台前调度下窗口可能在外接显示器上，所以取 `window.screen` 而不是 `UIScreen.main`。

- 台前调度 / 分屏要求宿主 `Info.plist` 里 `UIRequiresFullScreen = false`，
  否则 iPad 不允许缩放窗口。

---

## 6. 排错清单

按顺序看日志（`/var/mobile/Media/deepseek-harness/logs/gecko.log`）：

| 日志最后出现 | 结论 |
|---|---|
| 什么都没有 | `GSHShell` 没被调到 / framework 没加载 |
| `open() 完成，isOpen=否` | session 没打开 |
| `engineView 为空` | GeckoView 没创建出来 |
| 没有 `onPageStart` | `load()` 没生效 |
| `onPageStop: success=否` | 加载失败（URL / token / 网络） |
| 有 `onPageStop` 但没有 `onFirstComposite` | 加载成功但没绘制（尺寸/布局） |
| 有 `onFirstComposite` 但屏幕白 | 画了但视图没显示（层级/遮挡） |

另外 `minimal.log` 里应该有：

```
[gecko] 子进程启动 pid=NNNN type=web
[gecko] ✓ ptrace_jit 已启动 pid=NNNN
```

**没有「子进程启动」= 扩展没起来**，回去看第 2 节的五条。

---

## 7. 一句话总结

```
扩展起不来 → 白屏，且无报错
JIT 没开   → 能显示但极慢
窗口尺寸错 → 能显示但发虚
没有 SceneDelegate → 直接被杀
```

这四种现象看起来完全不同，但根因都在本文档里。

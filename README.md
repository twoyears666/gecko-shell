# gecko-shell

把 Gecko 打包成**可嵌入的渲染层**，给越狱 iOS 上的第三方 App 用。

iOS 上的 App 只能用 WebKit。手签的越狱 App 连 WebKit 都起不来
（WebContent XPC 报 `Invalid connection identifier`，跟 entitlements 无关），
于是需要一条完全绕开 WebKit 的渲染路径 —— 这就是本仓库的用途。

产物是一个 `embed-kit.zip`，宿主 App 把它解进自己的 bundle 就能用 Gecko 渲染网页：

```
embed-kit/
  Frameworks/
    GeckoView.framework/    API 层（含 .swiftmodule）
    GeckoShell.framework/   本仓库的封装层（GSHShell）
    XUL                     引擎主体（约 220MB）
    lib*.dylib              9 个依赖
  PlugIns/
    Reynard Helper.appex    引擎渲染进程
```

## 怎么用

**1. 接入**

```sh
tools/embed/install-into-app.sh <embed-kit 目录> <你的 .app>
```

一条命令完成「拷贝 → 改 appex bundle id → 补可执行位 → ldid 签名 → 自检」。
顺序不能颠倒（改 Info.plist 会让签名失效）。

**2. 代码**

```objc
// main() 里，UIApplicationMain 之前，只调一次
gsh_bootstrap(argc, argv);   // 不返回：内部 XRE_main 接管了 App 生命周期

// 之后由 SceneDelegate 建窗口
Class c = NSClassFromString(@"GSHShell");
UIViewController *vc = [c performSelector:@selector(makeViewControllerWithURL:)
                               withObject:urlString];
```

界面必须由 **SceneDelegate** 提供 —— Gecko 的 app shell 会自己调
`UIApplicationMain(..., @"AppShellDelegate")`，用它的 delegate。用 AppDelegate
建窗口的话 App 会在 13 秒后被看门狗杀掉。

**3. 设备上注册扩展**

```sh
pluginkit -a "/path/to/YourApp.app/PlugIns/Reynard Helper.appex"
```

## 完整契约

上面三步只是骨架。**少任何一条都会白屏，而且不会有任何错误提示** ——
bundle id 前缀、可执行位、签名顺序、pluginkit、entitlements、本地化声明、
JIT 接入、尺寸与清晰度，逐条写在 **[docs/EMBEDDING.md](docs/EMBEDDING.md)**，
每条都标了「症状」，方便对照排查。

## 分支

| 分支 | 产物 | 说明 |
|---|---|---|
| `main` | `embed-kit` | 框架自带 JIT attach（`gsh_enable_jit()`，默认开启） |
| `legacy-no-gs-jit` | `embed-kit-legacy` | 不含框架 JIT，给还在宿主侧自己实现 JIT 的 App 过渡用 |

宿主已经自己管 JIT 的话先从 `embed-kit-legacy` 接，稳定后再切到 `embed-kit`
并删掉自己那份 JIT 代码。

## 构建

CI 产出（`.github/workflows/build-dsh.yml`）。Gecko 本体约 3.5 小时
（含 2.5 小时的 LTO 链接，无法缓存），但链接产物会进 actions cache，
之后命中缓存约 15 分钟。

本地构建见下方上游文档的 Building 一节。

---

以下为上游 [Reynard](https://github.com/minh-ton/reynard-browser) 的原始 README，
本仓库是它的 fork，保留以说明来源与构建方式。

---

## Installation

The latest builds are available for download on the [Releases](https://github.com/minh-ton/reynard-browser/releases) page. Please note that this project is still in an early experimental state, so expect bugs and missing features.

For common questions and troubleshooting, see the [FAQ](https://github.com/minh-ton/reynard-browser/issues/130).

Reynard is available as a standard build, a TrollStore build[^2], and a jailbroken build[^3], depending on your iOS version and installation method:

<table>
  <thead>
    <tr>
      <th>Method</th>
      <th>iOS version</th>
      <th>Build</th>
    </tr>
  </thead>
  <tbody>
    <tr>
      <td><a href="https://altstore.io/">AltStore</a> or <a href="https://sidestore.io/">SideStore</a></td>
      <td>iOS 17.4+</td>
      <td><a href="https://github.com/minh-ton/reynard-browser/releases/latest/download/Reynard.ipa"><code>Reynard.ipa</code></a></td>
    </tr>
    <tr>
      <td><a href="https://github.com/opa334/TrollStore">TrollStore</a></td>
      <td>iOS 14 - 16.6.1, 17.0</td>
      <td><a href="https://github.com/minh-ton/reynard-browser/releases/latest/download/Reynard-TrollStore.tipa"><code>Reynard-TrollStore.tipa</code></a></td>
    </tr>
    <tr>
      <td><a href="https://github.com/opa334/TrollStore">TrollStore</a></td>
      <td>Jailbroken iOS 14</td>
      <td><a href="https://github.com/minh-ton/reynard-browser/releases/latest/download/Reynard-Jailbroken.ipa"><code>Reynard-Jailbroken.ipa</code></a></td>
    </tr>
    <tr>
      <td><a href="https://havoc.app/package/trollstorelite">TrollStore Lite</a></td>
      <td>Jailbroken iOS 16.7 - 16.7.16, 17.0.1+</td>
      <td><a href="https://github.com/minh-ton/reynard-browser/releases/latest/download/Reynard-TrollStore.tipa"><code>Reynard-TrollStore.tipa</code></a></td>
    </tr>
    <tr>
      <td><a href="https://www.tigisoftware.com/default/?page_id=78">Filza File Manager</a> + <a href="https://github.com/akemin-dayo/AppSync">AppSync Unified</a></td>
      <td>Jailbroken iOS 13</td>
      <td><a href="https://github.com/minh-ton/reynard-browser/releases/latest/download/Reynard-Jailbroken.ipa"><code>Reynard-Jailbroken.ipa</code></a></td>
    </tr>
  </tbody>
</table>

[^2]: The TrollStore build provides automatic JIT enablement, better performance, and automatic app updates. For automatic app updates, make sure **URL Scheme Enabled** is turned on in TrollStore.
[^3]: The jailbroken build provides automatic JIT enablement and better performance.

> [!NOTE]
> Although jailbroken builds are available, using Reynard on a jailbroken device is not recommended. Tweaks and other system modifications may affect the browser's performance, stability, or functionality, and support for resulting issues may be limited. **On any jailbroken device**, disable tweak injection for Reynard and its extensions using tools such as [Choicy](https://github.com/opa334/Choicy).

**For AltStore or SideStore installations:**

Make sure to select **Keep App Extensions** during installation, as Reynard will not work without them.

You can also [click here](https://altdirect.app/?url=https://github.com/minh-ton/reynard-browser/releases/download/0.0.1-a1/source.json&exclude=livecontainer,stikstore,trollapps,feather) to add the AltSource for Reynard to AltStore or SideStore.

> [!IMPORTANT]
> - **LiveContainer is not supported** due to its own limitations.
> - Sideloading using a distribution certificate for signing is **not supported**.⁠
> - Other sideloading methods may be **incompatible with Reynard**, and **no support will be provided** for issues arising from them.

## Preview

### iOS 14 (iPhone 6S Plus, 14.1)

These sites are known to break or render incorrectly on iOS 14. The screenshots below compare how they load in Safari versus Reynard.

<table>
  <tr>
    <th colspan="2">github.com</th>
    <th colspan="2">chatgpt.com</th>
    <th colspan="2">apple.com</th>
  </tr>
  <tr>
    <td align="center">Safari</td>
    <td align="center">Reynard</td>
    <td align="center">Safari</td>
    <td align="center">Reynard</td>
    <td align="center">Safari</td>
    <td align="center">Reynard</td>
  </tr>
  <tr>
    <td>
      <img width=150 src="https://github.com/user-attachments/assets/d89f4385-c478-4aea-aa9d-6c9fca72252b"><br>
    </td>
    <td>
      <img width=150 src="https://github.com/user-attachments/assets/279f8268-b196-415d-9199-66c06989ae7f"><br>
    </td>
    <td>
      <img width=150 src="https://github.com/user-attachments/assets/1a68024e-83d4-489c-a576-26d5ea43011c"><br>
    </td>
    <td>
      <img width=150 src="https://github.com/user-attachments/assets/eb8f0073-04c2-436d-b66c-9ba2af8e56c2"><br>
    </td>
    <td>
      <img width=150 src="https://github.com/user-attachments/assets/0e52fbf1-af5d-4a83-9bba-50c5d1e15d57"><br>
    </td>
    <td>
      <img width=150 src="https://github.com/user-attachments/assets/edbd8e50-a02d-4107-a5e2-f8ab2c6382bb"><br>
    </td>
  </tr>
</table>

### iOS 15 (iPhone 7, 15.8.6)

<table>
  <tr>
    <td>
      <img width=150 src="https://github.com/user-attachments/assets/e716f563-8ab5-4d3c-b49a-4bb66fc78d59"><br>
    </td>
    <td>
      <img width=150 src="https://github.com/user-attachments/assets/33ece0a3-c876-40c5-acdc-26ea3ac9b9b6"><br>
    </td>
    <td>
      <img width=150 src="https://github.com/user-attachments/assets/96ed97e3-aa57-4b80-adee-108699fef90d"><br>
    </td>
    <td>
      <img width=150 src="https://github.com/user-attachments/assets/e9018214-53ef-41b2-a92c-ed03e7d2a366"><br>
    </td>
    <td>
      <img width=150 src="https://github.com/user-attachments/assets/abe83082-1fc6-4ee9-999e-f81e1712ac13"><br>
    </td>
  </tr>
</table>

### iOS 26 (iPhone 13 mini, 26.1)

Reynard also works great on the latest version of iOS!

<table>
  <tr>
    <td>
      <img width=150 src="https://github.com/user-attachments/assets/62568ad7-c84c-4623-a560-f679c2a47755"><br>
    </td>
    <td>
      <img width=150 src="https://github.com/user-attachments/assets/4c43cda8-5451-4876-9556-2529a36e0e62"><br>
    </td>
    <td>
      <img width=150 src="https://github.com/user-attachments/assets/d213427d-c207-4129-82b4-a19b091072e0"><br>
    </td>
    <td>
      <img width=150 src="https://github.com/user-attachments/assets/f0e7b590-63be-44cf-87c2-c790c59bd915"><br>
    </td>
    <td>
      <img width=150 src="https://github.com/user-attachments/assets/6015bbc0-727c-4fca-9756-3ec3d256f162"><br>
    </td>
  </tr>
</table>

## Building

> [!WARNING]
> Build instructions are included below for reference. Please be aware that I **do not** provide support for issues or errors encountered during the build process.

To build the project, you'll need Xcode, [Python 3](https://www.python.org/downloads/), and [Rust & Cargo](https://doc.rust-lang.org/cargo/getting-started/installation.html).

Clone the repository.

```bash
git clone --recursive https://github.com/minh-ton/reynard-browser
cd reynard-browser
```

Download Gecko and apply patches.

```bash
./tools/development/update-gecko.sh
./tools/development/apply-patches.sh
```

Build dependencies and the Gecko engine.

```bash
./tools/development/build-idevice.sh
./tools/development/build-gecko.sh
```

To run Reynard, open `Reynard.xcodeproj` in Xcode and build/run it from there.

## Development

This project initially started out of curiosity. I wanted to see if I could get Gecko to run without the [BrowserEngineKit](https://developer.apple.com/documentation/browserenginekit) framework, so it could be further modified to support iOS versions as far back as possible. I got it working, and since then, I’ve been focusing on developing engine patches for better integration with iOS, fixing bugs, and turning Reynard into a full, usable browser.

If you’ve come across this repository and find it interesting, I’d love to get help or collaborate on it. I’m learning as I go here and don’t have much prior experience with iOS app development or with Gecko itself, so any contributions, feedback, or pointers would be greatly appreciated.

You can also help translate Reynard into more languages, or support the time I spend working on the project through the links below.

<a href="https://crowdin.com/project/reynard-browser"><img height="40" src="https://github.com/user-attachments/assets/5f00681e-c31a-4c7f-87fe-caaf67ee52d7" /></a>
<a href="https://buymeacoffee.com/hnimnot"><img height="40" src="https://github.com/user-attachments/assets/ea72836b-3d60-4ffc-be93-d62d5df51047" /></a>

## Acknowledgements

本仓库是 [Reynard](https://github.com/minh-ton/reynard-browser) 的 fork。
把 Gecko 搬上 iOS 这件最难的事是 Reynard 做的 —— 引擎集成、app extension
进程模型、JIT 附着、patches 目录里那几百个 Firefox 改动，都来自上游。
我们只在其上加了「可嵌入」这一层（GeckoShell.framework + embed-kit）。

- [minh-ton/reynard-browser](https://github.com/minh-ton/reynard-browser)：本仓库的上游
- [Mozilla Firefox](https://github.com/mozilla-firefox/firefox)：Gecko 引擎本体
- [dsh-ios](https://github.com/twoyears666/dsh-ios)：促使这个仓库诞生的项目 ——
  它的宿主 App 需要一条不依赖 WebKit 的渲染路径

以下为上游 Reynard 原有的致谢，一并保留：

- [LiveContainer](https://github.com/LiveContainer/LiveContainer): app extension handling and NSExtension usage.
- [StikDebug](https://github.com/StephenDev0/StikDebug) and [idevice](https://github.com/jkcoxson/idevice): pairing-based JIT enablement support.
- [TrollStore](https://github.com/opa334/TrollStore): spawning a binary as root and JIT enablement.
- [Amethyst-iOS](https://github.com/AngelAuraMC/Amethyst-iOS), [dolphin-ios](https://github.com/OatmealDome/dolphin-ios), [DukeX](https://github.com/MaftyManicEMU/DukeX), and [MeloNX](https://git.ryujinx.app/projects/MeloNX): Various utility functions, numerous private API usage, and JIT memory handling.
- [WebKit](https://github.com/webkit/webkit): Private API references for deeper iOS integration, such as sandboxing, hardware keyboard support, and lifecycle events.
- [Pre-existing work](https://bugzilla.mozilla.org/show_bug.cgi?id=1882872) on bringing Gecko to iOS using BrowserEngineKit: most of the difficult engine integration. 

## License

This project is licensed under the [GNU General Public License v3.0](https://github.com/minh-ton/reynard-browser/blob/main/LICENSE), except for the `patches` directory containing the modifications to the Firefox Gecko engine and therefore is licensed under the [Mozilla Public License 2.0](https://github.com/minh-ton/reynard-browser/blob/main/LICENSE.firefox).

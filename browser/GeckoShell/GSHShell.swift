//
//  GSHShell.swift
//  gecko-shell 的可嵌入封装层
//
//  用途：把 Gecko（GeckoView.framework + Reynard Helper.appex）以
//  framework 的形式嵌进 dsh 的 deb App，让 dsh 自己就能渲染 Web UI，
//  不需要另外装一个 TrollRock App 再通过 URL scheme 通信。
//
//  对外只暴露两个入口：
//    · gsh_bootstrap(argc, argv)   —— 在 main() 里调一次，初始化 Gecko 主进程
//    · [GSHShell makeViewControllerWithURL:] —— 拿一个全屏 Gecko 视图控制器
//
//  用法（ObjC 侧）：
//      dlopen("@executable_path/Frameworks/GeckoShell.framework/GeckoShell", RTLD_NOW);
//      gsh_bootstrap(argc, argv);                       // dlsym 得到
//      Class c = NSClassFromString(@"GSHShell");
//      UIViewController *vc = [c performSelector:@selector(makeViewControllerWithURL:)
//                                     withObject:urlString];
//
//  ⚠ 日志：本文件在 framework 里，用不了 App 的 DSHAppendLog，
//  所以直接写文件 /var/mobile/Media/deepseek-harness/logs/gecko.log。
//  这个文件是排查渲染问题的唯一窗口 —— 一定要保留。
//

import UIKit
import GeckoView
import Darwin
import ObjectiveC               // objc_setAssociatedObject —— 续命 picker delegate
import PhotosUI                 // PHPickerViewController（相册选择，iOS 14+ 才有）

// MARK: - persona spawn（以 root 身份起子进程）
//
// 这三个函数不在 Swift 的公开 overlay 里，必须用 @_silgen_name 声明。
// POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE 的值是 1（不是 0x40000000）。
@_silgen_name("posix_spawnattr_set_persona_np")
private func gsh_spawnattr_set_persona_np(
    _ attr: UnsafeMutablePointer<posix_spawnattr_t?>,
    _ persona: UInt32, _ flags: UInt32) -> Int32

@_silgen_name("posix_spawnattr_set_persona_uid_np")
private func gsh_spawnattr_set_persona_uid_np(
    _ attr: UnsafeMutablePointer<posix_spawnattr_t?>,
    _ uid: uid_t) -> Int32

@_silgen_name("posix_spawnattr_set_persona_gid_np")
private func gsh_spawnattr_set_persona_gid_np(
    _ attr: UnsafeMutablePointer<posix_spawnattr_t?>,
    _ gid: gid_t) -> Int32

// MARK: - 文件日志

private let kGeckoLogPath = "/var/mobile/Media/deepseek-harness/logs/gecko.log"

private let kGeckoTimeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    return f
}()

func GSHLog(_ fmt: String, _ args: CVarArg...) {
    let msg = String(format: fmt, arguments: args)
    let line = "\(kGeckoTimeFormatter.string(from: Date())) \(msg)\n"
    NSLog("[gecko-shell] %@", msg)
    guard let data = line.data(using: .utf8) else { return }
    let fm = FileManager.default
    if !fm.fileExists(atPath: kGeckoLogPath) {
        try? fm.createDirectory(
            atPath: (kGeckoLogPath as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true)
        try? data.write(to: URL(fileURLWithPath: kGeckoLogPath))
        return
    }
    // 用 iOS 13.0 就有的老 API：seekToEnd()/write(contentsOf:)/close()
    // 都是 13.4+，在 13.0 部署目标下会编译失败。
    if let fh = FileHandle(forWritingAtPath: kGeckoLogPath) {
        fh.seekToEndOfFile()
        fh.write(data)
        fh.closeFile()
    }
}

// MARK: - C 入口（ObjC 用 dlsym 拿，避免链接期依赖）

/// 初始化 Gecko 主进程运行时。
///
/// 必须在 UIApplicationMain 之前、且只调一次。
/// GeckoRuntime.main 会把 argc/argv 传给 Gecko 的启动逻辑。
@_cdecl("gsh_bootstrap")
public func gsh_bootstrap(_ argc: Int32,
                          _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) {
    guard let argv = argv else { return }
    GSHShell.bootstrapOnce(argc: argc, argv: argv)
}

/// 查询 Gecko 版本，便于日志里确认引擎真的加载了。
@_cdecl("gsh_gecko_version")
public func gsh_gecko_version() -> UnsafePointer<CChar>? {
    // 返回静态字符串，调用方不需要释放
    let v = GeckoRuntime.version
    return (strdup(v) as UnsafeMutablePointer<CChar>?).map { UnsafePointer($0) }
}

// MARK: - JIT（引擎子进程必需）

/// Gecko 的渲染跑在子进程（gpu / tab / rdd）里，默认**没有 JIT**，
/// 跑在解释器模式 —— 慢到基本没法用。
///
/// **默认开启**：`gsh_bootstrap` 之后自动接管。
/// 如果宿主自己已经实现了 JIT（比如还没迁移过来的 dsh），
/// 用 gecko-shell 的 `legacy-no-gs-jit` 分支出的 embed-kit，
/// 那个分支不含本段代码。
///
/// `gsh_enable_jit()` 保留为幂等入口，重复调用无副作用。
@_cdecl("gsh_enable_jit")
public func gsh_enable_jit() {
    GSHJIT.enable()
}

private enum GSHJIT {

    private static var enabled = false
    private static let attached = NSMutableSet()

    static func enable() {
        guard !enabled else { return }
        enabled = true
        GSHLog("JIT: 已启用，监听子进程启动")
        NotificationCenter.default.addObserver(
            forName: Notification.Name("GeckoRuntime.ChildProcessDidStart"),
            object: nil,
            queue: nil
        ) { note in
            guard let num = note.userInfo?["pid"] as? NSNumber else {
                GSHLog("JIT: 通知里没有 pid")
                return
            }
            let type = (note.userInfo?["processType"] as? String) ?? "?"
            attach(pid: num.int32Value, type: type)
        }
    }

    private static func attach(pid: Int32, type: String) {
        guard pid > 0 else { return }
        GSHLog("JIT: 子进程 pid=\(pid) type=\(type)")

        // 去重：同一个 pid 只 attach 一次。
        // Gecko 会为 gpu/tab/rdd 各起一个子进程，页面重载还会再起；
        // 同一个 pid 收到多次通知时重复 spawn helper 只会互相干扰。
        objc_sync_enter(attached)
        if attached.contains(NSNumber(value: pid)) {
            objc_sync_exit(attached)
            GSHLog("JIT: pid=\(pid) 已开过，跳过")
            return
        }
        attached.add(NSNumber(value: pid))
        objc_sync_exit(attached)

        // 探活：通知到处理之间子进程可能已经退出
        if kill(pid, 0) != 0 {
            GSHLog("JIT: ✗ pid=\(pid) 已不存在，跳过")
            return
        }

        guard let helper = helperPath() else {
            GSHLog("JIT: ✗ 找不到 jb_ptrace_jit / ts_ptrace_jit —— 无法开 JIT")
            return
        }

        let rc = spawnAsRoot(helper: helper, pid: pid)
        if rc == 0 {
            GSHLog("JIT: ✓ ptrace_jit 已启动 pid=\(pid)")
        } else {
            GSHLog("JIT: ✗ ptrace_jit 失败 rc=\(rc) (\(String(cString: strerror(rc)))) pid=\(pid)")
        }
    }

    private static func helperPath() -> String? {
        let bundle = Bundle.main.bundlePath
        for name in ["jb_ptrace_jit", "ts_ptrace_jit"] {
            let p = (bundle as NSString).appendingPathComponent(name)
            // isExecutableFileAtPath 已废弃，新名字是 isExecutableFile(atPath:)
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    /// 以 root 身份 spawn（persona 覆盖）。
    /// POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE 的值是 1，不是 0x40000000。
    private static func spawnAsRoot(helper: String, pid: Int32) -> Int32 {
        var attr: posix_spawnattr_t?
        guard posix_spawnattr_init(&attr) == 0 else { return -1 }
        defer { posix_spawnattr_destroy(&attr) }

        _ = gsh_spawnattr_set_persona_np(&attr, 99, 1)
        _ = gsh_spawnattr_set_persona_uid_np(&attr, 0)
        _ = gsh_spawnattr_set_persona_gid_np(&attr, 0)

        var argv: [UnsafeMutablePointer<CChar>?] = [
            strdup(helper),
            strdup(String(pid)),
            nil,
        ]
        defer { for a in argv where a != nil { free(a) } }

        var child: pid_t = 0
        let err = posix_spawn(&child, helper, nil, &attr, &argv, nil)
        if err != 0 { return err }

        var status: Int32 = 0
        waitpid(child, &status, 0)
        // ⚠ WIFEXITED / WEXITSTATUS / WIFSIGNALED / WTERMSIG 是 **C 宏**，
        // Swift 导入不了（CI 报 cannot find 'WIFSIGNALED' in scope）。
        // 这里按 Darwin 的 <sys/wait.h> 定义手算位运算。
        //
        //   _WSTATUS(x)  = x & 0x7f
        //   WIFEXITED    = _WSTATUS == 0
        //   WEXITSTATUS  = (x >> 8) & 0xff
        //   WIFSIGNALED  = _WSTATUS != 0 && _WSTATUS != 0x7f
        //   WTERMSIG     = _WSTATUS
        let wstatus = status & 0x7f
        if wstatus == 0 {
            return (status >> 8) & 0xff
        }
        if wstatus != 0x7f {
            return 128 + wstatus
        }
        return 0
    }
}

// MARK: - ObjC 可见的入口类

@objc(GSHShell)
public final class GSHShell: NSObject {

    private static var bootstrapped = false

    /// 只初始化一次。重复调用是安全的。
    @objc public static func bootstrapOnce(argc: Int32,
                                           argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) {
        guard !bootstrapped else {
            GSHLog("bootstrapOnce 重复调用，忽略")
            return
        }
        bootstrapped = true

        // Gecko 需要可写的 profile 目录（localStorage / IndexedDB /
        // cookies / 缓存全在里面）。Reynard 的 main.swift 里设了这两个，
        // 我们一开始漏了 —— 结果是前端卡在初始化、插件加载不出来。
        setupProfileDirectory()

        GSHLog("GeckoRuntime.main 开始，版本 %@", GeckoRuntime.version)
        // JIT 默认开启：引擎子进程没有 JIT 会慢到不可用。
        // 必须先于 main 注册监听，否则会漏掉第一批子进程通知。
        GSHJIT.enable()
        GeckoRuntime.main(argc: argc, argv: argv)
        GSHLog("⚠ GeckoRuntime.main 返回了（正常情况下不该返回）")
    }

    /// 设置 Gecko 的 profile 目录（MOZ_APP_DATA / MOZ_LOCAL_APP_DATA）。
    ///
    /// 优先用宿主约定的数据目录；拿不到就退到 Caches。
    /// 目录必须存在且可写，否则 Gecko 的存储子系统会静默失败。
    private static func setupProfileDirectory() {
        let fm = FileManager.default
        var base: String?

        // 宿主约定（dsh 用这个）
        let hostData = "/var/mobile/Media/deepseek-harness"
        if fm.fileExists(atPath: hostData) {
            base = (hostData as NSString).appendingPathComponent("gecko-profile")
        } else if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            base = caches.appendingPathComponent("gecko-profile", isDirectory: true).path
        }

        guard let dir = base else {
            GSHLog("⚠ 找不到可写的 profile 目录，Gecko 存储可能不可用")
            return
        }
        do {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        } catch {
            GSHLog("⚠ 创建 profile 目录失败: \(error.localizedDescription)")
            return
        }
        guard fm.isWritableFile(atPath: dir) else {
            GSHLog("⚠ profile 目录不可写: \(dir)")
            return
        }
        setenv("MOZ_APP_DATA", dir, 1)
        setenv("MOZ_LOCAL_APP_DATA", dir, 1)
        GSHLog("profile 目录: \(dir)")
    }

    /// 创建一个全屏的 Gecko 视图控制器。
    @objc(makeViewControllerWithURL:)
    public static func makeViewController(url: String) -> UIViewController {
        GSHLog("makeViewControllerWithURL: %@", url)
        return GSHShellViewController(urlString: url)
    }
}

// MARK: - 全屏 Gecko 视图控制器

final class GSHShellViewController: UIViewController, NavigationDelegate {

    private let urlString: String
    private var session: GeckoSession?
    private var didLoad = false
    private var loadAttempts = 0
    private let maxLoadAttempts = 3
    /// 每次成功加载就 +1；挂起的重试用它判断是否已经过时。
    private var loadGeneration = 0

    init(urlString: String) {
        self.urlString = urlString
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        GSHLog("viewDidLoad 开始（此时还没有窗口，不能建 GeckoView）")
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard let win = view.window else {
            GSHLog("✗ viewDidAppear 时还没有 window，稍后重试")
            return
        }
        let sc = win.screen.scale
        GSHLog("viewDidAppear: bounds=\(view.bounds) scale=\(sc)")

        if session == nil {
            // 等到视图真正上屏、尺寸确定后再建 session ——
            // 在 viewDidLoad 里建的话 engineView 尺寸是 0，
            // Gecko 会按一个很小的表面渲染再被拉伸，看起来就糊。
            let s = GeckoSession()
            GSHLog("GeckoSession 已创建，准备 open()")
            s.open()
            GSHLog("open() 完成，isOpen=\(s.isOpen() ? "是" : "否")")
            s.setActive(true)
            s.setFocused(true)
            s.progressDelegate = self
            s.contentDelegate = self
            s.promptDelegate = self
            // 用来拦截 dshbg:// —— 网页把自己的实际背景色报上来的通道
            s.navigationDelegate = self
            session = s

            guard let engineView = s.engineView else {
                GSHLog("✗✗ engineView 为空 —— 无法挂载渲染视图")
                return
            }
            // 按屏幕真实像素渲染，否则会被系统拉伸导致发虚
            engineView.contentScaleFactor = sc
            engineView.layer.contentsScale = sc
            engineView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(engineView)
            NSLayoutConstraint.activate([
                engineView.topAnchor.constraint(equalTo: view.topAnchor),
                engineView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                engineView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                engineView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
            GSHLog("engineView 已挂上，frame=\(engineView.frame) scale=\(engineView.contentScaleFactor)")
        }

        session?.setActive(true)
        session?.setFocused(true)

        guard !didLoad else { return }
        didLoad = true
        GSHLog("调用 load(\(urlString))")
        session?.load(urlString)
        GSHLog("load 已发出")
    }

    /// 台前调度 / 分屏 / 旋转时窗口尺寸会变，这里保持渲染精度跟着走。
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let ev = session?.engineView else { return }
        let sc = view.window?.screen.scale ?? UIScreen.main.scale
        if ev.contentScaleFactor != sc {
            ev.contentScaleFactor = sc
            ev.layer.contentsScale = sc
            GSHLog("尺寸变化 → 更新 scale=\(sc)")
        }
        GSHLog("layout: view=\(view.bounds) engine=\(ev.frame)")
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        session?.setActive(false)
        session?.setFocused(false)
    }

    // 状态栏要保留 —— 用户需要看到时间和电量。
    // 之前返回 true 把状态栏藏了，全屏下完全看不到系统信息。
    override var prefersStatusBarHidden: Bool { false }
    // 背景是深色，状态栏用浅色文字
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    // 底部系统手势区仍让给内容，避免误触
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .bottom }
}

// MARK: - 渲染进度 / 内容回调
//
// 这些是判断「页面到底有没有画出来」的唯一依据：
//   onPageStart   → 开始加载
//   onPageStop    → 加载结束（success 区分成败）
//   onFirstComposite / onFirstContentfulPaint → **真的画出来了**
//   onCrash / onKill → 渲染进程挂了

extension GSHShellViewController: ProgressDelegate {

    func onPageStart(session: GeckoSession, url: String) {
        GSHLog("onPageStart: %@", url)
    }

    func onProgressChange(session: GeckoSession, progress: Int) {
        // 进度变化很频繁，只记整十
        if progress % 25 == 0 {
            GSHLog("onProgress: %d%%", progress)
        }
    }

    func onPageStop(session: GeckoSession, success: Bool) {
        GSHLog("onPageStop: success=%@", success ? "是" : "否")
        if success {
            loadAttempts = 0
            loadGeneration += 1     // 让所有挂起的重试作废
            return
        }

        // 第一次 load 经常失败：Gecko 的 tab 子进程还没起来、
        // 或者会话刚 open 完还没就绪（日志里能看到先加载 about:blank）。
        // 不主动重试的话要等 Gecko 自己重试 —— 实测白等 25 秒。
        guard loadAttempts < maxLoadAttempts else {
            GSHLog("✗ 已重试 %d 次仍失败 —— 检查 URL / token / 内核", loadAttempts)
            return
        }
        loadAttempts += 1
        let delay = Double(loadAttempts) * 2.0
        let gen = loadGeneration
        GSHLog("→ %.0f 秒后重试加载（第 %d 次）", delay, loadAttempts)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, let s = self.session else { return }
            // 这期间页面已经自己加载成功了 —— 不要再刷一次
            guard gen == self.loadGeneration else {
                GSHLog("→ 页面已加载成功，取消这次重试")
                return
            }
            GSHLog("→ 重试 load")
            s.load(self.urlString)
        }
    }

    func onSessionStateChange(session: GeckoSession, sessionState: GeckoSessionState) {
        GSHLog("onSessionStateChange")
    }
}

extension GSHShellViewController: ContentDelegate {

    func onFirstComposite(session: GeckoSession) {
        GSHLog("✓✓ onFirstComposite —— 第一帧已经合成（画面应该出来了）")
    }

    func onFirstContentfulPaint(session: GeckoSession) {
        GSHLog("✓✓ onFirstContentfulPaint —— 首屏内容已绘制")
    }

    func onPaintStatusReset(session: GeckoSession) {
        GSHLog("onPaintStatusReset")
    }

    func onTitleChange(session: GeckoSession, title: String) {
        GSHLog("onTitleChange: %@", title)
    }

    func onPageBackgroundColorChange(session: GeckoSession, color: UIColor) {
        // 把网页的实际背景色存进共享 UserDefaults，宿主 App 读它去填
        // 键盘弹起后露出来的那块区域。
        //
        // 为什么用 UserDefaults 而不是静态变量：主程序和 appex 是两个
        // 进程，静态变量跨不过去；UserDefaults 在同一个 App 容器里共享。
        //
        // ⚠ 不要用 JS 探测 + 自定义 URL scheme 那条路 —— Gecko 本来就
        // 会算好背景色通过这个回调送上来，自己再探一遍既多余又不可靠
        // （iframe 导航不一定触发子框架回调）。
        let hex = Self.hexString(from: color, traits: view.traitCollection)
        guard let hex else { return }
        let d = UserDefaults.standard
        if d.string(forKey: GSHPageBackground.defaultsKey) != hex {
            d.set(hex, forKey: GSHPageBackground.defaultsKey)
            GSHLog("页面背景色 → #%@", hex)
        }
    }

    /// UIColor → 6 位 hex（不含 #）。
    ///
    /// 动态色（深色/浅色两套）要先用当前 trait 解析，否则拿到的是
    /// 未解析的占位值。
    private static func hexString(from color: UIColor,
                                  traits: UITraitCollection) -> String? {
        let resolved = color.resolvedColor(with: traits)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard resolved.getRed(&r, green: &g, blue: &b, alpha: &a) else {
            return nil
        }
        // 太透明说明这块是透出原生背景的，不算
        if a < 0.06 { return nil }
        func c(_ v: CGFloat) -> Int { max(0, min(255, Int((v * 255).rounded()))) }
        return String(format: "%02x%02x%02x", c(r), c(g), c(b))
    }

    func onCrash(session: GeckoSession) {
        GSHLog("✗✗ onCrash —— 渲染进程崩溃")
    }

    func onKill(session: GeckoSession) {
        GSHLog("✗✗ onKill —— 渲染进程被杀")
    }

    func onFullScreen(session: GeckoSession, fullScreen: Bool) {
        GSHLog("onFullScreen: %@", fullScreen ? "是" : "否")
    }
}


// MARK: - 工作区目录选择
//
// 前端的 __DSH_DIRECTORY_PICKER__ 用 window.prompt() 要一个路径。
// GeckoView 会把 prompt 路由到 PromptDelegate，我们就在这里
// 弹原生选择器，而不是让用户对着一个输入框敲路径。

extension GSHShellViewController: PromptDelegate {

    @MainActor
    func onPrompt(session: GeckoSession, request: PromptRequest) async -> PromptResponse? {
        // 网页里的 <input type="file"> —— 前端「+」菜单的选文件就是走这里。
        // 不处理的话点击完全没反应（之前就是这样）。
        if case let .file(fileReq) = request {
            return await GSHFilePicker.present(from: self, request: fileReq)
        }

        guard let text = request as? TextPromptRequest else {
            return nil   // 其它类型交给默认处理
        }
        GSHLog("onPrompt: title=%@ msg=%@ value=%@", text.title, text.message, text.value)

        // 只接管工作区路径这一种。判据用前端 shim 里写死的提示文字。
        let isWorkspace = text.message.contains("工作区")
            || text.message.lowercased().contains("workspace")
        guard isWorkspace else { return nil }

        guard let picked = await GSHWorkspacePicker.present(from: self,
                                                             defaultPath: text.value) else {
            GSHLog("工作区选择：取消")
            return PromptResponse.text("")   // 空字符串 = 用户取消
        }
        GSHLog("工作区选择：%@", picked)
        return PromptResponse.text(picked)
    }
}

@MainActor
enum GSHWorkspacePicker {

    /// 返回用户选的目录绝对路径；取消返回 nil。
    static func present(from vc: UIViewController,
                        defaultPath: String) async -> String? {
        let choice = await askLocation(from: vc)
        switch choice {
        case .cancel:
            return nil
        case .builtin:
            return await createBuiltin(from: vc, defaultPath: defaultPath)
        case .external:
            // 外置目录（系统文件选择器）留到后面做。
            // 这里先明确告诉用户，而不是静默失败。
            await alert(from: vc, title: "暂不支持",
                        message: "外置目录还在开发中，请先用内置目录。")
            return nil
        }
    }

    private enum Location { case builtin, external, cancel }

    private static func askLocation(from vc: UIViewController) async -> Location {
        await withCheckedContinuation { cont in
            let sheet = UIAlertController(
                title: "选择工作区位置",
                message: "内置目录放在 Media 里，随 App 数据一起管理。",
                preferredStyle: .actionSheet)
            sheet.addAction(UIAlertAction(title: "内置目录（Media）", style: .default) { _ in
                cont.resume(returning: .builtin)
            })
            sheet.addAction(UIAlertAction(title: "外置目录（文件选择器）", style: .default) { _ in
                cont.resume(returning: .external)
            })
            sheet.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
                cont.resume(returning: .cancel)
            })
            // iPad 上 actionSheet 必须给 popover 锚点，否则会崩
            if let pop = sheet.popoverPresentationController {
                pop.sourceView = vc.view
                pop.sourceRect = CGRect(x: vc.view.bounds.midX,
                                        y: vc.view.bounds.midY,
                                        width: 0, height: 0)
                pop.permittedArrowDirections = []
            }
            vc.present(sheet, animated: true)
        }
    }

    /// 在 <dataRoot>/workspaces/<名字> 建目录并返回路径。
    private static func createBuiltin(from vc: UIViewController,
                                      defaultPath: String) async -> String? {
        let root = "/var/mobile/Media/deepseek-harness/workspaces"
        let base = (defaultPath as NSString).deletingLastPathComponent
        let hint = base.hasSuffix("workspaces") ? base : root

        let name = await askName(from: vc)
        guard let raw = name else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 把路径分隔符和 .. 换掉，避免名字里带出目录跳转。
        // 不用正则 —— Swift 的 Unicode 转义和 ICU 语法不一致，容易踩坑；
        // 简单替换同样安全，而且不影响中文/空格。
        var safe = trimmed
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "..", with: "_")
        while safe.hasPrefix(".") { safe = "_" + safe.dropFirst() }
        if safe.isEmpty { safe = "workspace" }

        let full = (hint as NSString).appendingPathComponent(safe)

        do {
            try FileManager.default.createDirectory(atPath: full,
                                                    withIntermediateDirectories: true)
            GSHLog("已创建工作区目录: %@", full)
            return full
        } catch {
            GSHLog("创建工作区目录失败: %@", error.localizedDescription)
            await alert(from: vc, title: "创建失败",
                        message: error.localizedDescription)
            return nil
        }
    }

    private static func askName(from vc: UIViewController) async -> String? {
        await withCheckedContinuation { cont in
            let box = UIAlertController(title: "新建工作区",
                                        message: "给它起个名字",
                                        preferredStyle: .alert)
            box.addTextField { tf in
                tf.placeholder = "例如 my-project"
                tf.autocapitalizationType = .none
                tf.autocorrectionType = .no
            }
            box.addAction(UIAlertAction(title: "创建", style: .default) { _ in
                cont.resume(returning: box.textFields?.first?.text)
            })
            box.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
                cont.resume(returning: nil)
            })
            vc.present(box, animated: true)
        }
    }

    private static func alert(from vc: UIViewController,
                              title: String, message: String) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let a = UIAlertController(title: title, message: message,
                                      preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "好", style: .default) { _ in
                cont.resume()
            })
            vc.present(a, animated: true)
        }
    }
}

// MARK: - 页面背景色上报

extension GSHShellViewController {

    /// 拦截页面背景色上报（`dshbg://<hex>`）。
    ///
    /// 为什么需要这条通道：iOS 键盘弹起时，宿主 App 自己的视图会在下方
    /// 露出来一块，用的宿主背景色。网页若是白底，露出来的黑边就很突兀。
    /// 原生拿不到网页背景色（Gecko 没暴露 evaluateJS），所以让网页主动报：
    /// 注入的 JS 给隐藏 iframe 设这个 src，这里拦下并拒绝导航，
    /// 同时把颜色写进共享 UserDefaults（主程序和 appex 是两个进程，
    /// 静态变量跨不过去；UserDefaults 在同一个 App 容器里是共享的）。
    func onSubframeLoadRequest(session: GeckoSession,
                               request: LoadRequest) async -> AllowOrDeny {
        let uri = request.uri
        guard uri.hasPrefix("dshbg://") else { return .allow }
        let hex = String(uri.dropFirst("dshbg://".count))
        // 只接受 6 位十六进制，避免脏数据被当颜色用
        if hex.count == 6, hex.allSatisfy({ $0.isHexDigit }) {
            let d = UserDefaults.standard
            if d.string(forKey: "dsh.page.background") != hex {
                d.set(hex, forKey: "dsh.page.background")
                GSHLog("页面背景色 %@", hex)
            }
        }
        return .deny
    }
}

// MARK: - 网页文件选择器

/// 接管网页的 `<input type="file">`。
///
/// 为什么需要：GeckoView 的文件选择走 PromptDelegate 的 `.file` 事件，
/// 宿主不实现就**什么都不会发生** —— 用户点「+」→ 选文件，界面毫无反应。
///
/// 三条关键设计：
///
/// 1. **先问来源**：弹「照片 / 文件 / 取消」。
///    网页的 file input 只能弹文件选择器，但用户想要相册，所以这里
///    自己加一层选择。选相册走 PHPicker，选文件走 UIDocumentPicker。
///
/// 2. **复制到我们自己的目录**再交给 Gecko。
///    系统选择器给的是**安全作用域 URL**，要
///    `startAccessingSecurityScopedResource()` 才能读；而 Gecko 的引擎
///    进程是另一个进程，拿不到这个授权 → 上传会静默失败（表现就是
///    「选了也没用」）。所以统一复制到
///    /var/mobile/Media/deepseek-harness/cache/tmp/，给普通路径。
///
/// 3. **delegate 必须续命**：UIDocumentPickerViewController.delegate 和
///    PHPickerViewController.delegate 都是 **weak**，用局部变量会在函数
///    返回时释放 → 回调永远不触发。用 objc_setAssociatedObject 挂在
///    picker 上，随 picker 一起活到 dismiss。
@MainActor
enum GSHFilePicker {

    /// 上传暂存目录。Gecko 引擎进程能直接读这里。
    static let uploadDir = "/var/mobile/Media/deepseek-harness/cache/tmp"

    static func present(from vc: UIViewController,
                        request: FilePickerPromptRequest) async -> PromptResponse? {
        let multiple = isMultiple(request.mode)

        let choice = await askSource(from: vc, multiple: multiple)
        var urls: [URL] = []
        switch choice {
        case .photos:
            urls = await pickPhotos(from: vc, multiple: multiple)
        case .files:
            urls = await pickFiles(from: vc, request: request, multiple: multiple)
        case .cancel:
            break
        }

        // 复制到自己的目录 → 普通路径，跨进程可读
        let copied = urls.compactMap { copyIntoUploadDir($0) }
        let files = copied.map { $0.absoluteString }
        GSHLog("文件选择：%d 个 → %@", files.count, files.joined(separator: ", "))
        return PromptResponse.files(["files": files])
    }

    // MARK: 来源选择

    private enum Source { case photos, files, cancel }

    private static func askSource(from vc: UIViewController,
                                  multiple: Bool) async -> Source {
        await withCheckedContinuation { cont in
            let sheet = UIAlertController(title: "选择来源", message: nil,
                                          preferredStyle: .actionSheet)
            sheet.addAction(UIAlertAction(title: "照片", style: .default) { _ in
                cont.resume(returning: .photos)
            })
            sheet.addAction(UIAlertAction(title: "文件", style: .default) { _ in
                cont.resume(returning: .files)
            })
            sheet.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
                cont.resume(returning: .cancel)
            })
            // iPad 上 actionSheet 必须给 popover 锚点，否则会崩
            if let pop = sheet.popoverPresentationController {
                pop.sourceView = vc.view
                pop.sourceRect = CGRect(x: vc.view.bounds.midX,
                                        y: vc.view.bounds.midY,
                                        width: 0, height: 0)
                pop.permittedArrowDirections = []
            }
            vc.present(sheet, animated: true)
        }
    }

    // MARK: 相册

    private static func pickPhotos(from vc: UIViewController,
                                   multiple: Bool) async -> [URL] {
        guard #available(iOS 14.0, *) else {
            // iOS 13 没有 PHPicker，退到文件选择器（相册里的图也能通过
            // 「浏览」访问到一部分）
            return await pickFilesRaw(from: vc, utis: ["public.image"],
                                      multiple: multiple)
        }
        return await withCheckedContinuation { cont in
            var config = PHPickerConfiguration()
            config.filter = .images
            config.selectionLimit = multiple ? 0 : 1   // 0 = 不限
            let picker = PHPickerViewController(configuration: config)

            let delegate = PhotoDelegate { results in
                // PHPicker 给的是 itemProvider，不是 URL —— 要把 Data 落盘
                Task { @MainActor in
                    var out: [URL] = []
                    for r in results {
                        if let u = await loadImage(from: r) { out.append(u) }
                    }
                    cont.resume(returning: out)
                }
            }
            picker.delegate = delegate
            objc_setAssociatedObject(picker, &gFilePickerKey, delegate,
                                     .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            vc.present(picker, animated: true)
        }
    }

    /// 从 PHPickerResult 读出图片并写到上传目录。
    private static func loadImage(from result: Any) async -> URL? {
        guard #available(iOS 14.0, *),
              let r = result as? PHPickerResult else { return nil }
        let provider = r.itemProvider
        guard provider.hasItemConformingToTypeIdentifier("public.image") else {
            return nil
        }
        return await withCheckedContinuation { cont in
            provider.loadFileRepresentation(forTypeIdentifier: "public.image") {
                url, _ in
                guard let url else { cont.resume(returning: nil); return }
                // 这个临时文件在回调返回后就会被删，必须立刻复制
                let dest = makeDestURL(ext: url.pathExtension)
                try? FileManager.default.copyItem(at: url, to: dest)
                cont.resume(returning: FileManager.default.fileExists(atPath: dest.path) ? dest : nil)
            }
        }
    }

    // MARK: 文件

    private static func pickFiles(from vc: UIViewController,
                                  request: FilePickerPromptRequest,
                                  multiple: Bool) async -> [URL] {
        let utis = request.mimeTypes.isEmpty
            ? ["public.item"]
            : request.mimeTypes.map(utiFor)
        return await pickFilesRaw(from: vc, utis: utis, multiple: multiple)
    }

    /// 造选择器。
    ///
    /// ⚠ 这个 framework 的部署目标是 **iOS 13.0**，而 `UTType` /
    /// `init(forOpeningContentTypes:asCopy:)` 是 **iOS 14+** 的 API ——
    /// 直接用会编译失败。所以统一用 `init(documentTypes:in:)`：
    /// iOS 11 起就有，一路到 17 都能用（14 起标 deprecated，只是警告）。
    ///
    /// `in: .open` 给的是安全作用域 URL（我们在外面复制），
    /// 不用 `.import` —— 因为 no-container 环境下 import 的落点不可控。
    private static func pickFilesRaw(from vc: UIViewController,
                                     utis: [String],
                                     multiple: Bool) async -> [URL] {
        let picker = UIDocumentPickerViewController(documentTypes: utis,
                                                    in: .open)
        picker.allowsMultipleSelection = multiple

        return await withCheckedContinuation { cont in
            let delegate = FileDelegate { urls in
                cont.resume(returning: urls)
            }
            picker.delegate = delegate
            objc_setAssociatedObject(picker, &gFilePickerKey, delegate,
                                     .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            vc.present(picker, animated: true)
        }
    }

    // MARK: 工具

    /// mode 的取值可能是 "single"/"multiple"/"folder"，也可能是个数字。
    /// 宽松判断，避免因为取值不同导致多选失效。
    private static func isMultiple(_ mode: String) -> Bool {
        let m = mode.lowercased()
        if m.contains("multi") { return true }
        if m.contains("folder") { return true }
        if let n = Int(m), n > 1 { return true }
        return false
    }

    /// 粗略的 MIME → UTI 映射。只覆盖常见几类，其余一律 public.item
    /// （iOS 会按实际文件类型再过滤，放宽不会选错文件）。
    private static func utiFor(_ mime: String) -> String {
        let m = mime.lowercased()
        if m == "application/pdf" { return "com.adobe.pdf" }
        if m.hasPrefix("image/") { return "public.image" }
        if m.hasPrefix("video/") { return "public.movie" }
        if m.hasPrefix("audio/") { return "public.audio" }
        if m.hasPrefix("text/") { return "public.text" }
        if m.hasPrefix("application/") { return "public.data" }
        return "public.item"
    }

    private static func makeDestURL(ext: String) -> URL {
        let dir = URL(fileURLWithPath: uploadDir, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir,
                                                 withIntermediateDirectories: true)
        let name = "upload-\(UUID().uuidString).\(ext.isEmpty ? "dat" : ext)"
        return dir.appendingPathComponent(name)
    }

    /// 把选中的文件复制进上传目录，返回新 URL。
    /// 安全作用域 URL 必须先 startAccessing，否则读不到。
    private static func copyIntoUploadDir(_ url: URL) -> URL? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let dest = makeDestURL(ext: url.pathExtension)
        do {
            try FileManager.default.copyItem(at: url, to: dest)
            return dest
        } catch {
            GSHLog("复制文件失败 %@: %@", url.lastPathComponent,
                   error.localizedDescription)
            return nil
        }
    }
}

/// UIDocumentPickerDelegate 的接收者。
///
/// 单独放在文件作用域、**不**标 @MainActor：
/// UIDocumentPickerDelegate 的方法签名没有 MainActor 标注，如果嵌在
/// @MainActor 的 enum 里会继承隔离属性，导致协议一致性检查失败。
private final class FileDelegate: NSObject, UIDocumentPickerDelegate {
    private let done: ([URL]) -> Void
    private var finished = false

    init(done: @escaping ([URL]) -> Void) { self.done = done }

    private func finish(_ urls: [URL]) {
        guard !finished else { return }     // 取消和选中可能都触发，只认第一次
        finished = true
        done(urls)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController,
                        didPickDocumentsAt urls: [URL]) { finish(urls) }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finish([])
    }
}

/// PHPickerViewControllerDelegate 的接收者。
///
/// 整个类标 @available(iOS 14.0, *)：它遵循的
/// PHPickerViewControllerDelegate 协议本身就是 iOS 14+ 的，
/// 不标的话在 13.0 的部署目标下会编译失败。
@available(iOS 14.0, *)
private final class PhotoDelegate: NSObject, PHPickerViewControllerDelegate {
    private let done: ([Any]) -> Void
    private var finished = false

    init(done: @escaping ([Any]) -> Void) { self.done = done }

    func picker(_ picker: PHPickerViewController,
                didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard !finished else { return }
        finished = true
        done(results)
    }
}

/// 关联对象的键。必须放在文件作用域（不能放 enum 里）——
/// `&x` 要的是稳定的全局地址。
private var gFilePickerKey: UInt8 = 0

/// 页面背景色在 UserDefaults 里的键。宿主 App（dsh）读同一个键。
public enum GSHPageBackground {
    public static let defaultsKey = "dsh.page.background"
}

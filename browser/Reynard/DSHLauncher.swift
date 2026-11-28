//
//  DSHLauncher.swift
//  dsh-gecko —— 把 Reynard 改造成 dsh 的 Electron 式外壳
//
//  职责：
//    1. 从 App bundle 里 posix_spawn node，起 dsh 内核
//       （这台设备 launchd 不 spawn，内核只能由 App 起）
//    2. 探测 127.0.0.1:3080 就绪
//    3. 就绪后通知 SceneDelegate 加载 dsh Web UI
//
//  内核参数与 dsh-ios 的 DSHApp.m 完全一致（nowasm 档，实测能跑）。
//

import Foundation

#if canImport(Glibc)
import Glibc
#endif

// C 的 environ（posix_spawn 需要传完整环境）
#if canImport(Darwin)
import Darwin
#endif

// 注意：Darwin/Glibc 已声明 environ，直接用即可，不要重复 @_silgen_name。

@objc(DSHLauncher)
class DSHLauncher: NSObject {

    static let shared = DSHLauncher()

    // MARK: - 常量（与 dsh-ios 保持一致）

    private let installDir = "/var/jb/usr/lib/dsh"
    private let dataRoot = "/var/mobile/Media/deepseek-harness"
    private let port = "3080"
    // 固定 token —— 与 patch-ios.js / Web Clip 里的一致
    private let webToken = "dshios-fixed-token-8f3a2c"

    var webURL: URL {
        URL(string: "http://127.0.0.1:\(port)/?token=\(webToken)")!
    }

    // MARK: - 日志（写进 data root，便于 Filza 查看）

    private func log(_ msg: String) {
        let line = "\(Date()) [gecko-shell] \(msg)\n"
        let path = "\(dataRoot)/logs/gecko-shell.log"
        let fm = FileManager.default
        try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                withIntermediateDirectories: true)
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile()
        } else {
            try? line.write(toFile: path, atomically: false, encoding: .utf8)
        }
        NSLog("%@", line)
    }

    // MARK: - 版本校验：跑着的内核是不是当前装的这一版

    private func installedVersion() -> String? {
        let p = "\(installDir)/VERSION"
        guard let s = try? String(contentsOfFile: p, encoding: .utf8) else { return nil }
        let v = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    private func recordedVersion() -> String? {
        let p = "\(dataRoot)/config/kernel.pid"
        guard let s = try? String(contentsOfFile: p, encoding: .utf8) else { return nil }
        let lines = s.components(separatedBy: "\n")
        guard lines.count >= 2 else { return nil }
        let v = lines[1].trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    private func kernelAlive() -> Bool {
        let p = "\(dataRoot)/config/kernel.pid"
        guard let s = try? String(contentsOfFile: p, encoding: .utf8),
              let pid = Int32(s.components(separatedBy: "\n")[0].trimmingCharacters(in: .whitespacesAndNewlines))
        else { return false }
        return kill(pid, 0) == 0
    }

    // MARK: - 起内核

    func ensureKernel() {
        log("ensureKernel 开始")
        if kernelAlive() {
            let rv = recordedVersion()
            let iv = installedVersion()
            if let rv = rv, let iv = iv, rv == iv {
                log("内核已在运行且版本一致（\(rv)），复用")
                return
            }
            log("内核版本不符（跑 \(rv ?? "?") / 装 \(iv ?? "?")），停掉重开")
            killAllKernels()
        }

        guard let node = nodePath() else {
            log("找不到 node")
            return
        }

        let binJS = "\(installDir)/node_modules/@deepseek-ai/dsh/lib/bin.js"
        let shim = "\(installDir)/fetch-shim.cjs"
        let img = "\(installDir)/ios-image-shim.mjs"

        var args: [String] = ["--jitless", "--require", shim]
        if FileManager.default.fileExists(atPath: img) {
            args += ["--import", img]
        }
        args += ["--expose-internals", binJS, "web", "--no-open", "--port", port]

        let logPath = "\(dataRoot)/logs/app-spawn.log"
        let pid = spawnDetached(node, args: args, logPath: logPath, env: kernelEnv())
        if pid > 0 {
            log("内核启动 pid=\(pid)")
            writePidfile(pid: pid, version: installedVersion())
        } else {
            log("内核启动失败（posix_spawn rc≠0）")
        }
    }

    private func nodePath() -> String? {
        let inBundle = Bundle.main.bundlePath + "/runtime/node"
        if FileManager.default.fileExists(atPath: inBundle) { return inBundle }
        let legacy = "\(installDir)/bin/node"
        if FileManager.default.fileExists(atPath: legacy) { return legacy }
        return nil
    }

    private func kernelEnv() -> [String: String] {
        let cache = "\(dataRoot)/cache"
        return [
            "HOME": "/var/mobile",
            "PATH": "/var/jb/usr/bin:/var/jb/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "NODE_PATH": "\(installDir)/node_modules",
            "DSH_NODE": nodePath() ?? "\(installDir)/bin/node",
            "DSH_ROOT": dataRoot,
            "DSH_HOME": "\(dataRoot)/data",
            "DSH_CONFIG_DIR": "\(dataRoot)/config",
            "DSH_WORKSPACES_DIR": "\(dataRoot)/workspaces",
            "DSH_LOG_DIR": "\(dataRoot)/logs",
            "DSH_CACHE_DIR": cache,
            "DSH_WEB_TOKEN": webToken,
            "PIDFILE": "\(dataRoot)/config/kernel.pid",
            "PNPM_HOME": "\(cache)/pnpm",
            "XDG_DATA_HOME": "\(cache)/pnpm-data",
            "XDG_CACHE_HOME": "\(cache)/pnpm-cache",
            "npm_config_cache": "\(cache)/npm-cache",
            "npm_config_store_dir": "\(cache)/pnpm/store",
            "TMPDIR": "\(cache)/tmp",
            "LANG": "en_US.UTF-8",
        ]
    }

    private func writePidfile(pid: Int32, version: String?) {
        let p = "\(dataRoot)/config/kernel.pid"
        try? FileManager.default.createDirectory(
            atPath: (p as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true)
        try? "\(pid)\n\(version ?? "")\n".write(toFile: p, atomically: false, encoding: .utf8)
    }

    // MARK: - posix_spawn（GCD 一样用 C API）

    private func spawnDetached(_ path: String, args: [String], logPath: String, env: [String: String]) -> Int32 {
        var pid: pid_t = 0
        var argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        argv.append(nil)

        var envp: [UnsafeMutablePointer<CChar>?] = []
        // Darwin 的 environ 是非 Optional 的 UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
        var i = 0
        while let e = environ[i] { envp.append(strdup(e)); i += 1 }
        for (k, v) in env { envp.append(strdup("\(k)=\(v)")) }
        envp.append(nil)

        // iOS SDK: posix_spawn_file_actions_t = void* → Swift Optional raw pointer
        // init(&x) 会给 x 写入句柄，所以初始化为 nil 即可
        var fileActions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&fileActions)
        let logC = logPath.withCString { strdup($0) }
        posix_spawn_file_actions_addopen(&fileActions, 1, logC!, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        posix_spawn_file_actions_adddup2(&fileActions, 1, 2)

        var attr: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attr)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))

        let rc = path.withCString { p in
            posix_spawn(&pid, p, &fileActions, &attr, &argv, &envp)
        }
        posix_spawnattr_destroy(&attr)
        posix_spawn_file_actions_destroy(&fileActions)
        if rc != 0 {
            let errDesc = strerror(rc).map { String(cString: $0) } ?? "unknown"
            log("posix_spawn rc=\(rc) \(errDesc)")
        }
        return rc == 0 ? pid : -1
    }

    private func killAllKernels() {
        // 只按路径匹配，不碰用户其它 node 进程
        let task = Process()
        task.launchPath = "/usr/bin/pkill"
        task.arguments = ["-f", "\(installDir)/node_modules/@deepseek-ai/dsh/lib/bin.js"]
        try? task.run()
        task.waitUntilExit()
        usleep(600_000)
    }

    // MARK: - 探测端口

    func waitForKernel(timeout: TimeInterval = 60, completion: @escaping (Bool) -> Void) {
        let deadline = Date().addingTimeInterval(timeout)
        func probe() {
            let ok = self.probeOnce()
            if ok { self.log("内核就绪"); completion(true); return }
            if Date() > deadline { self.log("内核探测超时"); completion(false); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { probe() }
        }
        probe()
    }

    private func probeOnce() -> Bool {
        var req = URLRequest(url: webURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        req.httpMethod = "GET"
        let sem = DispatchSemaphore(value: 0)
        var code = -1
        URLSession.shared.dataTask(with: req) { _, resp, _ in
            code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 3)
        return (200..<400).contains(code)
    }
}

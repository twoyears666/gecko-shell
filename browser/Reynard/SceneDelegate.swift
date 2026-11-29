//
//  SceneDelegate.swift
//  Reynard
//
//  Created by Minh Ton on 1/2/26.
//

import UIKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = (scene as? UIWindowScene) else { return }
        
        // gecko-shell: 开启 Electron 式外壳模式（隐藏全部浏览器 chrome）。
        // 必须在创建 VC 之前设 —— viewDidLoad 里的布局会读这个标志。
        BrowserViewController.electronMode = true

        let browserViewController = BrowserViewController()
        browserViewController.sessionManager.setApplicationForeground(scene.activationState != .background)
        
        let window = UIWindow(windowScene: windowScene)
        window.overrideUserInterfaceStyle = AppAppearanceController.userInterfaceStyle(for: Prefs.AppearanceSettings.appAppearance)
        window.rootViewController = browserViewController
        window.makeKeyAndVisible()
        self.window = window

        FxAReceiveTab.shared.onTabsReceived = { [weak self] tabs in
            self?.presentReceivedTabs(tabs)
        }

        handleIncomingURLContexts(connectionOptions.urlContexts)

        // gecko-shell: 纯渲染框架 —— 不编译 dsh、不起内核。
        // 内核由 dsh 主包负责起；本 App 只负责用 Gecko 渲染传入的 URL。
        // 没有外部 URL 且配置了默认 URL 时，加载默认页面（也是全屏）。
        if connectionOptions.urlContexts.isEmpty {
            self.loadDefaultIfConfigured(browserViewController)
        }
    }

    // MARK: - gecko-shell 框架入口

    /// 默认 URL：从 App 的 Info.plist 读 GSHDefaultURL。
    /// dsh 主包可通过 URL scheme 覆盖；这里只是「没有入参时」的兜底。
    private func loadDefaultIfConfigured(_ bvc: BrowserViewController) {
        guard let s = Bundle.main.object(forInfoDictionaryKey: "GSHDefaultURL") as? String,
              let url = URL(string: s), !s.isEmpty else {
            return   // 没配置默认 URL 就保持 Reynard 原样（浏览器首页）
        }
        DispatchQueue.main.async {
            bvc.loadViewIfNeeded()
            bvc.sidebarCoordinator.loadContentIfNeeded()
            bvc.sidebarCoordinator.openExternalURL(url)
            bvc.sidebarCoordinator.setFullscreen(true)
            NSLog("[gecko-shell] 加载默认 URL: %@", url.absoluteString)
        }
    }
    
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        handleIncomingURLContexts(URLContexts)
    }
    
    func sceneDidDisconnect(_ scene: UIScene) {}
    
    func sceneDidBecomeActive(_ scene: UIScene) {
        guard let browserViewController = window?.rootViewController as? BrowserViewController else {
            return
        }
        
        browserViewController.startScreenOrientationHandling()
        browserViewController.sessionManager.applicationDidBecomeActive()
        browserViewController.tabManager.applicationDidBecomeActive()
        SyncManager.shared.requestSync(reason: .foreground)
        // Tabs other devices sent to this one arrive while the app is open.
        FxAReceiveTab.shared.startPolling()
    }

    func sceneWillResignActive(_ scene: UIScene) {
        guard let browserViewController = window?.rootViewController as? BrowserViewController else {
            return
        }

        FxAReceiveTab.shared.stopPolling()
        browserViewController.stopScreenOrientationHandling()
        browserViewController.tabManager.applicationWillResignActive()
        browserViewController.sessionManager.applicationWillResignActive()
    }
    
    func windowScene(
        _ windowScene: UIWindowScene,
        didUpdate previousCoordinateSpace: UICoordinateSpace,
        interfaceOrientation previousInterfaceOrientation: UIInterfaceOrientation,
        traitCollection previousTraitCollection: UITraitCollection
    ) {
        (window?.rootViewController as? BrowserViewController)?
            .screenOrientationChanged(to: windowScene.interfaceOrientation)
    }
    
    func sceneWillEnterForeground(_ scene: UIScene) {
        (window?.rootViewController as? BrowserViewController)?
            .sessionManager.setApplicationForeground(true)
    }
    
    func sceneDidEnterBackground(_ scene: UIScene) {
        (window?.rootViewController as? BrowserViewController)?
            .sessionManager.setApplicationForeground(false)
        // Keeps this device's open tabs current for your other Firefoxes.
        SyncManager.shared.requestSync(reason: .background)
    }
    
    private func presentReceivedTabs(_ tabs: [FxAReceivedTab]) {
        guard let browserViewController = window?.rootViewController as? BrowserViewController,
              let first = tabs.first else {
            return
        }

        var lines: [String] = []
        if tabs.count == 1 {
            lines.append(first.title)
            lines.append(first.url.absoluteString)
        } else {
            lines.append(String(format: NSLocalizedString("%d tabs", comment: ""), tabs.count))
        }
        if let sender = first.senderName {
            lines.append(String(format: NSLocalizedString("From %@", comment: ""), sender))
        }

        let alert = UIAlertController(
            title: NSLocalizedString("Tab Received", comment: ""),
            message: lines.joined(separator: "\n"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: NSLocalizedString("Open", comment: ""), style: .default) { _ in
            browserViewController.loadViewIfNeeded()
            browserViewController.sidebarCoordinator.loadContentIfNeeded()
            for tab in tabs {
                browserViewController.sidebarCoordinator.openExternalURL(tab.url)
            }
        })
        alert.addAction(UIAlertAction(title: NSLocalizedString("Dismiss", comment: ""), style: .cancel))

        var presenter: UIViewController = browserViewController
        while let next = presenter.presentedViewController, !(next is UIAlertController) {
            presenter = next
        }
        presenter.present(alert, animated: true)
    }

    private func handleIncomingURLContexts(_ urlContexts: Set<UIOpenURLContext>) {
        guard let incomingURL = urlContexts.first?.url else {
            return
        }
        handleIncomingURL(incomingURL)
    }
    
    private func handleIncomingURL(_ incomingURL: URL) {
        guard let browserViewController = window?.rootViewController as? BrowserViewController,
              let resolvedURL = resolvedBrowserURL(from: incomingURL) else {
            return
        }
        
        DispatchQueue.main.async {
            browserViewController.loadViewIfNeeded()
            browserViewController.sidebarCoordinator.loadContentIfNeeded()
            browserViewController.sidebarCoordinator.openExternalURL(resolvedURL)
            // gecko-shell: 由 dsh 主包经 gsh:// 唤起时，隐藏浏览器 chrome 进全屏
            if incomingURL.scheme?.lowercased() == "gsh" {
                browserViewController.sidebarCoordinator.setFullscreen(true)
            }
        }
    }
    
    private func resolvedBrowserURL(from incomingURL: URL) -> URL? {
        guard let scheme = incomingURL.scheme?.lowercased() else {
            return nil
        }
        
        if scheme == "http" || scheme == "https" {
            return incomingURL
        }
        
        // gecko-shell: gsh://open?url=<encoded> 或 gsh://<host>/... 都支持
        if scheme == "gsh",
              let components = URLComponents(url: incomingURL, resolvingAgainstBaseURL: false),
              let encodedURL = components.queryItems?.first(where: { $0.name == "url" })?.value {
            return URL(string: encodedURL)
        }

        guard scheme == "reynard",
              let components = URLComponents(url: incomingURL, resolvingAgainstBaseURL: false),
              let encodedURL = components.queryItems?.first(where: { $0.name == "url" })?.value else {
            return nil
        }
        
        return URL(string: encodedURL)
    }
}

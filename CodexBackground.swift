import AppKit
import Foundation
import UniformTypeIdentifiers
import SwiftUI


enum BackgroundLayout: String, CaseIterable {
    case fill
    case fit
    case stretch
    case tile
    case center

    var title: String {
        switch self {
        case .fill: return "填充"
        case .fit: return "适应"
        case .stretch: return "拉伸"
        case .tile: return "平铺"
        case .center: return "居中"
        }
    }

    var css: (size: String, repeatMode: String, position: String) {
        switch self {
        case .fill: return ("cover", "no-repeat", "center")
        case .fit: return ("contain", "no-repeat", "center")
        case .stretch: return ("100% 100%", "no-repeat", "center")
        case .tile: return ("auto", "repeat", "top left")
        case .center: return ("auto", "no-repeat", "center")
        }
    }
}

struct BackgroundSettings: Equatable {
    var imagePath: String?
    var opacity: Double
    var layout: BackgroundLayout
    var railScale: Double = 1
    var topScale: Double = 1
    var contentScale: Double = 1
    var hideRail: Bool = false
    var hideTopBar: Bool = false
    var paused = false

    var hasCustomization: Bool {
        imagePath != nil || hideRail || hideTopBar || railScale != 1 || topScale != 1 || contentScale != 1
    }

    mutating func resetLayout() {
        hideRail = false
        hideTopBar = false
        railScale = 1
        topScale = 1
        contentScale = 1
    }

    static func load(from defaults: UserDefaults = .standard) -> BackgroundSettings {
        let savedOpacity = defaults.object(forKey: "backgroundOpacity") as? NSNumber
        return BackgroundSettings(
            imagePath: defaults.string(forKey: "backgroundImagePath"),
            opacity: min(1, max(0.05, savedOpacity?.doubleValue ?? 0.65)),
            layout: BackgroundLayout(rawValue: defaults.string(forKey: "backgroundLayout") ?? "fill") ?? .fill,
            railScale: min(1, max(0.5, (defaults.object(forKey: "railScale") as? NSNumber)?.doubleValue ?? 1)),
            topScale: min(1, max(0.5, (defaults.object(forKey: "topScale") as? NSNumber)?.doubleValue ?? 1)),
            contentScale: min(2, max(1, (defaults.object(forKey: "contentScale") as? NSNumber)?.doubleValue ?? 1)),
            hideRail: defaults.bool(forKey: "hideRail"),
            hideTopBar: defaults.bool(forKey: "hideTopBar"),
            paused: defaults.bool(forKey: "skinPaused")
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(imagePath, forKey: "backgroundImagePath")
        defaults.set(opacity, forKey: "backgroundOpacity")
        defaults.set(layout.rawValue, forKey: "backgroundLayout")
        defaults.set(railScale, forKey: "railScale")
        defaults.set(topScale, forKey: "topScale")
        defaults.set(contentScale, forKey: "contentScale")
        defaults.set(hideRail, forKey: "hideRail")
        defaults.set(hideTopBar, forKey: "hideTopBar")
        defaults.set(paused, forKey: "skinPaused")
    }
}

enum BackgroundError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        if case let .message(message) = self { return message }
        return nil
    }
}

enum BackgroundStore {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("CodexBackground", isDirectory: true)
    }()

    static func importImage(from source: URL) throws -> URL {
        let values = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= 25 * 1024 * 1024 else {
            throw BackgroundError.message("图片必须是不大于 25 MB 的普通文件")
        }
        guard NSImage(contentsOf: source) != nil else {
            throw BackgroundError.message("无法读取该图片")
        }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ext = source.pathExtension.lowercased().isEmpty ? "img" : source.pathExtension.lowercased()
        let destination = directory.appendingPathComponent("background.\(ext)")
        let temporary = directory.appendingPathComponent("background-\(UUID().uuidString).tmp")
        try FileManager.default.copyItem(at: source, to: temporary)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
        return destination
    }
}

private struct CDPTarget: Decodable {
    let type: String
    let url: String
    let webSocketDebuggerUrl: String?

    var isAppWindow: Bool {
        guard type == "page", let page = URLComponents(string: url), page.scheme == "app",
              page.host == "-", ["/index.html", "/detached-window.html"].contains(page.path),
              !(page.queryItems ?? []).contains(where: { $0.name == "initialRoute" && $0.value == "/avatar-overlay" }),
              let socket = webSocketDebuggerUrl.flatMap(URL.init(string:)),
              socket.scheme == "ws", socket.host == "127.0.0.1", socket.port == skinPort else { return false }
        return true
    }
}

final class CodexInjector {
    private let queue = DispatchQueue(label: "codex-background.injector", qos: .utility)
    private let session: URLSession
    private var cachedImage: (path: String, modified: Date, dataURL: String)?
    private var lastSettings: BackgroundSettings?
    private var lastScript = ""
    private var appliedTargets = Set<String>()
    private var lastPID: pid_t?

    static let probeScript = """
    (() => {
      const state = window.__codexSkinState;
      const valid = document.querySelector('[data-app-shell-frame]') && state &&
        state.nodes.every(node => node.isConnected) &&
        (document.documentElement.getAttribute('data-codex-background') === 'active') === state.active;
      return valid ? { active: state.active } : { ready: false };
    })()
    """

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 15
        configuration.connectionProxyDictionary = [:]
        session = URLSession(configuration: configuration)
    }

    func apply(pid: pid_t, settings: BackgroundSettings, completion: @escaping (SkinStatus) -> Void) {
        queue.async {
            let result = self.applyVerified(pid: pid, settings: settings)
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func applyVerified(pid: pid_t, settings saved: BackgroundSettings) -> SkinStatus {
        guard OriginalCodex.hasListener(pid) else { return .interfaceClosed }
        if lastPID != pid { appliedTargets.removeAll(); lastPID = pid }
        do {
            let targets = try fetchTargets()
            var settings = saved
            if saved.paused { settings.resetLayout(); settings.imagePath = nil }
            let previousModification = cachedImage?.modified
            let image = try settings.imagePath.map(makeDataURL)
            if settings != lastSettings || previousModification != cachedImage?.modified {
                appliedTargets.removeAll()
                lastSettings = settings
                lastScript = Self.injectionScript(settings: settings, imageDataURL: image)
            }
            appliedTargets.formIntersection(targets.compactMap(\.webSocketDebuggerUrl))
            let applied = targets.filter { target in
                guard let raw = target.webSocketDebuggerUrl, let url = URL(string: raw) else { return false }
                if appliedTargets.contains(raw), evaluate(Self.probeScript, at: url) { return true }
                let succeeded = evaluate(lastScript, at: url)
                if succeeded { appliedTargets.insert(raw) } else { appliedTargets.remove(raw) }
                return succeeded
            }.count
            guard applied > 0 else { return .unavailable("等待聊天窗口准备就绪") }
            guard applied == targets.count else { return .unavailable("部分聊天窗口正在加载") }
            if saved.paused { return .paused }
            return settings.hasCustomization ? .applied(applied) : .cleared
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    private func fetchTargets() throws -> [CDPTarget] {
        let url = URL(string: "http://127.0.0.1:\(skinPort)/json/list")!
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let data = try synchronousData(for: request)
        return try JSONDecoder().decode([CDPTarget].self, from: data).filter {
            $0.isAppWindow
        }
    }

    private func synchronousData(for request: URLRequest) throws -> Data {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<Data, Error>?
        session.dataTask(with: request) { data, response, error in
            defer { semaphore.signal() }
            if let error { result = .failure(error); return }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, let data else {
                result = .failure(BackgroundError.message("Codex 未开启背景接口"))
                return
            }
            result = .success(data)
        }.resume()
        guard semaphore.wait(timeout: .now() + 3) == .success, let result else {
            throw BackgroundError.message("连接 Codex 超时")
        }
        return try result.get()
    }

    private func evaluate(_ expression: String, at url: URL) -> Bool {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        let socket = session.webSocketTask(with: request)
        let semaphore = DispatchSemaphore(value: 0)
        var succeeded = false
        socket.resume()

        let message: [String: Any] = [
            "id": 1,
            "method": "Runtime.evaluate",
            "params": ["expression": expression, "returnByValue": true]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: message),
              let json = String(data: data, encoding: .utf8) else {
            socket.cancel(with: .invalid, reason: nil)
            return false
        }
        func receiveResponse() {
            socket.receive { result in
                if case let .success(message) = result,
                   case let .string(text) = message,
                   let data = text.data(using: .utf8),
                   let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    guard object["id"] as? Int == 1 else { receiveResponse(); return }
                    succeeded = Self.evaluationSucceeded(object)
                }
                semaphore.signal()
            }
        }
        socket.send(.string(json)) { error in
            guard error == nil else { semaphore.signal(); return }
            receiveResponse()
        }
        _ = semaphore.wait(timeout: .now() + 12)
        socket.cancel(with: .normalClosure, reason: nil)
        return succeeded
    }

    static func evaluationSucceeded(_ response: [String: Any]) -> Bool {
        guard response["error"] == nil,
              let result = response["result"] as? [String: Any],
              result["exceptionDetails"] == nil,
              let remote = result["result"] as? [String: Any],
              let value = remote["value"] as? [String: Any] else { return false }
        return value["active"] is Bool
    }

    private func makeDataURL(path: String) throws -> String {
        let url = URL(fileURLWithPath: path)
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        guard let modified = values.contentModificationDate,
              let size = values.fileSize, size > 0, size <= 25 * 1024 * 1024 else {
            throw BackgroundError.message("背景图片不存在或过大")
        }
        if let cachedImage, cachedImage.path == path, cachedImage.modified == modified {
            return cachedImage.dataURL
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "image/png"
        let dataURL = "data:\(mime);base64,\(data.base64EncodedString())"
        cachedImage = (path, modified, dataURL)
        return dataURL
    }

    static func injectionScript(settings: BackgroundSettings, imageDataURL: String?) -> String {
        let layout = settings.layout.css
        let payload: [String: Any] = [
            "image": imageDataURL ?? NSNull(),
            "opacity": settings.opacity,
            "railScale": settings.railScale,
            "topScale": settings.topScale,
            "contentScale": settings.contentScale,
            "hideRail": settings.hideRail,
            "hideTopBar": settings.hideTopBar,
            "size": layout.size,
            "repeatMode": layout.repeatMode,
            "position": layout.position
        ]
        let data = try! JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes])
        let json = String(data: data, encoding: .utf8)!
        return """
        (() => {
          if (!document.head || !document.body || !document.querySelector('[data-app-shell-frame]')) {
            return { ready: false };
          }
          const cfg = \(json);
          let frameStyle = document.getElementById('codex-frame-style');
          if (cfg.railScale === 1 && cfg.topScale === 1 && cfg.contentScale === 1 && !cfg.hideRail && !cfg.hideTopBar) {
            frameStyle?.remove();
            frameStyle = null;
          } else {
            if (!frameStyle) {
              frameStyle = document.createElement('style');
              frameStyle.id = 'codex-frame-style';
              document.head.appendChild(frameStyle);
            }
            frameStyle.textContent = `
              [data-app-shell-frame] {
                --app-shell-navigation-rail-width: ${cfg.hideRail ? 0 : 52 * cfg.railScale}px !important;
                --height-titlebar: ${44 * cfg.topScale}px !important;
                --thread-content-max-width: ${48 * cfg.contentScale}rem !important;
              }
              [data-app-navigation-rail] {
                zoom: ${cfg.railScale};
                width: 52px !important;
              }
              [data-app-shell-titlebar] {
                zoom: ${cfg.topScale};
                height: 44px !important;
              }
              ${cfg.hideRail ? `
                [data-app-shell-frame] [data-app-navigation-rail] { display: none !important; }
              ` : ''}
              ${cfg.hideTopBar ? `
                [data-app-shell-frame], [data-app-shell-frame] :is([class*="_Layout_"], [class^="Layout-"], [class*=" Layout-"]) {
                  --height-titlebar: 0px !important;
                  --app-shell-titlebar-height: 0px !important;
                  --app-shell-titlebar-top-inset: 0px !important;
                  --app-shell-page-header-offset: 0px !important;
                  --app-shell-header-height: 0px !important;
                  --app-shell-application-menu-height: 0px !important;
                }
                [data-app-shell-frame] :is([class*="_MainContentFrame_"], [class^="MainContentFrame-"], [class*=" MainContentFrame-"]) {
                  --app-shell-main-content-frame-top-offset: 0px !important;
                  --app-shell-main-toolbar-height: 0px !important;
                }
                [data-app-shell-frame] :is([data-app-shell-titlebar], [data-app-shell-main-titlebar],
                  [data-app-shell-application-menu-bar], [data-app-shell-tab-row]) { display: none !important; }
              ` : ''}
            `;
          }
          const styleId = 'codex-background-style';
          const layerId = 'codex-background-layer';
          const observerKey = '__codexBackgroundOpaqueObserver';
          window[observerKey]?.disconnect();
          delete window[observerKey];
          if (!cfg.image) {
            document.getElementById(styleId)?.remove();
            document.getElementById(layerId)?.remove();
            document.documentElement.removeAttribute('data-codex-background');
            window.__codexSkinState = { active: false, nodes: [frameStyle].filter(Boolean) };
            return { active: false };
          }
          let style = document.getElementById(styleId);
          if (!style) {
            style = document.createElement('style');
            style.id = styleId;
            document.head.appendChild(style);
          }
          style.textContent = `
            html[data-codex-background="active"],
            html[data-codex-background="active"] body,
            html[data-codex-background="active"] #root { background: transparent !important; }
            html[data-codex-background="active"] body {
              isolation: isolate;
              --color-background-elevated-primary: inherit !important;
            }
            /* The macOS renderer shows this fallback with inline opacity when the window loses focus. */
            html[data-codex-background="active"] body > .macos-window-backdrop { opacity: 0 !important; }
            #codex-background-layer {
              position: fixed; inset: 0; z-index: -1; pointer-events: none;
              background-color: var(--main-surface-primary, #111318);
            }
            html[data-codex-background="active"] aside.app-shell-left-panel,
            html[data-codex-background="active"] aside.app-shell-left-panel nav,
            html[data-codex-background="active"] [data-app-shell-frame],
            /* Newer shells paint the chat fill on ::before. Keep the ::after outline. */
            html[data-codex-background="active"] [data-app-shell-frame] [data-app-shell-surface-backing],
            html[data-codex-background="active"] [data-app-shell-frame] [data-app-shell-surface-backing]::before,
            html[data-codex-background="active"] [data-app-shell-page-surface],
            html[data-codex-background="active"] [data-app-shell-main-surface],
            html[data-codex-background="active"] [data-app-shell-main-titlebar],
            html[data-codex-background="active"] [data-app-shell-page-header],
            html[data-codex-background="active"] [data-app-shell-titlebar],
            html[data-codex-background="active"] .app-shell-left-panel,
            html[data-codex-background="active"] .sidebar-navigation,
            html[data-codex-background="active"] main,
            html[data-codex-background="active"] [role="main"],
            html[data-codex-background="active"] .thread-scroll-container,
            html[data-codex-background="active"] header:is(.app-header-tint, [data-app-shell-header-edge-scroll], [class*="_Header_"], [class^="Header-"], [class*=" Header-"]) { background: transparent !important; }
            html[data-codex-background="active"] .thread-scroll-container
              [class~="bg-gradient-to-t"][class~="from-surface"],
            html[data-codex-background="active"] .thread-scroll-container
              [class*="_background_"][class*="_fade_"][class~="pointer-events-none"][class~="from-surface"],
            html[data-codex-background="active"] .thread-scroll-container
              :is([class^="background-"], [class*=" background-"])[aria-hidden="true"][class~="pointer-events-none"][class~="absolute"]:is([class~="from-surface"], [class~="bg-surface"]),
            html[data-codex-background="active"] .thread-scroll-container [data-thread-scroll-footer],
            html[data-codex-background="active"] .thread-scroll-container [data-thread-scroll-footer]
              > [class~="pointer-events-none"][class~="absolute"][class~="bg-surface"] { background: none !important; }
            html[data-codex-background="active"] [data-app-shell-frame]
              .pointer-events-none:has(> [data-thread-scroll-footer] [data-thread-composer-backdrop] [data-composer-body])::before,
            html[data-codex-background="active"] [data-app-shell-frame]
              .pointer-events-none:has(> [data-thread-scroll-footer] [data-thread-composer-backdrop] [data-composer-body])::after {
              background: none !important;
            }
            html[data-codex-background="active"] [data-app-shell-fade][aria-hidden="true"],
            html[data-codex-background="active"] [data-app-shell-main-content-top-fade],
            html[data-codex-background="active"] [data-app-shell-main-surface="default"]
              [aria-hidden="true"][class~="pointer-events-none"][class*="bg-[image:var(--app-shell-content-fade,"],
            html[data-codex-background="active"] [class*="_MainContentTopFade_"],
            html[data-codex-background="active"] [data-app-shell-frame] :is([class^="MainContentTopFade-"], [class*=" MainContentTopFade-"]) { background: none !important; }
            html[data-codex-background="active"] [data-app-shell-main-surface] :is([class*="_WorkspaceContent_"], [class^="WorkspaceContent-"], [class*=" WorkspaceContent-"])::before,
            html[data-codex-background="active"] [data-app-shell-main-surface="default"]
              > [class~="electron:before:bg-surface"][class~="electron:before:top-toolbar"]::before,
            html[data-codex-background="active"] [data-app-shell-page-header][data-sticky]::before {
              background: none !important;
            }
            html[data-codex-background="active"] [data-app-shell-header-toolbar] > :first-child,
            html[data-codex-background="active"] [data-app-shell-header-toolbar] > :first-child * { background: transparent !important; }
          `;
          let layer = document.getElementById(layerId);
          if (!layer) {
            layer = document.createElement('div');
            layer.id = layerId;
            document.body.prepend(layer);
          }
          Object.assign(layer.style, {
            backgroundImage: `url("${cfg.image}")`,
            backgroundSize: cfg.size,
            backgroundRepeat: cfg.repeatMode,
            backgroundPosition: cfg.position,
            opacity: String(cfg.opacity)
          });
          document.documentElement.setAttribute('data-codex-background', 'active');
          window.__codexSkinState = { active: true, nodes: [style, layer, frameStyle].filter(Boolean) };
          return { active: true };
        })()
        """
    }
}

enum CodexLauncher {
    static func isShortcutRequest(_ url: URL) -> Bool {
        guard url.isFileURL, url.lastPathComponent == "OpenGPT.codexskin" else { return false }
        let root = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let bundle = Bundle(url: root), bundle.bundleIdentifier == "com.local.codex-skin.shortcut" else { return false }
        return bundle.url(forResource: "OpenGPT", withExtension: "codexskin")?.standardizedFileURL == url.standardizedFileURL
    }

    static func restartWithDebugPort(applicationURL: URL? = nil, expectedPID: pid_t?, completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let app = try applicationURL ?? codexApplicationURL()
                guard let bundleID = Bundle(url: app)?.bundleIdentifier else {
                    throw BackgroundError.message("应用包无效")
                }
                let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                guard running.count <= 1, bundleID != codexBundleIdentifier || running.isEmpty ||
                        running.first?.processIdentifier == OriginalCodex.pid else {
                    throw BackgroundError.message("请先退出独立配置窗口，再启动原窗口")
                }
                guard running.first?.processIdentifier == expectedPID else {
                    throw BackgroundError.message("GPT 进程已变化，请重新选择启动或重启")
                }
                if let app = running.first {
                    _ = app.terminate()
                    let deadline = Date().addingTimeInterval(10)
                    while Date() < deadline && !app.isTerminated { Thread.sleep(forTimeInterval: 0.2) }
                    guard app.isTerminated else { throw BackgroundError.message("GPT 仍在运行，本次重启已结束") }
                }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                process.arguments = ["-a", app.path, "--args",
                    "--remote-debugging-address=127.0.0.1",
                    "--remote-debugging-port=\(skinPort)"
                ]
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else {
                    throw BackgroundError.message("Codex 启动失败")
                }
                DispatchQueue.main.async { completion(.success(())) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    private static func codexApplicationURL() throws -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = NSRunningApplication.runningApplications(withBundleIdentifier: codexBundleIdentifier)
            .compactMap(\.bundleURL) + [
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: codexBundleIdentifier),
            URL(fileURLWithPath: "/Applications/ChatGPT.app"),
            home.appendingPathComponent("Applications/ChatGPT.app")
        ].compactMap { $0 }
        guard let app = candidates.first(where: {
            Bundle(url: $0)?.bundleIdentifier == codexBundleIdentifier
        }) else {
            throw BackgroundError.message("未找到官方 ChatGPT/Codex 应用")
        }
        return app
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let injector = CodexInjector()
    private let menu = NSMenu()
    private var statusItem: NSStatusItem!
    private let preferences = SkinPreferencesModel()
    private lazy var connection = SkinConnection(apply: injector.apply)
    private var preferencesWindow: NSWindow?
    private var launchOnReady = false
    private var launchTimeout: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "square.3.layers.3d", accessibilityDescription: "Codex Skin")
        statusItem.button?.toolTip = "Codex Skin"
        menu.delegate = self
        statusItem.menu = menu
        connection.changed = { [weak self] state in self?.connectionChanged(state) }
        preferences.onChange = { [weak self] settings in
            settings.save()
            self?.connection.refresh()
        }
        preferences.chooseImage = { [weak self] in self?.chooseBackground() }
        preferences.clearImage = { [weak self] in self?.clearBackground() }
        preferences.apply = { [weak self] in self?.connection.refresh() }
        preferences.restart = { [weak self] in self?.restartAndApply() }
        preferences.openGPT = { [weak self] in self?.openGPT() }
        if CommandLine.arguments.contains("--preview-settings") {
            // Preview the native UI without connecting to or restarting Codex.
            preferences.onChange = nil
            preferences.apply = {}
            preferences.restart = {}
            preferences.openGPT = {}
            preferences.chooseImage = {}
            preferences.clearImage = {}
            statusItem.menu = nil
            if CommandLine.arguments.contains("--dark") { NSApplication.shared.appearance = NSAppearance(named: .darkAqua) }
            showPreferences()
            return
        }
        for event in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(codexChanged(_:)), name: event, object: nil)
        }
        connection.refresh()
        if launchOnReady {
            launchOnReady = false
            openGPT()
            return
        }
        if !preferences.settings.hasCustomization { showPreferences() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !CommandLine.arguments.contains("--preview-settings"),
              urls.contains(where: CodexLauncher.isShortcutRequest) else { return }
        // macOS can deliver an open-document event before didFinishLaunching.
        if statusItem == nil {
            launchOnReady = true
        } else {
            openGPT()
        }
    }

    private func connectionChanged(_ state: SkinStatus) {
        preferences.status = state
        statusItem.button?.toolTip = state.title
        if state.succeeded {
            preferences.launchMessage = nil
            finishLaunch()
        }
    }

    private func finishLaunch() {
        launchTimeout?.cancel()
        launchTimeout = nil
        preferences.busy = false
    }

    @objc private func openGPT() {
        guard !preferences.busy else { return }
        preferences.launchMessage = nil
        if OriginalCodex.running.isEmpty {
            startGPT(expectedPID: nil)
            return
        }
        // Sending a reopen event to GPT can create another chat window.
        if let pid = OriginalCodex.pid, let app = NSRunningApplication(processIdentifier: pid) {
            if app.isHidden { app.unhide() }
            _ = app.activate(options: [])
        }
        connection.refresh()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPreferences()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        launchTimeout?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func codexChanged(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == codexBundleIdentifier else { return }
        connection.refresh()
    }

    private func restartAndApply() {
        guard !preferences.busy else { return }
        let expectedPID = OriginalCodex.running.first?.processIdentifier
        if expectedPID != nil {
            let alert = NSAlert()
            alert.messageText = "重启 GPT 一次？"
            alert.informativeText = "运行中的任务会中断。请先保存当前工作。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "重启一次")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        startGPT(expectedPID: expectedPID)
    }

    private func startGPT(expectedPID: pid_t?) {
        preferences.busy = true
        preferences.launchMessage = nil
        let timeout = DispatchWorkItem { [weak self] in
            guard let self else { return }
            finishLaunch()
            preferences.launchMessage = "连接超时。请检查 GPT 窗口，或点“重试连接”。"
        }
        launchTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: timeout)
        CodexLauncher.restartWithDebugPort(expectedPID: expectedPID) { [weak self] result in
            guard let self else { return }
            if case let .failure(error) = result {
                finishLaunch()
                preferences.launchMessage = error.localizedDescription
            }
            connection.refresh()
        }
    }

    func menuWillOpen(_ menu: NSMenu) { rebuildMenu() }

    @objc private func showPreferences() {
        if preferencesWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "Codex Skin"
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: SkinPreferencesView(model: preferences))
            window.center()
            preferencesWindow = window
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        preferencesWindow?.makeKeyAndOrderFront(nil)
    }

    private func rebuildMenu() {
        menu.removeAllItems()
        let title = preferences.busy ? "正在启动 GPT 并应用皮肤" : preferences.status.title
        let status = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        menu.addItem(item(OriginalCodex.running.isEmpty ? "启动 GPT 并应用皮肤" : "打开 GPT", #selector(openGPT), key: "g"))
        menu.addItem(item("更换背景…", #selector(chooseBackground), key: "o"))
        menu.addItem(item(preferences.settings.paused ? "恢复皮肤" : "暂停皮肤", #selector(togglePause)))
        menu.addItem(item("设置…", #selector(showPreferences), key: ","))
        menu.addItem(.separator())
        menu.addItem(item("退出 Codex Skin", #selector(quit), key: "q"))
    }

    @objc private func togglePause() {
        preferences.settings.paused.toggle()
        preferences.onChange?(preferences.settings)
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func chooseBackground() {
        let panel = NSOpenPanel()
        panel.title = "选择 Codex Skin 背景图片"
        panel.allowedContentTypes = [.png, .jpeg, .webP, .gif, .heic]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            preferences.settings.imagePath = try BackgroundStore.importImage(from: url).path
            preferences.reloadPreview()
            preferences.onChange?(preferences.settings)
        } catch {
            showError(error.localizedDescription)
        }
    }

    @objc private func clearBackground() {
        preferences.settings.imagePath = nil
        preferences.onChange?(preferences.settings)
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Codex Skin"
        alert.informativeText = message
        alert.runModal()
    }

    @objc private func quit() { NSApplication.shared.terminate(nil) }
}

#if !LAUNCHER_TEST
@main
struct CodexBackgroundApp {
    static func main() {
        if CommandLine.arguments.contains("--check-connection") {
            let injector = CodexInjector()
            guard let pid = OriginalCodex.pid else { print("等待原配置窗口"); exit(1) }
            injector.apply(pid: pid, settings: BackgroundSettings.load()) { status in
                print(status.title)
                exit(status.succeeded ? 0 : 1)
            }
            RunLoop.main.run()
            return
        }
        if CommandLine.arguments.contains("--print-probe-script") {
            print(CodexInjector.probeScript)
            return
        }
        if CommandLine.arguments.contains("--print-injection-script") {
            print(CodexInjector.injectionScript(
                settings: BackgroundSettings(imagePath: nil, opacity: 0.42, layout: .fit,
                    railScale: CommandLine.arguments.contains("--compact") ? 0.5 : 1,
                    topScale: CommandLine.arguments.contains("--compact") ? 0.5 : 1,
                    contentScale: CommandLine.arguments.contains("--compact") ? 1.5 : 1,
                    hideRail: CommandLine.arguments.contains("--hide-rail"),
                    hideTopBar: CommandLine.arguments.contains("--hide-top")),
                imageDataURL: CommandLine.arguments.contains("--clear") ? nil : "data:image/png;base64,AA=="
            ))
            return
        }
        if CommandLine.arguments.contains("--self-test") {
            let folder = Bundle.main.bundleURL.deletingLastPathComponent()
            let shortcut = folder.appendingPathComponent("GPT 皮肤版.app")
            if FileManager.default.fileExists(atPath: shortcut.path) {
                let request = shortcut.appendingPathComponent("Contents/Resources/OpenGPT.codexskin")
                precondition(CodexLauncher.isShortcutRequest(request))
            }
            precondition(!CodexLauncher.isShortcutRequest(folder.appendingPathComponent("OpenGPT.codexskin")))
            let socket = "ws://127.0.0.1:9342/devtools/page/test"
            precondition(CDPTarget(type: "page", url: "app://-/index.html", webSocketDebuggerUrl: socket).isAppWindow)
            precondition(!CDPTarget(type: "page", url: "app://-/index.html?initialRoute=%2Favatar-overlay", webSocketDebuggerUrl: socket).isAppWindow)
            precondition(!CDPTarget(type: "page", url: "https://example.com", webSocketDebuggerUrl: socket).isAppWindow)
            precondition(CodexInjector.evaluationSucceeded(["result": ["result": ["value": ["active": true]]]]))
            precondition(CodexInjector.evaluationSucceeded(["result": ["result": ["value": ["active": false]]]]))
            precondition(!CodexInjector.evaluationSucceeded(["result": ["exceptionDetails": [:], "result": ["value": ["active": true]]]]))
            precondition(!CodexInjector.evaluationSucceeded(["error": ["message": "failed"]]))
            let tile = BackgroundLayout.tile.css
            precondition(tile.size == "auto" && tile.repeatMode == "repeat")
            let settings = BackgroundSettings(imagePath: nil, opacity: 0.42, layout: .fit)
            let script = CodexInjector.injectionScript(settings: settings, imageDataURL: "data:image/png;base64,AA==")
            precondition(script.contains("contain"))
            precondition(script.contains("\"opacity\":"))
            precondition(script.contains("data:image/png;base64,AA=="))
            precondition(!script.contains("76%, transparent"))
            precondition(script.contains("bg-gradient-to-t"))
            precondition(script.contains("[data-app-shell-surface-backing]::before"))
            precondition(script.contains("data-app-shell-main-content-top-fade"))
            precondition(script.contains("data-app-shell-header-toolbar"))
            precondition(script.contains("--color-background-elevated-primary: inherit !important"))
            precondition(!script.contains("new MutationObserver"))
            precondition(script.contains("?.disconnect()"))
            let suiteName = "com.local.codex-background.self-test"
            let defaults = UserDefaults(suiteName: suiteName)!
            defaults.removePersistentDomain(forName: suiteName)
            precondition(!BackgroundSettings.load(from: defaults).hideRail)
            precondition(!BackgroundSettings.load(from: defaults).hideTopBar)
            let persisted = BackgroundSettings(imagePath: "/tmp/background.png", opacity: 0.42, layout: .tile, railScale: 0.5, topScale: 0.6, contentScale: 1.5)
            persisted.save(to: defaults)
            let restored = BackgroundSettings.load(from: defaults)
            precondition(restored.imagePath == persisted.imagePath)
            precondition(restored.opacity == persisted.opacity)
            precondition(restored.layout == persisted.layout)
            precondition(restored.railScale == 0.5 && restored.topScale == 0.6 && restored.contentScale == 1.5)
            precondition(!restored.paused)
            var enabled = restored
            enabled.paused = true
            enabled.save(to: defaults)
            precondition(BackgroundSettings.load(from: defaults).paused)
            enabled.hideRail = true
            enabled.hideTopBar = true
            enabled.imagePath = nil
            enabled.save(to: defaults)
            var hidden = BackgroundSettings.load(from: defaults)
            precondition(hidden.hideRail && hidden.hideTopBar && hidden.hasCustomization)
            hidden.resetLayout()
            precondition(!hidden.hasCustomization && hidden.opacity == 0.42 && hidden.layout == .tile)
            defaults.removePersistentDomain(forName: suiteName)
            print("self-test passed")
            return
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
#endif

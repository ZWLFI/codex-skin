import AppKit

#if CONNECTION_TEST
let skinPort = Int(ProcessInfo.processInfo.environment["SKIN_FIXTURE_PORT"]!)!
#else
let skinPort = 9342
#endif
let codexBundleIdentifier = "com.openai.codex"

enum OriginalCodex {
    static var running: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: codexBundleIdentifier)
            .filter { !$0.isTerminated }
    }

    static var pid: pid_t? {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let lock = support.appendingPathComponent("Codex/SingletonLock")
        guard let name = try? FileManager.default.destinationOfSymbolicLink(atPath: lock.path),
              let suffix = name.split(separator: "-").last, let pid = pid_t(suffix),
              running.contains(where: { $0.processIdentifier == pid }) else { return nil }
        return pid
    }

    // Match both the profile lock and the local listening socket before sending an image.
    static func hasListener(_ pid: pid_t) -> Bool {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-a", "-p", String(pid), "-iTCP:\(skinPort)", "-sTCP:LISTEN", "-Fn"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 && String(decoding: data, as: UTF8.self)
            .split(separator: "\n").contains("n127.0.0.1:\(skinPort)")
    }
}

enum SkinStatus: Equatable {
    case waiting, pending, interfaceClosed, unavailable(String), applied(Int), cleared, paused

    var title: String {
        switch self {
        case .waiting: return "等待 GPT"
        case .pending: return "正在连接 GPT"
        case .interfaceClosed: return "当前窗口未开启皮肤接口"
        case .unavailable(let message): return message
        case .applied(let count): return "皮肤已应用 · \(count) 个窗口"
        case .cleared: return "已恢复默认外观"
        case .paused: return "皮肤已暂停"
        }
    }

    var succeeded: Bool {
        switch self {
        case .applied, .cleared, .paused: return true
        default: return false
        }
    }
}

@MainActor
final class SkinConnection {
    typealias Apply = (pid_t, BackgroundSettings, @escaping (SkinStatus) -> Void) -> Void
    private let apply: Apply
    private let originalPID: () -> pid_t?
    private let isRunning: () -> Bool
    private let settings: () -> BackgroundSettings
    var changed: (SkinStatus) -> Void = { _ in }
    private var generation = 0
    private var inFlight = false
    private var scheduled: DispatchWorkItem?
    private var retryDelay: TimeInterval = 0.4

    init(originalPID: @escaping () -> pid_t? = { OriginalCodex.pid },
         isRunning: @escaping () -> Bool = { !OriginalCodex.running.isEmpty },
         settings: @escaping () -> BackgroundSettings = { BackgroundSettings.load() },
         apply: @escaping Apply) {
        self.originalPID = originalPID
        self.isRunning = isRunning
        self.settings = settings
        self.apply = apply
    }

    func refresh() {
        generation += 1
        retryDelay = 0.4
        changed(isRunning() ? .pending : .waiting)
        schedule(after: 0.13)
    }

    private func schedule(after delay: TimeInterval) {
        scheduled?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.check() }
        scheduled = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func retry() {
        schedule(after: retryDelay)
        retryDelay = min(60, retryDelay * 2)
    }

    private func check() {
        guard !inFlight else { return }
        guard let pid = originalPID() else {
            if isRunning() {
                changed(.unavailable("等待原配置窗口"))
                retry()
            } else { changed(.waiting) }
            return
        }
        let revision = generation
        inFlight = true
        apply(pid, settings()) { [weak self] result in
            guard let self else { return }
            inFlight = false
            guard generation == revision, originalPID() == pid else {
                schedule(after: 0.13)
                return
            }
            changed(result)
            if result.succeeded {
                retryDelay = 0.4
                schedule(after: 4)
            } else {
                retry()
            }
        }
    }
}

// Test executable only. Node owns the fixture listener; no user image is loaded.
import AppKit

@main
struct ConnectionTest {
    @MainActor static func main() {
        let pid = CommandLine.arguments.contains("--wrong-owner") ? getpid() : getppid()
        let injector = CodexInjector()
        let mockSettings = BackgroundSettings(imagePath: nil, opacity: 0.5, layout: .fill, contentScale: 1.25)
        let connection = SkinConnection(originalPID: { pid }, isRunning: { true },
                                        settings: { mockSettings }, apply: injector.apply)
        connection.changed = { state in
            if state == .pending { return }
            print(state.title)
            exit(state.succeeded ? 0 : 1)
        }
        for _ in 0..<(CommandLine.arguments.contains("--burst") ? 50 : 1) { connection.refresh() }
        withExtendedLifetime(connection) { RunLoop.main.run() }
    }
}

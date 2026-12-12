import AppKit

// Deliver the same open-document event whether Skin is already running or cold.
// Only Skin owns the GPT launch decision and the current user's saved preferences.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

func fail(_ message: String) -> Never {
    app.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = "无法打开 Codex Skin"
    alert.informativeText = message
    alert.runModal()
    exit(1)
}

let folder = Bundle.main.bundleURL.deletingLastPathComponent()
let locations = [folder] + FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
guard let skin = locations.map({ $0.appendingPathComponent("Codex Skin.app") }).first(where: {
    Bundle(url: $0)?.bundleIdentifier == "com.local.codex-background"
}), let request = Bundle.main.url(forResource: "OpenGPT", withExtension: "codexskin") else {
    fail("请将「Codex Skin」与「GPT 皮肤版」一起安装到应用程序文件夹。")
}

let configuration = NSWorkspace.OpenConfiguration()
configuration.activates = false
configuration.addsToRecentItems = false
NSWorkspace.shared.open([request], withApplicationAt: skin, configuration: configuration) { _, error in
    DispatchQueue.main.async {
        if let error { fail(error.localizedDescription) }
        app.terminate(nil)
    }
}
app.run()

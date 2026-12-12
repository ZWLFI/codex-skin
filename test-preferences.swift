import AppKit

@main
struct PreferencesTest {
    @MainActor static func main() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("skin-preview-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: file) }
        func writeImage(red: UInt8, blue: UInt8) throws {
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                          isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let pixel = bitmap.bitmapData!
            pixel[0] = red; pixel[1] = 0; pixel[2] = blue; pixel[3] = 255
            try bitmap.representation(using: .png, properties: [:])!.write(to: file)
        }
        try writeImage(red: 255, blue: 0)
        let model = SkinPreferencesModel()
        model.settings = BackgroundSettings(imagePath: file.path, opacity: 0.42, layout: .tile)
        let first = model.image!.tiffRepresentation!
        try writeImage(red: 0, blue: 255)
        model.reloadPreview()
        precondition(first != model.image!.tiffRepresentation!, "Replacing a file must refresh the preview")
        var changes = 0
        model.onChange = { _ in changes += 1 }
        model.preset(2)
        precondition(model.settings.hideRail && model.settings.hideTopBar && model.settings.contentScale == 1.5)
        model.preset(1)
        precondition(!model.settings.hideRail && !model.settings.hideTopBar && model.settings.railScale == 0.7)
        model.preset(0)
        precondition(model.settings.railScale == 1 && model.settings.topScale == 1 && model.settings.contentScale == 1)
        precondition(model.settings.imagePath == file.path && model.settings.opacity == 0.42 && model.settings.layout == .tile)
        precondition(changes == 3)
        var pid: pid_t? = 100
        var pending: ((SkinStatus) -> Void)?
        var appliedPIDs: [pid_t] = []
        var states: [SkinStatus] = []
        let connection = SkinConnection(originalPID: { pid }, isRunning: { pid != nil }, settings: { model.settings }) {
            pid, _, completion in
            precondition(pending == nil, "Only one application in flight")
            appliedPIDs.append(pid)
            pending = completion
        }
        connection.changed = { states.append($0) }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.25)) }
        connection.refresh()
        settle()
        for _ in 0..<50 { connection.refresh() }
        settle()
        precondition(appliedPIDs == [100])
        pid = 200
        let stale = pending!
        pending = nil
        stale(.applied(1))
        settle()
        precondition(!states.contains(.applied(1)) && appliedPIDs == [100, 200])
        pending?(.unavailable("拒绝连接"))
        pending = nil
        pid = nil
        connection.refresh()
        settle()
        precondition(states.last == .waiting && appliedPIDs.count == 2)
        // The app process can precede its profile lock and listening socket.
        var ready = false
        var requests = 0
        let startup = SkinConnection(originalPID: { ready ? 300 : nil }, isRunning: { true },
                                     settings: { model.settings }) { pid, settings, complete in
            precondition(pid == 300 && settings == model.settings)
            requests += 1
            complete(requests == 1 ? .interfaceClosed : .applied(1))
        }
        var status = SkinStatus.waiting
        startup.changed = { status = $0 }
        startup.refresh()
        settle()
        precondition(requests == 0)
        ready = true
        let deadline = Date().addingTimeInterval(4)
        while status != .applied(1) && Date() < deadline { settle() }
        precondition(requests == 2 && status == .applied(1))
        print("preferences test passed: same-path preview refresh, presets, retained background, change callbacks")
    }
}

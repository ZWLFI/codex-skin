import AppKit
import SwiftUI

@MainActor
final class SkinPreferencesModel: ObservableObject {
    @Published var settings = BackgroundSettings.load() {
        didSet { if settings.imagePath != oldValue.imagePath { reloadPreview() } }
    }
    @Published var image: NSImage?
    @Published var status = SkinStatus.waiting
    @Published var busy = false
    @Published var launchMessage: String?
    var onChange: ((BackgroundSettings) -> Void)?
    var chooseImage: () -> Void = {}
    var clearImage: () -> Void = {}
    var apply: () -> Void = {}
    var restart: () -> Void = {}

    init() { reloadPreview() }

    func reloadPreview() {
        image = settings.imagePath.flatMap { NSImage(contentsOfFile: $0) }
    }

    func binding<Value>(_ key: WritableKeyPath<BackgroundSettings, Value>) -> Binding<Value> {
        Binding(get: { self.settings[keyPath: key] }, set: {
            self.settings[keyPath: key] = $0
            self.onChange?(self.settings)
        })
    }

    func preset(_ index: Int) {
        settings.resetLayout()
        if index == 1 { settings.railScale = 0.7; settings.topScale = 0.75; settings.contentScale = 1.25 }
        if index == 2 { settings.hideRail = true; settings.hideTopBar = true; settings.contentScale = 1.5 }
        onChange?(settings)
    }
}

struct SkinPreferencesView: View {
    @ObservedObject var model: SkinPreferencesModel
    @State private var section = "背景"
    @State private var details = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 18) {
                    Label("外观预览", systemImage: "macwindow").font(.title2.weight(.semibold))
                    preview
                    HStack {
                        Text(model.settings.imagePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "尚未选择图片")
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Spacer()
                        Button("更换图片…", action: model.chooseImage)
                    }
                }
                .padding(24).frame(minWidth: 330, maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .controlBackgroundColor))
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Picker("设置类别", selection: $section) {
                            Text("背景").tag("背景")
                            Text("布局").tag("布局")
                        }.pickerStyle(.segmented).labelsHidden()
                        if section == "背景" {
                            Picker("显示方式", selection: model.binding(\.layout)) {
                                ForEach(BackgroundLayout.allCases, id: \.rawValue) { Text($0.title).tag($0) }
                            }
                            slider("背景不透明度", key: \.opacity, range: 0.05...1)
                            Divider()
                            toggle("暂停皮肤", key: \.paused)
                            Button("清除图片", action: model.clearImage).disabled(model.settings.imagePath == nil)
                        } else {
                            HStack {
                                ForEach(Array(["标准", "紧凑", "专注"].enumerated()), id: \.offset) { index, title in
                                    Button(title) { model.preset(index) }
                                }
                            }
                            toggle("隐藏左侧导航栏", key: \.hideRail)
                            slider("导航栏宽度", key: \.railScale, range: 0.5...1).disabled(model.settings.hideRail)
                            toggle("隐藏顶部栏", key: \.hideTopBar)
                            slider("顶部栏高度", key: \.topScale, range: 0.5...1).disabled(model.settings.hideTopBar)
                            slider("对话与输入框宽度", key: \.contentScale, range: 1...2)
                            Button("恢复默认布局") { model.preset(0) }
                        }
                    }.padding(24)
                }.frame(minWidth: 300, idealWidth: 330, maxWidth: 370)
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: model.status.succeeded ? "checkmark.circle" : "circle.dotted")
                        .foregroundStyle(model.status.succeeded ? Color.accentColor : .secondary)
                    Text(model.status.title).font(.callout.weight(.medium))
                    if !model.status.succeeded && model.status != .pending {
                        Text("设置已保存").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(details ? "收起连接详情" : "连接详情") { details.toggle() }.buttonStyle(.link)
                }
                if details {
                    HStack {
                        Text(model.launchMessage ?? "使用 GPT 原配置窗口。设置自动保存。")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("重试连接", action: model.apply)
                        Button(OriginalCodex.running.isEmpty ? "启动 GPT" : "重启 GPT 一次…", action: model.restart)
                    }.disabled(model.busy)
                }
            }.padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(minWidth: 690, idealWidth: 820, minHeight: 480, idealHeight: 520)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var preview: some View {
        let settings = model.settings
        let showRail = settings.paused || !settings.hideRail
        let showTop = settings.paused || !settings.hideTopBar
        return ZStack {
            Color(nsColor: .textBackgroundColor)
            if let image = model.image, !settings.paused {
                GeometryReader { geometry in
                    previewImage(image).frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped().opacity(settings.opacity)
                }
            }
            HStack(spacing: 0) {
                if showRail {
                    VStack(spacing: 16) {
                        Image(systemName: "sidebar.left")
                        Image(systemName: "square.and.pencil")
                        Spacer()
                        Image(systemName: "gearshape")
                    }.padding(.vertical, 14).frame(width: 38 * (settings.paused ? 1 : settings.railScale))
                        .background(.primary.opacity(0.06))
                }
                VStack(spacing: 0) {
                    if showTop {
                        HStack {
                            Image(systemName: "bubble.left")
                            Text("对话").font(.caption.weight(.medium))
                            Spacer()
                        }.padding(.horizontal, 10).frame(height: 32 * (settings.paused ? 1 : settings.topScale))
                        Divider()
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Spacer()
                        HStack { Spacer(); Text("预览当前皮肤").font(.caption).padding(8)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10)) }
                        Text("背景和布局会同步显示在这里。")
                            .font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                        Spacer()
                        HStack {
                            Image(systemName: "plus")
                            Spacer()
                            Image(systemName: "arrow.up.circle.fill")
                        }.padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }.padding(.vertical, 14)
                        .padding(.horizontal, max(6, 46 - 20 * (settings.paused ? 1 : settings.contentScale)))
                }
            }.font(.caption).foregroundStyle(.primary)
        }.frame(minHeight: 190, maxHeight: 320).clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(colorScheme == .dark ? 0.2 : 0.12)))
            .accessibilityElement(children: .ignore).accessibilityLabel("当前背景与聊天布局预览")
    }

    @ViewBuilder private func previewImage(_ image: NSImage) -> some View {
        switch model.settings.layout {
        case .fill: Image(nsImage: image).resizable().scaledToFill()
        case .fit: Image(nsImage: image).resizable().scaledToFit()
        case .stretch: Image(nsImage: image).resizable()
        case .tile: Image(nsImage: image).resizable(resizingMode: .tile)
        case .center: Image(nsImage: image)
        }
    }

    private func slider(_ title: String, key: WritableKeyPath<BackgroundSettings, Double>, range: ClosedRange<Double>) -> some View {
        VStack(spacing: 4) {
            HStack { Text(title); Spacer(); Text("\(Int((model.settings[keyPath: key] * 100).rounded()))%")
                    .monospacedDigit().foregroundStyle(.secondary) }
            Slider(value: Binding(get: { model.settings[keyPath: key] }, set: {
                model.binding(key).wrappedValue = ($0 * 100).rounded() / 100
            }), in: range).accessibilityLabel(title)
        }.font(.system(size: 12))
    }

    private func toggle(_ title: String, key: WritableKeyPath<BackgroundSettings, Bool>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: model.binding(key)).labelsHidden().toggleStyle(.switch)
        }
    }
}

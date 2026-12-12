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
    var openGPT: () -> Void = {}
    @Published var editingLayout = false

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
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Text("外观预览").font(.title2.weight(.semibold))
                        Spacer()
                        Button(action: model.chooseImage) {
                            Label(model.image == nil ? "选择图片…" : "更换图片…", systemImage: "photo")
                        }
                    }
                    preview
                    HStack {
                        if let image = model.image {
                            Label("\(Int(image.size.width)) × \(Int(image.size.height)) pt", systemImage: "aspectratio")
                            Spacer()
                            Text(model.settings.layout.title)
                            Text("\(Int((model.settings.opacity * 100).rounded()))%").monospacedDigit()
                        } else if model.settings.imagePath != nil {
                            Label("图片无法读取，请重新选择", systemImage: "exclamationmark.triangle")
                        } else {
                            Text("选择图片后即可预览背景")
                        }
                    }.font(.callout).foregroundStyle(.secondary)
                }
                .padding(26).frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .controlBackgroundColor))
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 23) {
                        Picker("设置类别", selection: $model.editingLayout) {
                            Text("背景").tag(false)
                            Text("布局").tag(true)
                        }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
                        if model.editingLayout {
                            layoutControls
                        } else {
                            backgroundControls
                        }
                    }.padding(24)
                }.frame(minWidth: 330, idealWidth: 356, maxWidth: 380)
            }
            Divider()
            connectionBar
        }
        .frame(minWidth: 720, idealWidth: 900, minHeight: 500, idealHeight: 560)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var backgroundControls: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 12) {
                Text("图片显示方式").font(.headline)
                HStack(spacing: 5) {
                    ForEach(BackgroundLayout.allCases, id: \.rawValue) { layout in
                        let selected = layout == model.settings.layout
                        Button {
                            model.binding(\.layout).wrappedValue = layout
                        } label: {
                            VStack(spacing: 8) {
                                Image(systemName: layout.symbol).font(.system(size: 17, weight: .medium))
                                    .frame(height: 21)
                                Text(layout.title).font(.callout)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 11)
                            .foregroundStyle(selected ? Color.accentColor : Color.primary)
                            .background(selected ? Color.accentColor.opacity(0.12) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            slider("背景不透明度", key: \.opacity, range: 0.05...1)
                .disabled(model.image == nil)
            Divider()
            toggle("暂停皮肤", key: \.paused)
            if model.settings.imagePath != nil {
                Button("清除背景图片", action: model.clearImage).buttonStyle(.link)
            }
        }
    }

    private var layoutControls: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 8) {
                ForEach(Array(["标准", "紧凑", "专注"].enumerated()), id: \.offset) { index, title in
                    Button { model.preset(index) } label: { Text(title).frame(maxWidth: .infinity) }
                }
            }
            toggle("隐藏左侧导航栏", key: \.hideRail)
            slider("导航栏宽度", key: \.railScale, range: 0.5...1).disabled(model.settings.hideRail)
            toggle("隐藏顶部栏", key: \.hideTopBar)
            slider("顶部栏高度", key: \.topScale, range: 0.5...1).disabled(model.settings.hideTopBar)
            slider("对话与输入框宽度", key: \.contentScale, range: 1...2)
            Button("恢复默认布局") { model.preset(0) }.buttonStyle(.link)
        }
    }

    private var connectionBar: some View {
        HStack(spacing: 12) {
            if model.busy || model.status == .pending {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: model.status.succeeded ? "checkmark.circle.fill" : "circle.dotted")
                    .font(.title3).foregroundStyle(model.status.succeeded ? Color.accentColor : .secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(model.busy ? "正在启动 GPT 并应用皮肤" : model.status.title)
                    .font(.headline).lineLimit(2)
                Text(model.launchMessage ?? connectionHelp)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !model.busy {
                if model.status == .interfaceClosed {
                    Button("重试连接", action: model.apply)
                    Button("重启一次并应用…", action: model.restart)
                } else if model.status == .waiting {
                    Button("启动 GPT 并应用", action: model.openGPT).buttonStyle(.borderedProminent)
                } else if model.status == .paused {
                    Button("恢复皮肤") { model.binding(\.paused).wrappedValue = false }
                } else if model.status.succeeded {
                    Button("打开 GPT", action: model.openGPT)
                } else {
                    Button("重试连接", action: model.apply)
                }
            }
        }.padding(.horizontal, 24).padding(.vertical, 15)
    }

    private var connectionHelp: String {
        if model.busy { return "正在等待原窗口就绪。" }
        switch model.status {
        case .interfaceClosed: return "下次从「GPT 皮肤版」打开即可自动应用。重启会中断当前任务。"
        case .waiting: return "从「GPT 皮肤版」打开，自动使用已保存的设置。"
        case .paused: return "背景和布局已保存，随时可以恢复。"
        case .pending, .unavailable: return "设置已保存，连接后自动应用。"
        case .applied, .cleared: return "修改会自动保存并同步到原窗口。"
        }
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
                    VStack(spacing: 20) {
                        Image(systemName: "sidebar.left")
                        Image(systemName: "square.and.pencil")
                        Image(systemName: "magnifyingglass")
                        Spacer()
                        Image(systemName: "gearshape")
                    }.padding(.vertical, 17).frame(width: 42 * (settings.paused ? 1 : settings.railScale))
                        .background(.primary.opacity(0.055))
                }
                VStack(spacing: 0) {
                    if showTop {
                        HStack {
                            Text("新对话").font(.callout.weight(.semibold))
                            Spacer()
                            Image(systemName: "ellipsis")
                            Image(systemName: "sidebar.right").padding(.leading, 5)
                        }.padding(.horizontal, 15).frame(height: 39 * (settings.paused ? 1 : settings.topScale))
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        Spacer()
                        HStack {
                            Spacer()
                            Text("整理今天的工作").padding(.vertical, 8).padding(.horizontal, 12)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
                        }
                        VStack(alignment: .leading, spacing: 7) {
                            Text("今日计划").fontWeight(.semibold)
                            Label("检查项目进度", systemImage: "checkmark.circle")
                            Label("准备发布说明", systemImage: "circle")
                        }
                        Spacer()
                        HStack {
                            Image(systemName: "plus")
                            Text("发消息").foregroundStyle(.secondary)
                            Spacer()
                            Image(systemName: "arrow.up.circle.fill").font(.title3)
                        }.padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
                    }.padding(.vertical, 16).font(.callout)
                        .padding(.horizontal, max(10, 86 - 38 * (settings.paused ? 1 : settings.contentScale)))
                }
            }.font(.system(size: 12)).foregroundStyle(.primary)
        }.frame(minHeight: 218, maxHeight: 460).clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(colorScheme == .dark ? 0.2 : 0.12)))
            .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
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

private extension BackgroundLayout {
    var symbol: String {
        switch self {
        case .fill: return "rectangle.inset.filled"
        case .fit: return "rectangle.center.inset.filled"
        case .stretch: return "arrow.up.left.and.arrow.down.right"
        case .tile: return "square.grid.2x2"
        case .center: return "scope"
        }
    }
}

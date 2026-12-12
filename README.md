# Codex Skin

原生 macOS 菜单栏皮肤工具，为 Codex 设置背景、透明度、菜单尺寸和对话宽度。非 OpenAI 官方产品。

从「GPT 皮肤版」启动原版 ChatGPT，自动加载已保存的皮肤。菜单栏中的 Codex Skin 提供实时预览、背景与布局设置。

## 下载与安装

从 [Releases](https://github.com/ZWLFI/codex-skin/releases/latest) 下载 ZIP，解压后将 `Codex Skin.app` 和 `GPT 皮肤版.app` 一起拖到“应用程序”。两个应用需使用同一版本。

- macOS 13+，Apple Silicon / Intel universal 安装包。
- 需要支持 Chromium 本地调试接口的 Codex 桌面端。开发使用 Bundle ID 为 `com.openai.codex` 的 `ChatGPT.app`，并非所有 ChatGPT 原生客户端都适用。
- 安装包为 ad-hoc 本地签名，**没有 Apple Developer ID 签名或公证**。确认来源后，如系统阻止启动，可通过“系统设置 → 隐私与安全性”允许该应用，或从源码构建；无需关闭系统安全设置。
- 下载 ZIP 及同名 `.sha256` 文件，运行 `shasum -a 256 -c Codex-Skin-2.1.0-universal.zip.sha256` 校验。

## 一键打开 GPT

1. 首次使用时打开 Codex Skin，选择背景，在“背景”和“布局”中调整效果。已有设置会自动沿用。
2. 将绿色播放图标的「GPT 皮肤版」固定到 Dock。今后点它即可启动菜单栏组件和原版 GPT，使用原来的登录和聊天配置。启动器发送启动请求后自行退出。
3. GPT 已经运行时，快捷入口只激活现有进程并尝试连接。如果之前通过原版图标启动且未开放皮肤接口，完成当前任务后正常退出 GPT，再点「GPT 皮肤版」。也可在 Skin 设置中手动确认重启一次。
4. 在菜单栏选择“暂停皮肤”恢复默认外观，选择“恢复皮肤”重新应用。退出 GPT 后，Skin 在菜单栏等待。

快捷入口只在冷启动时传入本地接口参数。直接打开原版程序可能缺少该接口。断线、重复点击、选图和修改设置均不会触发自动重启。手动重启可能中断 GPT 中正在运行的任务。

## 功能

- 填充、适应、拉伸、平铺、居中五种背景布局。
- 背景不透明度 5%～100%，数值越高图片越实。
- 左侧图标栏宽度、顶部菜单栏高度 50%～100%。
- 最左侧应用导航栏、顶部标题／标签栏可分别隐藏，收回占用的空间；会话列表保留。不改变 macOS 系统菜单栏或系统窗口按钮。
- 标准、紧凑、专注三种布局预设；专注预设隐藏两栏并将对话宽度设为 150%。
- 从设置窗口的“布局”选择“恢复默认布局”，随时找回隐藏的导航，不清除背景与透明度。
- 对话和输入框宽度上限 100%～200%，实际受窗口可用空间限制。
- 滑块请求合并；连接成功后每 4 秒检查一次，连续失败时逐步延长至 60 秒，设置变化或背景层丢失时重新注入。
- 清除多余白色渐变，保留输入框底色；背景层不拦截鼠标操作。

## 构建

需要 Xcode Command Line Tools，运行时无第三方依赖。

```bash
git clone https://github.com/ZWLFI/codex-skin.git
cd codex-skin
./build.sh
open "dist/GPT 皮肤版.app"
```

`./build.sh` 交叉编译两个架构、合并 universal 应用、签名并自测。`./package.sh` 额外生成发布 ZIP 与 SHA-256。

图标由原生矢量绘图生成，运行 `swift generate-icon.swift` 可重建 16～1024 像素图标。运行 `"dist/Codex Skin.app/Contents/MacOS/CodexBackground" --preview-settings` 可预览设置窗口，不保存修改或连接 Codex。

## 验证

```bash
'dist/Codex Skin.app/Contents/MacOS/CodexBackground' --self-test
codesign --verify --deep --strict 'dist/Codex Skin.app'

# 独立测试应用：冷启动、运行中重启、退出后启动，不重启真实 Codex
swiftc -parse-as-library -swift-version 5 -D LAUNCHER_TEST \
  -framework AppKit -framework UniformTypeIdentifiers -framework SwiftUI \
  SkinConnection.swift CodexBackground.swift SkinPreferences.swift test-launcher.swift -o dist/test-launcher
./dist/test-launcher

# 预设与同路径图片预览更新，不写用户设置
swiftc -parse-as-library -swift-version 5 -D LAUNCHER_TEST \
  -framework AppKit -framework UniformTypeIdentifiers -framework SwiftUI \
  SkinConnection.swift CodexBackground.swift SkinPreferences.swift test-preferences.swift -o dist/test-preferences
./dist/test-preferences

# 使用 ChatGPT.app 附带的 Node / Playwright；布局测试还需 Google Chrome
'/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node' test-layout.cjs
# 连接测试自动编译测试程序，使用隔离的临时端口
'/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node' test-connection.cjs
```

GitHub Actions 运行 universal 构建、内置自测、预设和预览更新测试。真实应用资源测试和 GUI 启动测试在本地运行。

## 排障与限制

诊断连接：`"/Applications/Codex Skin.app/Contents/MacOS/CodexBackground" --check-connection`，仅应用一次并报告结果，不会重启 Codex。

- 当前窗口未开启皮肤接口时，可点击“重试连接”，或在下次启动时使用「GPT 皮肤版」。
- 等待聊天窗口准备就绪：打开 GPT 的聊天窗口，Skin 将再次尝试应用。
- 无法正常退出：若 GPT 取消退出或超时，Skin 结束本次重启。
- 样式更新后失效：提交 Codex / Skin 版本及不含个人内容的截图。

工具通过仅监听 `127.0.0.1:9342` 的 DevTools 接口注入 CSS，不修改或重新签名 Codex，不上传图片。该接口可访问应用页面，只应在可信本机使用，勿转发或暴露到网络。

界面样式依赖非官方选择器，Codex 更新可能需要适配。Apple Silicon 已运行验证，Intel 已交叉编译但尚未实机验证。

## 恢复与卸载

在设置中选择“清除图片”和“恢复默认布局”。退出 Skin 并正常重启 Codex 可清除注入及调试启动参数。移除 `GPT 皮肤版.app` 和 `Codex Skin.app` 即可卸载；图片副本在 `~/Library/Application Support/CodexBackground`，设置域为 `com.local.codex-background`。

## License

[MIT](LICENSE)。仓库及安装包不包含用户选择的背景图片、聊天记录和个人配置。

import PhotosUI
import SwiftUI
import UIKit

final class ViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: HomeView())
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        host.didMove(toParent: self)
    }
}

/// Glass capsule backing matching the keyboard's Liquid
/// Glass keys: iOS 26 glassEffect, older systems fall
/// back to ultra-thin material with a hairline stroke.
private struct GlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(),
                                in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule().stroke(
                        Color.primary.opacity(0.12),
                        lineWidth: 0.5))
        }
    }
}

// Home layout follows the WeChat IME home page: mint background,
// logo + name header, big group titles, two-column white cards
// (line icon, title, grey subtitle, chevron) pushing sub-pages.
private struct HomeView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var config = LLMConfig.load()
    @State private var testStatus = ""
    @State private var testing = false
    @State private var models: [String] = []
    @State private var fetchingModels = false
    @State private var modelStatus = ""
    @State private var testText = ""
    @State private var promptAlert: String?
    @State private var inputMode = Settings.inputMode
    @State private var shuangpinScheme = Settings.shuangpinScheme
    @State private var fuzzyPinyin = Settings.fuzzyPinyin
    @State private var quanpinLayout = Settings.quanpinLayout
    @State private var cloudCandidates = Settings.cloudCandidates
    @State private var localRerank = Settings.localRerank
    @State private var personalLearning = Settings.personalLearning
    @State private var personalWords: [(String, Int, Bool)] = []
    @State private var fallingLeaves = Settings.fallingLeaves
    @State private var leavesStyle = Settings.fallingLeavesStyle
    @State private var catPaw = Settings.catPaw
    @State private var catPawStyle = Settings.catPawStyle
    @State private var catPawMode = Settings.catPawMode
    @State private var keySoundChoice =
        Settings.keySoundChoice
    @State private var keySoundVolume =
        Settings.keySoundVolume
    @State private var requestStatus = ""
    @State private var dictionaries: [CloudDictionary] = []
    @State private var dictionaryStatus: [String: String] = [:]
    @State private var dictionaryBusy = false
    @State private var dictionaryMessage = ""
    @State private var dictionaryProgress: Double?
    @State private var dictionaryProgressText = ""
    @State private var dictionaryPaused = false
    @State private var dictionaryCatalogLoading = false
    @State private var dictionaryCatalogFetched = false
    /// Pack currently downloading/importing, for the
    /// per-row status and the pause button label.
    @State private var activeDictionaryID: String?
    /// Persisted unfinished downloads by pack id,
    /// refreshed on appear and on progress.
    @State private var dictionaryPending:
        [String: (paused: Bool, fraction: Double)] = [:]
    @State private var modelBusy = false
    @State private var modelMessage = ""
    // Background image + custom colours
    // (personalization). One preview image only,
    // dropped when the page disappears; one colour
    // picker sheet shared by all three targets.
    @State private var bgEnabled =
        Settings.keyboardBackgroundEnabled
    @State private var bgDim = Settings.keyboardBackgroundDim
    @State private var bgPreview: UIImage?
    @State private var bgMessage = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var colorPrimary = Settings.colorPrimaryHex
    @State private var colorCandidate =
        Settings.colorCandidateHex
    @State private var colorKey = Settings.colorKeyHex
    @State private var colorTarget: ColorTarget = .primary
    @State private var colorPickerShown = false
    @State private var keyboardTheme = Settings.keyboardTheme
    @State private var remoteThemes: [ThemeManifestEntry] = []
    @State private var downloadingTheme = ""
    @State private var themeMessage = ""
    @State private var themeCheckFailed = false
    @State private var themeCheckDone = false

    private enum ColorTarget: String, Identifiable {
        case primary, candidate, key
        var id: String { rawValue }
        var title: String {
            switch self {
            case .primary: return "拼音与首选词"
            case .candidate: return "其余候选词"
            case .key: return "按键字符"
            }
        }
    }

    private var pageBackground: Color {
        colorScheme == .dark
            ? Color(uiColor: .systemBackground)
            : Color(red: 0.90, green: 0.96, blue: 0.94)
    }

    private var cardBackground: Color {
        colorScheme == .dark
            ? Color(uiColor: .secondarySystemBackground)
            : .white
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header
                    groupTitle("设置")
                    LazyVGrid(columns: gridColumns, spacing: 14) {
                        NavigationLink {
                            inputModePage
                        } label: {
                            card(icon: "keyboard",
                                 title: "输入方式",
                                 subtitle: inputMode == "quanpin"
                                     ? (quanpinLayout == "nine_grid"
                                            ? "拼音 · 九宫格"
                                            : "拼音")
                                     : "双拼 · \(currentSchemeName)")
                        }
                        NavigationLink {
                            modelSettingsPage
                        } label: {
                            card(icon: "sparkles",
                                 title: "大模型设置",
                                 subtitle: modelSettingsSubtitle)
                        }
                        NavigationLink {
                            promptsPage
                        } label: {
                            card(icon: "text.bubble",
                                 title: "云端大模型提示词",
                                 subtitle: promptsCustomized
                                     ? "已自定义" : "默认")
                        }
                        NavigationLink {
                            dictionarySettingsPage
                        } label: {
                            card(icon: "books.vertical",
                                 title: "词库设置",
                                 subtitle: "词库、云端候选")
                        }
                        NavigationLink {
                            personalLearningPage
                        } label: {
                            card(icon: "person.text.rectangle",
                                 title: "个人学习",
                                 subtitle: personalLearning
                                     ? "记住你的常用词"
                                     : "已关闭")
                        }
                        NavigationLink {
                            personalizationPage
                        } label: {
                            card(icon: "paintpalette",
                                 title: "个性化设置",
                                 subtitle: "落叶、小猫、输入测试")
                        }
                        NavigationLink {
                            themePage
                        } label: {
                            card(icon: "swatchpalette",
                                 title: "主题",
                                 subtitle: keyboardTheme
                                     == "typewriter"
                                     ? "复古打字机" : "默认")
                        }
                        NavigationLink {
                            aboutPage
                        } label: {
                            card(icon: "info.circle",
                                 title: "关于",
                                 subtitle: "启用说明、功能清单")
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
            .background(pageBackground.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: config.enabled) { _ in save() }
            .onAppear {
                Settings.refresh()
                inputMode = Settings.inputMode
                shuangpinScheme = Settings.shuangpinScheme
                fuzzyPinyin = Settings.fuzzyPinyin
                quanpinLayout = Settings.quanpinLayout
                localRerank = Settings.localRerank
                keyboardTheme = Settings.keyboardTheme
                if config.associationPrompt.isEmpty {
                    config.associationPrompt =
                        LLMClient.defaultAssociationPrompt
                }
                if config.correctionPrompt.isEmpty {
                    config.correctionPrompt =
                        LLMClient.defaultCorrectionPrompt
                }
                if config.sentencePrompt.isEmpty {
                    config.sentencePrompt = LLMClient.defaultSentencePrompt
                }
            }
            .onDisappear { save() }
        }
    }

    private var gridColumns: [GridItem] {
        [GridItem(.flexible(), spacing: 14),
         GridItem(.flexible(), spacing: 14)]
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image("Logo")
                .resizable()
                .scaledToFill()
                .frame(width: 52, height: 52)
                .clipShape(Circle())
            Text("自然双拼")
                .font(.title2.bold())
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(.top, 8)
    }

    private func groupTitle(_ text: String) -> some View {
        Text(text)
            .font(.title3.bold())
            .foregroundStyle(.primary)
    }

    private func card(icon: String, title: String,
                      subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.primary)
                .frame(height: 32, alignment: .leading)
            HStack(spacing: 4) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .padding(18)
        .background(cardBackground,
                    in: RoundedRectangle(cornerRadius: 20))
    }

    /// Shuangpin schemes, data-driven: adding 微软/小鹤
    /// later is one entry here plus engine support; the
    /// picker UI below renders whatever this lists.
    private struct ShuangpinScheme: Identifiable {
        let id: String
        let name: String
        let subtitle: String
    }

    private var shuangpinSchemes: [ShuangpinScheme] {
        [ShuangpinScheme(id: "natural", name: "自然码",
                         subtitle: "当前唯一支持的双拼方案")]
    }

    private var currentSchemeName: String {
        shuangpinSchemes.first { $0.id == shuangpinScheme }?
            .name ?? "自然码"
    }

    /// 输入方式页：拼音 / 双拼两个大方块。点方块
    /// 本体只切换输入方式不跳转；只有点方块右下
    /// 带箭头的「模糊音 ›」/「方案 ›」区域才进
    /// 下一级设置（防冒泡：箭头是独立的
    /// NavigationLink 热区，盖在方块按钮之上）。
    private var inputModePage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack(spacing: 14) {
                    inputModeChoice(
                        mode: "quanpin",
                        icon: "textformat.abc",
                        title: "拼音",
                        subtitle: quanpinLayout == "nine_grid"
                            ? "九宫格 · 全拼 · 简拼"
                            : "全拼 · 简拼 · 混输",
                        arrowTitle: "配置") {
                            quanpinConfigPage
                        }
                    inputModeChoice(
                        mode: "shuangpin",
                        icon: "keyboard",
                        title: "双拼",
                        subtitle: currentSchemeName,
                        arrowTitle: "方案") {
                            shuangpinSchemePage
                        }
                }
                Text("点方块切换输入方式；点右下角「配置 / 方案」进对应设置。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background(pageBackground.ignoresSafeArea())
        .navigationTitle("输入方式")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            Settings.refresh()
            inputMode = Settings.inputMode
            shuangpinScheme = Settings.shuangpinScheme
            quanpinLayout = Settings.quanpinLayout
        }
    }

    private func inputModeChoice<Destination: View>(
        mode: String, icon: String, title: String,
        subtitle: String, arrowTitle: String,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Button {
                inputMode = mode
                Settings.inputMode = mode
            } label: {
                inputModeBlock(
                    icon: icon, title: title,
                    subtitle: subtitle,
                    selected: inputMode == mode,
                    chevron: false)
            }
            .buttonStyle(.plain)
            NavigationLink {
                destination()
            } label: {
                HStack(spacing: 2) {
                    Text(arrowTitle)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .frame(minWidth: 76, minHeight: 44)
                .modifier(GlassCapsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(10)
        }
    }

    /// 模糊音 options, data-driven like the shuangpin
    /// schemes: id is the Settings.fuzzyPinyin key the
    /// quanpin engine reads.
    private struct FuzzyOption: Identifiable {
        let id: String
        let name: String
        let subtitle: String
    }

    private var fuzzyOptions: [FuzzyOption] {
        [
            FuzzyOption(id: "zh_z", name: "zh / z",
                        subtitle: "平翘舌：知道 zidao 也能出"),
            FuzzyOption(id: "ch_c", name: "ch / c",
                        subtitle: "平翘舌：吃饭 cifan 也能出"),
            FuzzyOption(id: "sh_s", name: "sh / s",
                        subtitle: "平翘舌：手机 souji 也能出"),
            FuzzyOption(id: "an_ang", name: "an / ang",
                        subtitle: "前后鼻音：南方 nangfang 也能出"),
            FuzzyOption(id: "en_eng", name: "en / eng",
                        subtitle: "前后鼻音：认真 rengzhen 也能出"),
            FuzzyOption(id: "in_ing", name: "in / ing",
                        subtitle: "前后鼻音：星星 xinxin 不分"),
            FuzzyOption(id: "l_n", name: "l / n",
                        subtitle: "蓝天 nantian 也能出"),
            FuzzyOption(id: "f_h", name: "f / h",
                        subtitle: "附近 hujin 也能出"),
            FuzzyOption(id: "r_l", name: "r / l",
                        subtitle: "如果 luguo 也能出"),
        ]
    }

    /// 拼音配置：键盘布局（全键盘 / 九宫格）+
    /// 模糊音九项。九宫格只属于拼音，双拼始终
    /// 全键盘，方案页不动。
    private var quanpinConfigPage: some View {
        Form {
            Section {
                Picker("键盘布局", selection: Binding(
                    get: { quanpinLayout },
                    set: { layout in
                        quanpinLayout = layout
                        Settings.quanpinLayout = layout
                        // Picking a layout here is picking
                        // 拼音: without this, a stored
                        // 双拼 mode silently vetoes the
                        // nine-grid in the keyboard.
                        inputMode = "quanpin"
                        Settings.inputMode = "quanpin"
                    })) {
                    Text("全键盘").tag("full")
                    Text("九宫格").tag("nine_grid")
                }
                .pickerStyle(.segmented)
            } header: {
                Text("键盘布局")
            } footer: {
                Text("九宫格只对拼音生效：数字键打全拼和简拼，英文自动切回全键盘。双拼始终全键盘。")
            }
            Section {
                ForEach(fuzzyOptions) { option in
                    Toggle(isOn: Binding(
                        get: { fuzzyPinyin.contains(option.id) },
                        set: { on in
                            if on {
                                fuzzyPinyin.insert(option.id)
                            } else {
                                fuzzyPinyin.remove(option.id)
                            }
                            Settings.fuzzyPinyin = fuzzyPinyin
                            // The bridge reads the fuzzy
                            // mask per query; no schema
                            // regeneration or recompile.
                        })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.name)
                            Text(option.subtitle)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("模糊音")
            } footer: {
                Text("默认全关。开启后整词、混输和未打完的尾巴都按模糊音匹配；简拼首字母本来就不分 zh/ch/sh 与 z/c/s，不受这里影响。")
            }
        }
        .navigationTitle("配置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // Entering the config page means 拼音.
            // Refresh first: refreshing after the
            // write could reload a stale suite value
            // over it in the cache.
            Settings.refresh()
            inputMode = "quanpin"
            Settings.inputMode = "quanpin"
            fuzzyPinyin = Settings.fuzzyPinyin
            quanpinLayout = Settings.quanpinLayout
        }
    }

    private func inputModeBlock(icon: String, title: String,
                                subtitle: String,
                                selected: Bool,
                                chevron: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: icon)
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.primary)
                Spacer()
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(.green)
                }
            }
            .frame(height: 32)
            HStack(spacing: 4) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                if chevron {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 132,
               alignment: .topLeading)
        .padding(18)
        .background(cardBackground,
                    in: RoundedRectangle(cornerRadius: 20))
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(selected ? Color.green : Color.clear,
                        lineWidth: 2))
    }

    private var shuangpinSchemePage: some View {
        Form {
            Section {
                Picker("双拼方案", selection: Binding(
                    get: { shuangpinScheme },
                    set: { scheme in
                        shuangpinScheme = scheme
                        Settings.shuangpinScheme = scheme
                        inputMode = "shuangpin"
                        Settings.inputMode = "shuangpin"
                    })) {
                    ForEach(shuangpinSchemes) { scheme in
                        Text(scheme.name).tag(scheme.id)
                    }
                }
                .pickerStyle(.menu)
            } header: {
                Text("双拼方案")
            } footer: {
                Text("当前唯一支持自然码。更多方案（微软、小鹤等）后续支持，选方案即切换到双拼输入。")
            }
        }
        .navigationTitle("双拼方案")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // Entering the scheme page means 双拼： select
            // it even if the user only came to look.
            inputMode = "shuangpin"
            Settings.inputMode = "shuangpin"
            Settings.refresh()
            shuangpinScheme = Settings.shuangpinScheme
        }
    }

    private var localModelSubtitle: String {
        ModelInstaller.isANEInstalled
            ? "已安装 · 重排\(localRerank ? "开" : "关")"
            : "未下载"
    }

    private var llmSubtitle: String {
        guard config.enabled else { return "未开启" }
        return config.model.isEmpty
            ? "已开启" : "已开启 · \(config.model)"
    }

    private var modelSettingsSubtitle: String {
        "云端\(config.enabled ? "已开启" : "未开启")"
            + " · 本地\(localModelSubtitle)"
    }

    /// 大模型设置：首页一级入口，里面分云端大模型
    /// 与本地大模型两个入口。
    private var modelSettingsPage: some View {
        Form {
            Section {
                NavigationLink {
                    llmPage
                } label: {
                    HStack {
                        Label("云端大模型",
                              systemImage: "sparkles")
                        Spacer()
                        Text(llmSubtitle)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                NavigationLink {
                    localModelPage
                } label: {
                    HStack {
                        Label("本地大模型",
                              systemImage: "cpu")
                        Spacer()
                        Text(localModelSubtitle)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("大模型设置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            Settings.refresh()
            localRerank = Settings.localRerank
        }
    }

    // MARK: - Sub-pages (existing forms, unchanged logic)

    private var llmPage: some View {
        Form {
            Section {
                Toggle("云端大模型联想", isOn: $config.enabled)
                if config.enabled {
                    TextField("接口地址，如 https://api.deepseek.com/v1",
                              text: $config.baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField("API Key", text: $config.apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if models.isEmpty {
                        HStack {
                            Text("模型")
                            Spacer()
                            Text(config.model.isEmpty ? "未选择" : config.model)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Picker("模型", selection: $config.model) {
                            ForEach(models, id: \.self) { model in
                                Text(model).tag(model)
                            }
                        }
                        .onChange(of: config.model) { _ in save() }
                    }
                    Button {
                        save()
                        fetchModels()
                    } label: {
                        if fetchingModels {
                            ProgressView()
                        } else {
                            Text("获取模型列表")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(fetchingModels)
                    if !modelStatus.isEmpty {
                        Text(modelStatus)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        save()
                        testConnection()
                    } label: {
                        if testing {
                            ProgressView()
                        } else {
                            Text("保存并测试连接")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(testing)
                    if !testStatus.isEmpty {
                        Text(testStatus)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("开启后配置接口地址、Key 和模型，候选栏会出模型预测的下个词。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("云端大模型")
            } footer: {
                Text("上屏一个词后，键盘会把光标前最近一小段文字发给云端模型，候选栏出它预测的下个词。只发当前上下文，不发剪贴板。配置保存在本机，键盘通过 App Group 读取。")
            }
        }
        .navigationTitle("云端大模型")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { save() }
    }

    private var promptsPage: some View {
        Form {
            Section {
                promptEditor("联想提示词", text: $config.associationPrompt)
                promptEditor("纠错提示词", text: $config.correctionPrompt)
                promptEditor("整句提示词", text: $config.sentencePrompt)
                Button("保存提示词") {
                    let prompts = [config.associationPrompt,
                                   config.correctionPrompt,
                                   config.sentencePrompt]
                    if prompts.contains(where: {
                        $0.trimmingCharacters(
                            in: .whitespacesAndNewlines).isEmpty
                    }) {
                        promptAlert = "保存失败：提示词不能为空。"
                    } else {
                        save()
                        promptAlert = "已保存，键盘通过 App Group 读取。"
                    }
                }
                .buttonStyle(.borderedProminent)
                Button("恢复默认提示词") {
                    config.associationPrompt =
                        LLMClient.defaultAssociationPrompt
                    config.correctionPrompt =
                        LLMClient.defaultCorrectionPrompt
                    config.sentencePrompt =
                        LLMClient.defaultSentencePrompt
                    save()
                    promptAlert = "已恢复默认并保存。"
                }
                .foregroundStyle(.secondary)
            } header: {
                Text("云端大模型提示词")
            } footer: {
                Text("改完保存即可，调优不用更新 App。输出格式的硬性限定内置在键盘里，改提示词不会破坏它。")
            }
        }
        .navigationTitle("云端大模型提示词")
        .navigationBarTitleDisplayMode(.inline)
        .alert("提示", isPresented: Binding(
                get: { promptAlert != nil },
                set: { if !$0 { promptAlert = nil } })) {
                Button("确定", role: .cancel) { promptAlert = nil }
            } message: {
                Text(promptAlert ?? "")
            }
    }

    /// 词库设置：候选在第一位（只剩云端词库候选，
    /// 本地模型重排已挪到本地大模型页）；词库
    /// Section 只留词库内容，大模型相关全部挪到
    /// 大模型设置里的本地大模型页。
    private var dictionarySettingsPage: some View {
        Form {
            Section {
                Toggle("云端词库候选", isOn: $cloudCandidates)
                    .onChange(of: cloudCandidates) { value in
                        Settings.cloudCandidates = value
                    }
            } header: {
                Text("候选")
            } footer: {
                Text("云端候选只发送当前拼音码。")
            }
            Section {
                if SharedContainer.isAvailable {
                    Button(dictionaryUpdateButtonTitle) {
                        checkDictionaryUpdates()
                    }
                    .disabled(dictionaryBusy)
                    if !dictionaryMessage.isEmpty {
                        Text(dictionaryProgressText.isEmpty
                            ? dictionaryMessage
                            : "\(dictionaryMessage) \(dictionaryProgressText)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if dictionaries.isEmpty {
                        Text(dictionaryCatalogLoading
                            ? "正在获取词库目录…"
                            : "词库目录还没拉到，点上面更新词库重试")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(dictionaries, id: \.id) { dictionary in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(dictionary.name)
                                Text(dictionaryRowSubtitle(dictionary))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let fraction =
                                dictionaryDownloadFraction(
                                    dictionary) {
                                dictionaryProgressButton(
                                    dictionary,
                                    fraction: fraction)
                            } else {
                                if dictionaryRowState(dictionary)
                                    == "已是最新" {
                                    Image(systemName:
                                        "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                }
                                Text(dictionaryRowState(
                                    dictionary))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    // No App Group container: files still live
                    // in the keyboard, so fall back to the
                    // pending-request flags.
                    Button("更新词库") {
                        Settings.pendingDictionaryUpdate = true
                        requestStatus = "已记录，下次打开键盘时自动检查并导入"
                    }
                }
            } header: {
                Text("词库")
            } footer: {
                Text(SharedContainer.isAvailable
                    ? "词库保存在共享容器里，这里更新完键盘下次打开自动生效。"
                    : "共享容器不可用，词库保存在键盘里，这里点完下次打开键盘自动执行。")
            }
            Section {
                Button("从剪贴板批量导入到剪贴板历史（每行一条）") {
                    let text = UIPasteboard.general.string ?? ""
                    let separator = text.contains("\n---\n")
                        ? "\n---\n" : "\n"
                    let lines = text.components(separatedBy: separator)
                        .map { $0.trimmingCharacters(
                            in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    if lines.isEmpty {
                        requestStatus = "剪贴板是空的"
                    } else {
                        Settings.pendingBulkImport = lines
                        requestStatus = "已记录 \(lines.count) 条，下次打开键盘时导入"
                    }
                }
                if !requestStatus.isEmpty {
                    Text(requestStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("词库设置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            Settings.refresh()
            inputMode = Settings.inputMode
            cloudCandidates = Settings.cloudCandidates
            restoreDictionaryDownloadState()
            loadDictionaryCatalogIfNeeded()
        }
    }

    private var dictionaryUpdateButtonTitle: String {
        if dictionaryBusy { return "词库更新中…" }
        guard !dictionaries.isEmpty else { return "更新词库" }
        let pending = pendingDictionaries(dictionaries).count
        return pending > 0
            ? "更新词库（\(pending) 个待更新）"
            : "词库已是最新，重新检查"
    }

    /// List every manifest pack as soon as the page
    /// opens -- rows used to appear only after tapping
    /// 更新词库, so a restored download showed one
    /// global progress line and no per-pack state.
    /// Listing only; importing still starts from the
    /// update button (or the resumed chain).
    private func loadDictionaryCatalogIfNeeded() {
        if dictionaries.isEmpty {
            dictionaries = Engine.shared.cachedCatalog()
        }
        refreshDictionaryPending()
        guard !dictionaryCatalogFetched,
              !dictionaryCatalogLoading,
              SharedContainer.isAvailable
        else { return }
        dictionaryCatalogLoading = true
        dictionaryCatalogFetched = true
        Engine.shared.fetchCatalog { result in
            dictionaryCatalogLoading = false
            switch result {
            case .success(let catalog):
                dictionaries = catalog
                refreshDictionaryPending()
            case .failure(let error):
                if dictionaries.isEmpty {
                    dictionaryMessage =
                        "获取词库目录失败：\(error.localizedDescription)，点更新词库重试"
                }
            }
        }
    }

    private func refreshDictionaryPending() {
        var pending: [String: (paused: Bool,
                                fraction: Double)] = [:]
        for info in Engine.shared.pendingDownloadInfos() {
            guard let pack = dictionaries.first(
                where: { $0.url == info.url })
            else { continue }
            let fraction = info.total > 0
                ? Double(info.received) / Double(info.total)
                : 0
            pending[pack.id] = (info.paused, fraction)
            if activeDictionaryID == nil {
                activeDictionaryID = pack.id
            }
        }
        dictionaryPending = pending
    }

    /// After a kill/relaunch the download chain resumes
    /// on its own (Engine.resumeBackgroundDownloads);
    /// the page must show that instead of a blank state
    /// that looks like the progress was lost. Progress
    /// comes from the persisted part file, live updates
    /// from the downloader observer.
    private func restoreDictionaryDownloadState() {
        Engine.shared.dictionaryProgressHandler = {
            fraction, received, total in
            dictionaryBusy = true
            dictionaryProgress = fraction
            dictionaryProgressText = total > 0
                ? String(
                    format: "%.0f%% · %.1f/%.1f MB",
                    fraction * 100,
                    Double(received) / 1_048_576,
                    Double(total) / 1_048_576)
                : String(
                    format: "下载中 · %.1f MB",
                    Double(received) / 1_048_576)
            dictionaryPaused =
                Engine.shared.dictionaryDownloadPaused
            refreshDictionaryPending()
            if fraction >= 1 {
                dictionaryMessage = "下载完成，正在导入…"
                if let id = activeDictionaryID {
                    dictionaryStatus[id] = "导入中…"
                }
            }
        }
        guard !dictionaryBusy,
              let info = Engine.shared
                  .pendingDownloadInfo()
        else { return }
        dictionaryBusy = true
        dictionaryPaused = info.paused
        let fraction = info.total > 0
            ? min(0.999,
                  Double(info.received) / Double(info.total))
            : 0
        dictionaryProgress = fraction
        dictionaryProgressText = info.total > 0
            ? String(
                format: "%.0f%% · %.1f/%.1f MB",
                fraction * 100,
                Double(info.received) / 1_048_576,
                Double(info.total) / 1_048_576)
            : String(
                format: "下载中 · %.1f MB",
                Double(info.received) / 1_048_576)
        dictionaryMessage = info.paused
            ? "下载已暂停，进度已保存"
            : "正在后台下载，退出 App 也会继续"
    }

    /// 本地大模型：大模型设置里的入口——
    /// 本地模型重排开关、本地大模型下载。语法模型
    /// 随词库包走（词库设置），不在这里。
    private var localModelPage: some View {
        Form {
            Section {
                Toggle("本地模型重排", isOn: $localRerank)
                    .onChange(of: localRerank) { value in
                        Settings.localRerank = value
                    }
                if SharedContainer.isAvailable {
                    Button(modelButtonTitle) {
                        installModel()
                    }
                    .disabled(modelBusy)
                    if !modelMessage.isEmpty {
                        Text(modelMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Text("语法模型（万象 RIME-LMDG，CC BY 4.0）随词库包在「词库设置」里更新，约340MB，建议 Wi-Fi 下下载；没装语法模型键盘照常打字，只是整句排序少一份语法分。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Button("下载 / 更新本地大模型（约23MB）") {
                        Settings.pendingModelDownload = true
                        requestStatus = "已记录，下次打开键盘时自动下载"
                    }
                    if !requestStatus.isEmpty {
                        Text(requestStatus)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("本地大模型")
            } footer: {
                Text(SharedContainer.isAvailable
                    ? "本地重排不发送任何数据。模型保存在共享容器里，这里更新完键盘下次打开自动生效。"
                    : "本地重排不发送任何数据。共享容器不可用，模型保存在键盘里，这里点完下次打开键盘自动执行。")
            }
        }
        .navigationTitle("本地大模型")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            Settings.refresh()
            localRerank = Settings.localRerank
        }
    }

    /// 个人学习独立栏目：开关、已学词、清空。
    /// 从个性化页拆出，避免和外观混在一起吓人。
    private var personalLearningPage: some View {
        Form {
            Section {
                Toggle("个人学习", isOn: $personalLearning)
                    .onChange(of: personalLearning) { value in
                        Settings.personalLearning = value
                    }
                if !personalWords.isEmpty {
                    ForEach(Array(personalWords.prefix(50)
                        .enumerated()), id: \.offset) { _, word in
                        HStack {
                            Text(word.0)
                            Spacer()
                            Text(word.2 ? "已进词库" : "\(word.1)/3")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { offsets in
                        for i in offsets {
                            PersonalLearning.remove(
                                personalWords[i].0)
                        }
                        personalWords =
                            PersonalLearning.entries()
                    }
                    Button("清空个人学习", role: .destructive) {
                        PersonalLearning.clear()
                        personalWords = []
                    }
                }
            } header: {
                Text("个人学习")
            } footer: {
                Text("只记住你常用的词，让它们排得更靠前。内容只存在这台手机上，不上传；密码、验证码这类不会记。随时可以关掉或清空。")
            }
            .onAppear {
                personalLearning = Settings.personalLearning
                personalWords = PersonalLearning.entries()
            }
        }
        .navigationTitle("个人学习")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 主题页（与个性化同级）：卡片预览图点选切换，
    /// 写 Settings.keyboardTheme，键盘下次弹出时
    /// applyAppearanceSetting 生效。预览是 SwiftUI
    /// 现画的迷你键盘，不存图片资源。
    private var themePage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                LazyVGrid(columns: [
                    GridItem(.flexible(), spacing: 12),
                    GridItem(.flexible(), spacing: 12),
                ], spacing: 12) {
                    themeCard(id: "default", title: "默认",
                              subtitle: "液态玻璃键帽")
                    // Built-in card still carries its
                    // remote entry: without it tapping
                    // never downloaded a re-pushed pack
                    // (2026-12-30 device: push v4, no
                    // change -- entry was nil here and
                    // the remote row was filtered out).
                    themeCard(id: "typewriter",
                              title: "复古打字机",
                              subtitle: "圆键帽 · 连杆 · 日夜跟随系统",
                              entry: remoteThemes.first {
                                  $0.id == "typewriter"
                              })
                    themeCard(id: "christmas",
                              title: "圣诞",
                              subtitle: "积雪 · 彩灯 · 圣诞帽",
                              entry: remoteThemes.first {
                                  $0.id == "christmas"
                              })
                    ForEach(remoteThemes.filter {
                        $0.id != "default"
                            && $0.id != "typewriter"
                            && $0.id != "christmas"
                    }) { entry in
                        themeCard(
                            id: entry.id, title: entry.name,
                            subtitle: entry.description
                                ?? "云端主题",
                            entry: entry)
                    }
                }
                if !themeMessage.isEmpty {
                    Text(themeMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Text("点卡片使用主题，点卡片下面的按钮下载或更新。切换、更新后重新弹出键盘生效；主题推送不用更新 App。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
        }
        .refreshable {
            // Pull to re-check pushed themes
            // (user 2027-01-01).
            fetchRemoteThemes()
            try? await Task.sleep(
                nanoseconds: 800_000_000)
        }
        .background(pageBackground.ignoresSafeArea())
        .navigationTitle("主题")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            Settings.refresh()
            keyboardTheme = Settings.keyboardTheme
            fetchRemoteThemes()
        }
    }

    /// Theme packs ride the dictionary manifest
    /// (kind theme-pack): listing + download here,
    /// keyboard reads the installed JSON.
    private func fetchRemoteThemes() {
        var request = URLRequest(url: Engine.catalogURL)
        request.cachePolicy =
            .reloadIgnoringLocalCacheData
        themeCheckFailed = false
        themeCheckDone = false
        URLSession.shared.dataTask(with: request) {
            data, _, _ in
            let entries = data.map {
                ThemeStore.decodeManifest($0)
            } ?? []
            DispatchQueue.main.async {
                remoteThemes = entries
                // No auto-download (user 2026-12-30):
                // the card button is the download /
                // update action, tapped explicitly.
                themeCheckDone = true
                themeCheckFailed = entries.isEmpty
                if themeCheckFailed {
                    themeMessage =
                        "更新没查到，点按钮重试。"
                }
            }
        }.resume()
    }

    private func selectTheme(
        id: String, entry: ThemeManifestEntry?
    ) {
        // Selecting never downloads: a remote theme
        // that is not installed yet points at its
        // download button (user 2026-12-30). The
        // built-in typewriter works without a pack.
        if let entry,
           ThemeStore.builtInPack(id: id) == nil,
           id != "typewriter",
           ThemeStore.load(id: id) == nil {
            themeMessage =
                "先点「下载」装好\(entry.name)，再点卡片使用。"
            return
        }
        themeMessage = keyboardTheme == id
            ? "使用中，重新弹出键盘生效。"
            : "已切换，重新弹出键盘生效。"
        keyboardTheme = id
        Settings.keyboardTheme = id
    }

    /// Explicit download / update button action.
    /// Downloading does not switch themes; updating
    /// the theme in use takes effect on next pop-up.
    private func downloadTheme(
        _ entry: ThemeManifestEntry
    ) {
        guard downloadingTheme.isEmpty else { return }
        guard let url = URL(string: entry.url) else {
            themeMessage = "主题地址不对，稍后再试。"
            return
        }
        let updating =
            ThemeStore.loadInstalled(id: entry.id) != nil
        downloadingTheme = entry.id
        themeMessage = updating
            ? "正在更新\(entry.name)…"
            : "正在下载\(entry.name)…"
        var request = URLRequest(url: url)
        request.cachePolicy =
            .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: request) {
            data, _, _ in
            DispatchQueue.main.async {
                downloadingTheme = ""
                if let data,
                   ThemeStore.install(
                       data: data, entry: entry)
                       != nil {
                    themeMessage =
                        keyboardTheme == entry.id
                        ? "已更新到 \(entry.version)，重新弹出键盘生效。"
                        : "已下载 \(entry.version)，点卡片使用。"
                } else {
                    themeMessage =
                        "主题下载失败，检查网络后重试。"
                }
            }
        }.resume()
    }

    private func themeCard(id: String, title: String,
                           subtitle: String,
                           entry: ThemeManifestEntry? = nil)
        -> some View {
        let selected = keyboardTheme == id
        let installed = entry.flatMap {
            ThemeStore.loadInstalled(id: $0.id)?.version
        }
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                selectTheme(id: id, entry: entry)
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    themePreview(
                        typewriter: id == "typewriter",
                        entry: entry)
                    HStack {
                        VStack(alignment: .leading,
                               spacing: 2) {
                            Text(title)
                                .font(.subheadline
                                    .weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(
                                    .secondary)
                            Text(entry.map { entry in
                                installed == nil
                                    ? "未下载"
                                    : installed
                                        == entry.version
                                        ? "已装 \(entry.version)"
                                        : "可更新到 \(entry.version)"
                            } ?? "内置")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if selected {
                            Image(systemName:
                                "checkmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.green)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            themeActionButton(id: id, entry: entry,
                              installed: installed,
                              selected: selected)
        }
        .padding(10)
        .background(cardBackground,
                    in: RoundedRectangle(cornerRadius: 20))
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(selected ? Color.green
                            : Color.primary.opacity(0.08),
                        lineWidth: selected ? 2 : 0.5))
    }

    /// The explicit download / update button under
    /// each card (user 2026-12-30: 点击下载、点击
    /// 更新, no silent auto-download). Default is
    /// built in, so its button just selects.
    private func themeActionButton(
        id: String, entry: ThemeManifestEntry?,
        installed: String?, selected: Bool
    ) -> some View {
        let busy = downloadingTheme == id
        let title: String
        let enabled: Bool
        if entry == nil, id != "default" {
            // Built-in theme with no remote entry
            // (e.g. christmas not in manifest):
            // once the check lands it is simply
            // the latest -- never spin forever.
            if !themeCheckDone {
                title = "检查更新中…"
                enabled = false
            } else if themeCheckFailed {
                title = "检查更新（重试）"
                enabled = true
            } else {
                title = "已是最新"
                enabled = false
            }
        } else if let entry {
            if busy {
                title = installed == nil
                    ? "下载中…" : "更新中…"
                enabled = false
            } else if installed == nil {
                title = "下载"
                enabled = downloadingTheme.isEmpty
            } else if installed != entry.version {
                title = "更新"
                enabled = downloadingTheme.isEmpty
            } else {
                title = "已是最新"
                enabled = false
            }
        } else {
            title = selected ? "使用中" : "使用"
            enabled = !selected
        }
        return Button(title) {
            if let entry {
                downloadTheme(entry)
            } else if id == "default" {
                selectTheme(id: id, entry: nil)
            } else {
                fetchRemoteThemes()
            }
        }
        .font(.subheadline.weight(.semibold))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .background(enabled
            ? Color.accentColor
            : Color.secondary.opacity(0.18),
            in: Capsule())
        .foregroundStyle(enabled
            ? Color.white : Color.secondary)
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    /// Mini keyboard preview drawn per theme: glass
    /// rounded rects vs cream round caps with metal
    /// rings, levers and a red delete key.
    private func themePreview(
        typewriter: Bool,
        entry: ThemeManifestEntry? = nil
    ) -> some View {
        let rows = [["Q", "W", "E", "R", "T", "Y"],
                    ["A", "S", "D", "F", "G", "H"],
                    ["Z", "X", "C", "V", "B", "⌫"]]
        return VStack(spacing: typewriter ? 6 : 4) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(row, id: \.self) { key in
                        previewKey(key, typewriter: typewriter)
                    }
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(
            typewriter
                ? (entry?.previewBody.flatMap {
                        ThemePack.rgb($0)
                    }.map {
                        Color(red: $0.0, green: $0.1,
                              blue: $0.2)
                    } ?? (colorScheme == .dark
                    ? Color(red: 0.115, green: 0.093,
                            blue: 0.075)
                    : Color(red: 0.914, green: 0.867,
                            blue: 0.769)))
                : (colorScheme == .dark
                    ? Color(white: 0.12)
                    : Color(white: 0.92)),
            in: RoundedRectangle(cornerRadius: 16))
    }

    private func previewKey(_ key: String,
                            typewriter: Bool) -> some View {
        let isDelete = key == "⌫"
        return VStack(spacing: 1) {
            if typewriter {
                Rectangle()
                    .fill(colorScheme == .dark
                        ? Color(red: 0.76, green: 0.68,
                                blue: 0.53)
                        : Color(red: 0.20, green: 0.19,
                                blue: 0.18))
                    .frame(width: 2, height: 6)
            }
            Text(key)
                .font(typewriter
                    ? .system(size: 11, design: .serif)
                    : .system(size: 11))
                .foregroundStyle(
                    typewriter && isDelete ? .white
                    : typewriter
                        ? Color(red: 0.91, green: 0.885,
                                blue: 0.82)
                        : .primary)
                .frame(width: 21, height: 21)
                .background(
                    typewriter
                        ? (isDelete
                            ? (colorScheme == .dark
                                ? Color(red: 0.63, green: 0.145,
                                        blue: 0.12)
                                : Color(red: 0.72, green: 0.16,
                                        blue: 0.13))
                            : Color(white: 0.08))
                        : (colorScheme == .dark
                            ? Color(white: 0.25)
                            : .white),
                    in: typewriter
                        ? AnyShape(Circle())
                        : AnyShape(RoundedRectangle(
                            cornerRadius: 8)))
                .overlay(
                    typewriter
                        ? AnyView(Circle().stroke(
                            colorScheme == .dark
                                ? Color(white: 0.62)
                                : Color(white: 0.42),
                            lineWidth: 1.8))
                        : AnyView(EmptyView()))
        }
    }

    /// 个性化设置：外观（落叶/小猫）、背景图、颜色、
    /// 输入测试。背景图选图即降采样存共享容器
    /// （KeyboardBackground），原图不落盘不常驻；
    /// 三色共用一个色盘 sheet，切换目标只换绑定。
    private var personalizationPage: some View {
        Form {
            Section {
                Toggle("落叶效果", isOn: $fallingLeaves)
                    .onChange(of: fallingLeaves) { value in
                        Settings.fallingLeaves = value
                    }
                if fallingLeaves {
                    Picker("样式", selection: $leavesStyle) {
                        Text("枫叶").tag("maple")
                        Text("银杏").tag("ginkgo")
                        Text("樱花").tag("sakura")
                        Text("雪花").tag("snow")
                        Text("柳叶").tag("willow")
                        Text("混合").tag("mixed")
                    }
                    .onChange(of: leavesStyle) { value in
                        Settings.fallingLeavesStyle = value
                    }
                }
                Picker("按键声音",
                       selection: $keySoundChoice) {
                    Text("跟随主题").tag("theme")
                    Text("球头咔哒").tag("typeball")
                    Text("打字机敲击").tag("typewriter")
                    Text("圣诞铃铛").tag("bell")
                    Text("关闭").tag("off")
                }
                .onChange(of: keySoundChoice) { value in
                    Settings.keySoundChoice = value
                }
                HStack {
                    Text("按键音量")
                    Slider(value: $keySoundVolume,
                           in: 0...1)
                        .onChange(of: keySoundVolume) {
                            value in
                            Settings.keySoundVolume = value
                        }
                    Text("\(Int(keySoundVolume * 100))%")
                        .foregroundStyle(.secondary)
                        .frame(width: 44,
                               alignment: .trailing)
                }
                Toggle("小猫拍键", isOn: $catPaw)
                    .onChange(of: catPaw) { value in
                        Settings.catPaw = value
                    }
                if catPaw {
                    Picker("猫的形象", selection: $catPawStyle) {
                        Text("橘猫").tag("orange")
                        Text("黑猫").tag("black")
                        Text("白猫").tag("white")
                        Text("三花").tag("calico")
                        Text("灰猫").tag("gray")
                        Text("随机").tag("random")
                    }
                    .onChange(of: catPawStyle) { value in
                        Settings.catPawStyle = value
                    }
                    Picker("小猫动作", selection: $catPawMode) {
                        Text("伸手拍键").tag("pat")
                        Text("举牌").tag("sign")
                    }
                    .onChange(of: catPawMode) { value in
                        Settings.catPawMode = value
                    }
                }
            } header: {
                Text("外观")
            } footer: {
                Text("键盘高度和震动强度在键盘齿轮里调。小猫趴在键盘顶边，你按哪个键它就伸爪子拍哪个键。")
            }
            Section {
                if let bgPreview {
                    Image(uiImage: bgPreview)
                        .resizable()
                        .scaledToFill()
                        .frame(height: 120)
                        .clipped()
                        .clipShape(RoundedRectangle(
                            cornerRadius: 12))
                }
                PhotosPicker(
                    selection: $photoItem,
                    matching: .images) {
                    Text(bgEnabled ? "更换背景图" : "选择背景图")
                }
                if bgEnabled {
                    HStack {
                        Text("遮罩强度")
                        Slider(value: $bgDim, in: 0...0.6)
                            .onChange(of: bgDim) { value in
                                Settings
                                    .keyboardBackgroundDim = value
                            }
                    }
                    Button("清空背景图", role: .destructive) {
                        KeyboardBackground.clear()
                        Settings.keyboardBackgroundEnabled = false
                        bgEnabled = false
                        bgPreview = nil
                        bgMessage = "已清空，键盘恢复默认玻璃效果"
                    }
                }
                if !bgMessage.isEmpty {
                    Text(bgMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("背景图")
            } footer: {
                Text("图片会先缩小到键盘显示尺寸再保存，原图不保存。有背景图时按键玻璃变薄、背景更清楚；清空后恢复默认玻璃。")
            }
            Section {
                colorRow(.primary, hex: colorPrimary,
                         fallback: .green)
                colorRow(.candidate, hex: colorCandidate,
                         fallback: .primary)
                colorRow(.key, hex: colorKey,
                         fallback: .primary)
                if colorPrimary != nil || colorCandidate != nil
                    || colorKey != nil {
                    Button("全部恢复默认颜色") {
                        setColor(nil, for: .primary)
                        setColor(nil, for: .candidate)
                        setColor(nil, for: .key)
                    }
                }
            } header: {
                Text("颜色")
            } footer: {
                Text("拼音串和候选栏第一个词同色；联想词归其余候选词色，绿/黄/蓝来源小标记不变。默认色随深浅模式，自定义色固定。")
            }
            Section("输入测试") {
                TextField("点这里测试输入", text: $testText)
            }
        }
        .navigationTitle("个性化设置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            Settings.refresh()
            fallingLeaves = Settings.fallingLeaves
            leavesStyle = Settings.fallingLeavesStyle
            catPaw = Settings.catPaw
            catPawStyle = Settings.catPawStyle
            catPawMode = Settings.catPawMode
            keySoundChoice = Settings.keySoundChoice
            keySoundVolume = Settings.keySoundVolume
            bgEnabled = Settings.keyboardBackgroundEnabled
                && KeyboardBackground.exists
            bgDim = Settings.keyboardBackgroundDim
            colorPrimary = Settings.colorPrimaryHex
            colorCandidate = Settings.colorCandidateHex
            colorKey = Settings.colorKeyHex
            if bgEnabled, bgPreview == nil {
                bgPreview = KeyboardBackground.loadImage()
            }
        }
        .onDisappear {
            // Preview bitmap does not stay resident in
            // the host app between visits.
            bgPreview = nil
        }
        .onChange(of: photoItem) { item in
            guard let item else { return }
            Task {
                let data = try? await item.loadTransferable(
                    type: Data.self)
                await MainActor.run {
                    photoItem = nil
                    guard let data,
                          KeyboardBackground.install(
                              imageData: data)
                    else {
                        bgMessage = "这张图读不了，换一张试试"
                        return
                    }
                    Settings.keyboardBackgroundEnabled = true
                    bgEnabled = true
                    bgPreview = KeyboardBackground.loadImage()
                    bgMessage = "已保存，打开键盘就能看到"
                }
            }
        }
        // ONE colour-wheel popup for all three targets:
        // tapping a colour row presents the wheel
        // directly (no intermediate picker level);
        // switching target only rebinds this one sheet.
        // The wheel is two static gradient layers (no
        // bitmap, no per-frame redraw); drag state is
        // three doubles on this view, released with the
        // sheet. Closing accumulates nothing.
        .sheet(isPresented: $colorPickerShown) {
            NavigationStack {
                VStack(spacing: 20) {
                    ColorWheelView(
                        hue: $wheelHue,
                        saturation: $wheelSaturation,
                        brightness: $wheelBrightness,
                        onChange: applyWheelColor)
                        .frame(width: 260, height: 260)
                    HStack {
                        Image(systemName: "sun.min")
                            .foregroundStyle(.secondary)
                        Slider(value: $wheelBrightness,
                               in: 0.05...1)
                            .onChange(of: wheelBrightness) {
                                _ in applyWheelColor()
                            }
                        Image(systemName: "sun.max")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 24)
                    HStack(spacing: 12) {
                        Circle()
                            .fill(Color(
                                hue: wheelHue,
                                saturation: wheelSaturation,
                                brightness: wheelBrightness))
                            .frame(width: 28, height: 28)
                            .overlay(Circle().stroke(
                                Color.secondary.opacity(0.4)))
                        Text(hex(for: colorTarget) ?? "默认")
                            .font(.body.monospaced())
                        Spacer()
                        if hex(for: colorTarget) != nil {
                            Button("恢复默认") {
                                setColor(nil, for: colorTarget)
                                syncWheelFromTarget()
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                    Spacer()
                }
                .padding(.top, 24)
                .navigationTitle(colorTarget.title)
                .navigationBarTitleDisplayMode(.inline)
                .onAppear { syncWheelFromTarget() }
            }
            .presentationDetents([.medium])
        }
    }

    @State private var wheelHue = 0.33
    @State private var wheelSaturation = 0.8
    @State private var wheelBrightness = 0.8

    private func syncWheelFromTarget() {
        let color = KeyboardColorHex.color(
            hex(for: colorTarget)) ?? .systemGreen
        var h: CGFloat = 0, sat: CGFloat = 0
        var b: CGFloat = 0, a: CGFloat = 0
        if color.getHue(&h, saturation: &sat,
                        brightness: &b, alpha: &a) {
            wheelHue = Double(h)
            wheelSaturation = Double(sat)
            wheelBrightness = Double(b)
        }
    }

    private func applyWheelColor() {
        let color = UIColor(
            hue: CGFloat(wheelHue),
            saturation: CGFloat(wheelSaturation),
            brightness: CGFloat(wheelBrightness),
            alpha: 1)
        setColor(KeyboardColorHex.hex(color),
                 for: colorTarget)
    }

    private func hex(for target: ColorTarget) -> String? {
        switch target {
        case .primary: return colorPrimary
        case .candidate: return colorCandidate
        case .key: return colorKey
        }
    }

    private func setColor(_ hex: String?,
                          for target: ColorTarget) {
        switch target {
        case .primary:
            colorPrimary = hex
            Settings.colorPrimaryHex = hex
        case .candidate:
            colorCandidate = hex
            Settings.colorCandidateHex = hex
        case .key:
            colorKey = hex
            Settings.colorKeyHex = hex
        }
    }

    private func colorRow(_ target: ColorTarget,
                          hex: String?,
                          fallback: Color) -> some View {
        HStack {
            Button {
                colorTarget = target
                colorPickerShown = true
            } label: {
                HStack {
                    Text(target.title)
                        .foregroundStyle(.primary)
                    Spacer()
                    Circle()
                        .fill(hex.flatMap {
                            KeyboardColorHex.color($0)
                        }.map { Color(uiColor: $0) }
                            ?? fallback)
                        .frame(width: 24, height: 24)
                        .overlay(Circle().stroke(
                            Color.secondary.opacity(0.4)))
                    Text(hex ?? "默认")
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if hex != nil {
                Button("恢复") {
                    setColor(nil, for: target)
                }
                .font(.footnote)
            }
        }
    }

    // MARK: - Dictionary / model updates (shared container)
    //
    // The app installs directly into the App Group shared
    // container through the same Engine import path the
    // keyboard gear panel used (fetchCatalog, engine
    // data first). The keyboard notices the recorded
    // versions on next appear and reloads.

    /// Download fraction for a pack row, nil when it
    /// is not downloading/paused. Progress lives in
    /// the row's right-side button (user定版
    /// 2026-12-26): the button fill is the progress
    /// bar, tapping it pauses, tapping again resumes.
    /// No bottom progress section.
    private func dictionaryDownloadFraction(
        _ dictionary: CloudDictionary
    ) -> Double? {
        if dictionary.id == activeDictionaryID,
           let dictionaryProgress,
           dictionaryProgress < 1 {
            return dictionaryProgress
        }
        if let pending = dictionaryPending[dictionary.id] {
            return pending.fraction
        }
        return nil
    }

    private func dictionaryProgressButton(
        _ dictionary: CloudDictionary,
        fraction: Double
    ) -> some View {
        let paused = dictionaryPaused
            || (dictionaryPending[dictionary.id]?.paused
                ?? false)
        let percent = Int((fraction * 100).rounded())
        return Button {
            if paused {
                Engine.shared.resumeDictionaryDownload()
            } else {
                Engine.shared.pauseDictionaryDownload()
            }
            dictionaryPaused.toggle()
            refreshDictionaryPending()
        } label: {
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.2))
                Capsule()
                    .fill(Color.accentColor.opacity(0.45))
                    .frame(width: 96 * min(1, max(0, fraction)))
                Text(paused
                    ? "已暂停 \(percent)%"
                    : "下载中 \(percent)%")
                    .font(.footnote)
                    .frame(width: 96)
            }
            .frame(width: 96, height: 28)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func dictionaryRowSubtitle(
        _ dictionary: CloudDictionary
    ) -> String {
        let size = Double(dictionary.bytes) / 1_048_576
        let installed = Engine.shared
            .importedVersion(dictionary)
        let version = installed != nil
                && installed != dictionary.version
            ? "本地 \(installed!) → 最新 \(dictionary.version)"
            : "版本 \(dictionary.version)"
        // Name + version + size + state only; the
        // manifest description stays off the page
        // (user, 2026-12-26: 介绍不用加).
        return String(
            format: "%@ · %.1f MB", version, size)
    }

    private func dictionaryRowState(
        _ dictionary: CloudDictionary
    ) -> String {
        DictionaryPackStatus.resolve(
            installedVersion: Engine.shared
                .importedVersion(dictionary),
            latestVersion: dictionary.version,
            isAddon: false,
            hasBaseDictionary: Engine.shared.hasDictionary,
            pending: dictionaryPending[dictionary.id],
            override: dictionaryStatus[dictionary.id])
    }

    private var modelButtonTitle: String {
        if modelBusy { return "本地大模型下载中…" }
        if ModelInstaller.isANEInstalled {
            return "本地大模型已安装（ANE联想版，重新下载约18MB）"
        }
        if ModelInstaller.hasANEFiles {
            return "更新本地大模型到联想版（约18MB）"
        }
        return ModelInstaller.hasModelFiles
            ? "更新本地大模型到ANE版（约18MB）"
            : "下载本地大模型（约18MB）"
    }

    private func installModel() {
        modelBusy = true
        modelMessage = "正在下载…"
        ModelInstaller.install { progress in
            switch progress {
            case .downloading(let fraction):
                modelMessage = String(
                    format: "正在下载… %.0f%%", fraction * 100)
            case .installing:
                modelMessage = "正在校验并编译…"
            case .done:
                modelBusy = false
                modelMessage = "已安装，下次打开键盘自动生效"
            case .failed(let message):
                modelBusy = false
                modelMessage = "下载失败：\(message)"
            }
        }
    }

    private func checkDictionaryUpdates() {
        dictionaryBusy = true
        dictionaryProgress = nil
        dictionaryProgressText = ""
        dictionaryMessage = "正在获取词库目录…"
        Engine.shared.fetchCatalog { result in
            switch result {
            case .failure(let error):
                dictionaryBusy = false
                dictionaryMessage =
                    "获取目录失败：\(error.localizedDescription)"
            case .success(let catalog):
                dictionaries = catalog
                dictionaryStatus = [:]
                importPendingDictionaries(
                    catalog: catalog, round: 0, failed: [])
            }
        }
    }

    /// Dictionaries that still need importing, base first:
    /// no base installed -> install the first base; an
    /// installed base with a newer version -> update it;
    /// addons whose merged version differs -> update them.
    private func pendingDictionaries(
        _ catalog: [CloudDictionary]
    ) -> [CloudDictionary] {
        CloudDictionary.pendingPacks(
            catalog: catalog,
            hasBase: Engine.shared.hasDictionary,
            importedVersion: {
                Engine.shared.importedVersion($0)
            })
    }

    /// Import pending dictionaries one at a time (imports
    /// replace the same DB file; Engine also rejects
    /// concurrent imports). After each round, re-check:
    /// replacing the base can invalidate addon merge
    /// markers, making addons newly pending that were
    /// 已最新 when the round started -- those get picked
    /// up in the next round instead of being left behind.
    /// Failed dictionaries are not retried within the same
    /// check, so a persistent failure cannot loop.
    private func importPendingDictionaries(
        catalog: [CloudDictionary], round: Int,
        failed: Set<String>
    ) {
        let pending = pendingDictionaries(catalog)
            .filter { !failed.contains($0.id) }
        guard !pending.isEmpty, round < 3 else {
            dictionaryBusy = false
            activeDictionaryID = nil
            refreshDictionaryPending()
            dictionaryProgress = nil
            dictionaryProgressText = ""
            dictionaryMessage = failed.isEmpty
                ? "词库已是最新，下次打开键盘自动生效"
                : "有 \(failed.count) 个词库更新失败，稍后再试"
            return
        }
        func step(_ index: Int, _ failed: Set<String>) {
            guard index < pending.count else {
                importPendingDictionaries(
                    catalog: catalog, round: round + 1,
                    failed: failed)
                return
            }
            let dictionary = pending[index]
            activeDictionaryID = dictionary.id
            dictionaryStatus[dictionary.id] = "下载中 0%"
            dictionaryMessage = "正在下载\(dictionary.name)…"
            dictionaryProgress = 0
            dictionaryProgressText =
                "\(dictionary.name) 0%"
            Engine.shared.importDictionary(
                dictionary,
                progress: { fraction, received, total in
                    dictionaryProgress = fraction
                    dictionaryProgressText = total > 0
                        ? String(
                            format: "%@ %.0f%% · %.1f/%.1f MB",
                            dictionary.name, fraction * 100,
                            Double(received) / 1_048_576,
                            Double(total) / 1_048_576)
                        : String(
                            format: "%@ 下载中 · %.1f MB",
                            dictionary.name,
                            Double(received) / 1_048_576)
                    dictionaryStatus[dictionary.id] =
                        fraction >= 1 ? "导入中…" : String(
                            format: "下载中 %.0f%%",
                            fraction * 100)
                }
            ) { result in
                switch result {
                case .success:
                    dictionaryStatus[dictionary.id] = nil
                    refreshDictionaryPending()
                    dictionaryProgress = nil
                    dictionaryProgressText = ""
                    step(index + 1, failed)
                case .failure(let error):
                    dictionaryStatus[dictionary.id] =
                        "失败：\(error.localizedDescription)"
                    dictionaryProgress = nil
                    dictionaryProgressText = ""
                    step(index + 1, failed.union([dictionary.id]))
                }
            }
        }
        step(0, failed)
    }

    private var aboutPage: some View {
        Form {
            Section("启用说明") {
                Label("设置 → 通用 → 键盘 → 键盘 → 添加新键盘，选「自然双拼」",
                      systemImage: "keyboard")
                Label("剪贴板、词库导入和云端大模型联想需要开启「完全访问」",
                      systemImage: "lock.open")
                Label("安装包不带词库，在「词库设置」里点「更新词库」",
                      systemImage: "books.vertical")
            }
            .font(.subheadline)
            Section("功能") {
                feature("自然码双拼连打选词，拼音在输入框以全拼展示", "textformat")
                feature("整个键盘滑动移光标，删除键左滑删、右滑恢复", "cursorarrow.motionlines")
                feature("剪贴板历史、表情、符号多分类", "doc.on.clipboard")
                feature("数字键盘输算式，候选栏直接出结果", "plus.forwardslash.minus")
                feature("震动强度可调，按键声音独立可选", "waveform")
            }
            .font(.subheadline)
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var promptsCustomized: Bool {
        config.associationPrompt != LLMClient.defaultAssociationPrompt
            || config.correctionPrompt != LLMClient.defaultCorrectionPrompt
            || config.sentencePrompt != LLMClient.defaultSentencePrompt
    }

    private func promptEditor(_ title: String,
                              text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.medium))
            TextEditor(text: text)
                .frame(minHeight: 110)
                .font(.footnote)
                .autocorrectionDisabled()
        }
    }

    private func feature(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol)
    }

    private func save() {
        config.save()
    }

    private func fetchModels() {
        fetchingModels = true
        modelStatus = "正在获取模型列表…"
        let snapshot = config
        Task {
            do {
                let fetched = try await LLMClient.fetchModels(config: snapshot)
                await MainActor.run {
                    fetchingModels = false
                    models = fetched
                    if !fetched.contains(config.model), let first = fetched.first {
                        config.model = first
                    }
                    save()
                    modelStatus = "已获取 \(fetched.count) 个模型，点上面选一个"
                }
            } catch {
                await MainActor.run {
                    fetchingModels = false
                    modelStatus = "获取失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func testConnection() {
        testing = true
        testStatus = "正在连接…"
        let snapshot = config
        Task {
            do {
                let suggestions = try await LLMClient.predict(
                    context: "我想去", config: snapshot)
                await MainActor.run {
                    testing = false
                    testStatus = "连接成功，联想示例：\(suggestions.joined(separator: "、"))"
                }
            } catch {
                await MainActor.run {
                    testing = false
                    testStatus = "连接失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

/// Circular HSV colour wheel: angle = hue, radius =
/// saturation, brightness on the slider below it in
/// the popup. Two static gradient layers only (angular
/// rainbow + radial white for saturation + black veil
/// for brightness) -- no bitmap is rendered or cached,
/// drag updates three doubles and the marker offset.
/// The drag gesture is attached to the wheel itself so
/// it wins over sheet/page scrolling for touches that
/// start on the wheel.
private struct ColorWheelView: View {
    @Binding var hue: Double
    @Binding var saturation: Double
    @Binding var brightness: Double
    let onChange: () -> Void

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let radius = size / 2
            ZStack {
                Circle()
                    .fill(AngularGradient(
                        gradient: Gradient(colors: [
                            .red, .yellow, .green, .cyan,
                            .blue, .purple, .red,
                        ]),
                        center: .center,
                        startAngle: .degrees(90),
                        endAngle: .degrees(450)))
                Circle()
                    .fill(RadialGradient(
                        gradient: Gradient(colors: [
                            .white, .white.opacity(0),
                        ]),
                        center: .center,
                        startRadius: 0,
                        endRadius: radius))
                Circle()
                    .fill(Color.black.opacity(
                        1 - brightness))
                Circle()
                    .stroke(Color.secondary.opacity(0.3))
                Circle()
                    .fill(Color(
                        hue: hue, saturation: saturation,
                        brightness: brightness))
                    .frame(width: 28, height: 28)
                    .overlay(Circle().stroke(
                        Color.white, lineWidth: 3))
                    .shadow(radius: 2)
                    // One angle convention everywhere:
                    // the angular gradient starts red at
                    // 90 degrees (bottom) and sweeps
                    // clockwise, so hue h sits at screen
                    // angle 90 + h*360. Marker and touch
                    // used h*360, a 90-degree offset --
                    // marker on green-cyan picked blue.
                    .offset(
                        x: cos((hue + 0.25) * 2 * .pi)
                            * saturation * radius,
                        y: sin((hue + 0.25) * 2 * .pi)
                            * saturation * radius)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let dx = value.location.x - radius
                    let dy = value.location.y - radius
                    let dist = sqrt(dx * dx + dy * dy)
                    saturation = min(1, dist / radius)
                    var angle = atan2(dy, dx) / (2 * .pi)
                        - 0.25
                    angle -= floor(angle)
                    hue = angle
                    onChange()
                })
        }
    }
}

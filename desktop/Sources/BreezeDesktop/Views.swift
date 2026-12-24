import AppKit
import BreezeCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var supervisor: ProcessSupervisor
    @ObservedObject var playback: Playback
    private var modelName: String { URL(fileURLWithPath: model.data.settings.modelPath).lastPathComponent }

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 250)
        } detail: {
            VStack(spacing: 0) {
                if let error = model.error {
                    HStack(alignment: .top) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(error).textSelection(.enabled)
                        Spacer()
                        Button("关闭") { model.error = nil }
                    }.padding(12).background(.orange.opacity(0.1))
                }
                Group {
                    switch model.page {
                    case "AI 聊天": ChatView()
                    case "声音预设": PresetsView()
                    case "模型管理": ModelsView(downloads: model.downloads)
                    default: WorkbenchView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .disabled(!model.canOperate)
                StatusBar(playback: playback, routing: model.routing)
            }
            .background(Studio.canvas)
            .navigationTitle(model.page)
            .toolbar {
                Button { model.page = "模型管理" } label: {
                    Label(modelName, systemImage: "cpu").labelStyle(.titleAndIcon)
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 260)
                }.help("管理本地模型 · \(model.data.settings.modelPath)")
                SettingsLink { Label("设置", systemImage: "gearshape") }
            }
        }
        .tint(Studio.accent)
        .frame(minWidth: 880, minHeight: 610)
        .task { model.routing.observeDevices(); model.refreshModels(); if model.canOperate { model.startService() } }
        .onChange(of: playback.failure) { _, failure in if let failure { model.error = failure } }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "waveform").font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white).frame(width: 36, height: 36)
                    .background(LinearGradient(colors: [.mint, .teal, .blue], startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                Text("Breeze").font(.system(size: 21, weight: .bold, design: .rounded))
            }.padding(.horizontal, 18).padding(.top, 16)
            List(selection: $model.page) {
                Section("工作区") {
                    Label("语音工作台", systemImage: "waveform").tag("语音工作台")
                    Label("AI 聊天", systemImage: "bubble.left.and.bubble.right").tag("AI 聊天")
                }
                Section("资源库") {
                    Label("声音预设", systemImage: "person.wave.2").tag("声音预设")
                    Label("模型管理", systemImage: "square.stack.3d.up").tag("模型管理")
                }
            }
            .listStyle(.sidebar).font(.system(size: 14, weight: .medium))
            .environment(\.defaultMinListRowHeight, 36)
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        Circle().fill(supervisor.baseURL == nil ? Color.secondary : .green)
                            .frame(width: 7, height: 7)
                        Text(supervisor.baseURL == nil ? supervisor.state : "本地服务就绪").fontWeight(.medium)
                    }
                    if let base = supervisor.baseURL {
                        Text("模型按需加载").font(.caption).foregroundStyle(.secondary)
                            .help(base.absoluteString)
                    }
                }
                Spacer()
                Button("重新启动服务", systemImage: "arrow.clockwise") { model.retryService() }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("重新启动本地服务")
                    .disabled(model.busy || !model.canOperate)
            }.padding(16).frame(maxWidth: .infinity).background(.primary.opacity(0.035))
        }
    }
}

struct VoiceSelector: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Picker("声音预设", selection: $model.selectedPreset) {
            Text("当前编辑的声音").tag(nil as UUID?)
            ForEach(model.data.presets) { Text($0.name).tag(Optional($0.id)) }
        }.disabled(model.busy)
    }
}

struct VoiceEditor: View {
    @EnvironmentObject var model: AppModel
    var instructionHeight: CGFloat = 112

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("模式", selection: $model.draft.mode) {
                Text("声音设计").tag(VoiceMode.design)
                Text("声音克隆").tag(VoiceMode.clone)
                Text("克隆 + 语气").tag(VoiceMode.directed)
            }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
            if model.draft.mode != .design {
                HStack {
                    Button("选择参考录音…", systemImage: "folder") { model.chooseReference() }
                    if model.draft.referenceFile != nil {
                        Button("试听", systemImage: "play.fill") { model.previewReference() }
                    }
                }
                Text(model.draft.referenceFile == nil ? "选择 1～30 秒、清晰无伴奏的单人录音。支持 WAV、AIFF、M4A、MP3。" : "已保存录音副本，原文件保持不变。")
                    .font(.callout).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 8) {
                    Text("录音文字稿").font(.headline)
                    StudioEditor(text: $model.draft.transcript, hint: "逐字填写录音内容").frame(height: 86)
                }
                Label(model.draft.authorized ? "已确认使用授权" : "仅限本人或已获授权的声音，导入时需确认。",
                      systemImage: model.draft.authorized ? "checkmark.shield" : "shield")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if model.draft.mode != .clone {
                let design = model.draft.mode == .design
                VStack(alignment: .leading, spacing: 9) {
                    Text(design ? "音色与语气" : "克隆声音的语气").font(.headline)
                    StudioEditor(text: $model.draft.instruction, hint: design ? "描述音色、语速和表达方式" : "描述希望听到的语气")
                        .frame(height: design ? instructionHeight : 88)
                }
            }
        }.disabled(model.busy)
    }
}

struct PauseControls: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                SectionTitle(title: "缩短长停顿", icon: "waveform.path")
                Spacer()
                Toggle("自动缩短长停顿", isOn: $model.data.settings.shortenPauses)
                    .toggleStyle(.switch).labelsHidden().controlSize(.small)
            }
            if model.data.settings.shortenPauses {
                HStack(spacing: 12) {
                    Text("目标时长")
                    Slider(value: $model.data.settings.targetPause, in: 0.20...0.60, step: 0.01)
                        .accessibilityLabel("目标停顿时长")
                    Text(String(format: "%.2f 秒", model.data.settings.targetPause))
                        .monospacedDigit().foregroundStyle(Studio.accent)
                }
            }
            Text("只缩短超过 0.8 秒的停顿，语速保持不变。此设置也适用于聊天朗读。")
                .font(.callout).lineSpacing(3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.disabled(model.busy)
    }
}

struct AudioResultView: View {
    @EnvironmentObject var model: AppModel
    let audio: GeneratedAudio
    var messageID: UUID? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AudioPreviewRow(playback: model.playback, title: "原始版", url: audio.original)
            if let optimized = audio.optimized {
                AudioPreviewRow(playback: model.playback, title: "优化版", url: optimized)
            }
            HStack {
                Text(audio.summary).font(.callout).foregroundStyle(.secondary)
                Spacer()
                if model.data.settings.shortenPauses {
                    Button("重新优化", systemImage: "arrow.triangle.2.circlepath") {
                        model.reprocess(audio, messageID: messageID)
                    }.disabled(model.busy).help("按当前停顿时长重新优化")
                }
            }
            Divider()
            DisclosureGroup("微信语音输出") {
                VStack(alignment: .leading, spacing: 12) {
                    RoutedOutputView(routing: model.routing, audio: audio)
                }.padding(.top, 12)
            }
        }
    }
}

struct RoutedOutputView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var routing: AudioRouting
    let audio: GeneratedAudio

    private var uid: String? { routing.selectedUID(saved: model.data.settings.routedOutputUID) }
    private var delay: Int {
        let saved = model.data.settings.routedOutputDelay ?? 3
        return [0, 3, 5].contains(saved) ? saved : 3
    }

    var body: some View {
        Picker("音频输出设备", selection: Binding(get: { uid }, set: { model.data.settings.routedOutputUID = $0 })) {
            if uid == nil { Text("请选择设备").tag(nil as String?) }
            if let uid, !routing.devices.contains(where: { $0.id == uid }) {
                Text("已选设备不可用").tag(Optional(uid))
            }
            ForEach(routing.devices) { device in Text(device.name).tag(Optional(device.id)) }
        }
        Picker("输出延迟", selection: Binding(get: { delay }, set: { model.data.settings.routedOutputDelay = $0 })) {
            Text("立即").tag(0)
            Text("3 秒").tag(3)
            Text("5 秒").tag(5)
        }
        HStack {
            Button(audio.optimized == nil ? "输出原始版" : "输出优化版", systemImage: "mic") {
                output(audio.optimized ?? audio.original)
            }
            if audio.optimized != nil {
                Button("输出原始版") { output(audio.original) }
            }
        }
        .disabled(!routing.devices.contains { $0.id == uid })
        Text(routing.devices.contains { $0.name.localizedCaseInsensitiveContains("BlackHole") }
             ? "已检测到 BlackHole。请先在微信开始录音。"
             : "未检测到 BlackHole。").font(.caption).foregroundStyle(.secondary)
    }

    private func output(_ url: URL) {
        guard let uid else { return }
        routing.start(url: url, uid: uid, delay: delay, beforePlayback: model.playback.stop)
    }
}

private struct StatusBar: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var playback: Playback
    @ObservedObject var routing: AudioRouting

    var body: some View {
        if model.busy || !model.notice.isEmpty || playback.playing || routing.phase != .idle || routing.error != nil {
            HStack(spacing: 12) {
                if model.busy {
                    ProgressView().controlSize(.small)
                    Text(model.activity)
                    Button("取消任务") { model.cancel() }
                } else if !model.notice.isEmpty {
                    Text(model.notice).lineLimit(2).textSelection(.enabled)
                    Button("关闭提示", systemImage: "xmark.circle.fill") { model.notice = "" }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }
                Spacer(minLength: 0)
                switch routing.phase {
                case .idle:
                    if let error = routing.error { Text(error).foregroundStyle(.red) }
                case .countdown(let seconds):
                    Text("\(seconds) 秒后输出").monospacedDigit()
                    Button("取消输出") { routing.stop() }
                case .playing:
                    Text("正在输出到 \(routing.activeDevice?.name ?? "所选设备")")
                    Button("停止输出") { routing.stop() }
                }
                if playback.playing {
                    Button("停止播放", systemImage: "stop.fill") { playback.stop() }
                }
            }
            .font(.callout)
            .padding(.horizontal, 20).padding(.vertical, 9)
            .background(Studio.surface)
        }
    }
}

struct WorkbenchView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        GeometryReader { space in
            ScrollView {
                if space.size.width >= 790 {
                    let height = min(440, max(320, space.size.height * 0.55))
                    HStack(alignment: .top, spacing: 20) {
                        VStack(spacing: 20) {
                            scriptPanel(height: height)
                            outputPanel(waveHeight: min(180, max(90, space.size.height - height - 178)))
                        }
                        controls(instructionHeight: height - 218)
                            .frame(width: min(400, max(324, space.size.width * 0.37)))
                    }.padding(24)
                } else {
                    VStack(spacing: 16) {
                        scriptPanel(height: 300)
                        if model.result != nil { outputPanel(waveHeight: 110) }
                        controls(instructionHeight: 100)
                        if model.result == nil { outputPanel(waveHeight: 110) }
                    }.padding(18)
                }
            }
        }
    }

    private func scriptPanel(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionTitle(title: "朗读文本", icon: "text.alignleft")
                Spacer()
                Text("\(model.text.count) / \(AppModel.textLimit) 字")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(model.text.count > AppModel.textLimit ? Color.red : Color.secondary)
            }
            StudioEditor(text: $model.text, hint: "输入或粘贴要朗读的文字…", isScript: true)
                .disabled(model.busy)
            Divider()
            HStack {
                Toggle("生成后自动播放", isOn: $model.data.settings.autoPlay)
                    .toggleStyle(.switch).controlSize(.small).disabled(model.busy)
                    .help("也适用于聊天朗读")
                Spacer()
                Button { model.synthesize() } label: {
                    HStack(spacing: 8) {
                        Label("生成语音", systemImage: "waveform")
                        Text("⌘↩").font(.callout).opacity(0.8).accessibilityHidden(true)
                    }
                }
                .buttonStyle(StudioActionStyle())
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.busy || model.textIssue != nil)
                .help(model.textIssue ?? "生成语音（⌘ Return）")
            }
        }.frame(height: height - 40).studioPanel()
    }

    private func controls(instructionHeight: CGFloat) -> some View {
        VStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 19) {
                HStack {
                    SectionTitle(title: "声音设置", icon: "slider.horizontal.3")
                    Spacer()
                    Button {
                        if model.selectedPreset != nil { model.editPreset(model.voice) }
                        else { model.page = "声音预设" }
                    } label: {
                        Text(model.selectedPreset == nil ? "管理预设" : "编辑预设")
                        Image(systemName: "chevron.right").imageScale(.small)
                    }.buttonStyle(.plain).foregroundStyle(Studio.accent).disabled(model.busy)
                }
                VStack(alignment: .leading, spacing: 9) {
                    Text("声音预设").font(.headline)
                    VoiceSelector().labelsHidden().controlSize(.large)
                }
                if model.selectedPreset == nil {
                    VoiceEditor(instructionHeight: instructionHeight)
                } else {
                    Label(model.voice.mode.rawValue, systemImage: "person.wave.2").font(.headline)
                    if model.voice.mode != .clone && !model.voice.instruction.isEmpty {
                        Text(model.voice.instruction).lineSpacing(4).foregroundStyle(.secondary)
                    }
                }
            }.studioPanel()
            PauseControls().studioPanel()
        }
    }

    private func outputPanel(waveHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                SectionTitle(title: "生成结果", icon: "headphones")
                Spacer()
                if model.result != nil {
                    Text("退出前请导出").font(.callout).foregroundStyle(.secondary)
                }
            }
            if let audio = model.result {
                AudioResultView(audio: audio)
            } else {
                EmptyAudioPreview().frame(height: waveHeight)
            }
        }.studioPanel()
    }
}

struct PresetsView: View {
    @EnvironmentObject var model: AppModel
    private var editing: Bool { model.data.presets.contains { $0.id == model.draft.id } }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Button("新建声音预设", systemImage: "plus") {
                    model.draft = VoicePreset()
                    model.selectedPreset = nil
                }.controlSize(.large)
                if model.data.presets.isEmpty {
                    Text("保存后，声音会显示在这里，也能在工作台和聊天中使用。")
                        .lineSpacing(4).foregroundStyle(.secondary)
                    Spacer()
                } else {
                    List(model.data.presets) { preset in
                        VStack(alignment: .leading, spacing: 7) {
                            Label(preset.name, systemImage: model.draft.id == preset.id ? "checkmark.circle.fill" : "person.wave.2")
                                .font(.headline).lineLimit(2)
                            Text(preset.mode.rawValue).font(.caption).foregroundStyle(.secondary)
                            HStack {
                                Button("编辑") { model.editPreset(preset) }
                                Button("删除", role: .destructive) { model.deletePreset(preset) }
                            }.buttonStyle(.borderless)
                        }.padding(.vertical, 7)
                    }.scrollContentBackground(.hidden)
                }
            }
            .padding(16).frame(width: 198, alignment: .leading)
            .background(Studio.surface).disabled(model.busy)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 18) {
                        SectionTitle(title: editing ? "编辑声音" : "新建声音", icon: "person.wave.2")
                        TextField("预设名称", text: $model.draft.name)
                            .textFieldStyle(.roundedBorder).controlSize(.large).disabled(model.busy)
                        VoiceEditor()
                        Divider()
                        HStack {
                            Button("保存预设", systemImage: "square.and.arrow.down") { model.savePreset() }
                                .buttonStyle(StudioActionStyle())
                            Spacer()
                            Button("生成试听", systemImage: "waveform") { model.synthesize(useDraft: true) }
                                .disabled(model.textIssue != nil)
                        }.disabled(model.busy)
                        Text(model.textIssue ?? "试听使用工作台中的朗读文本。")
                            .font(.callout).foregroundStyle(.secondary)
                    }.studioPanel()
                    if let audio = model.result {
                        AudioResultView(audio: audio).studioPanel()
                    }
                }.padding(20)
            }
        }
    }
}

struct ChatView: View {
    @EnvironmentObject var model: AppModel
    private var messages: [Message] { model.conversation?.messages ?? [] }
    private var emptyInput: Bool { model.chatInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Button("新对话", systemImage: "plus") { model.newConversation() }
                    .controlSize(.large).padding(16)
                List(selection: $model.selectedConversation) {
                    ForEach(model.data.conversations) { conversation in
                        Label(conversation.title, systemImage: "bubble.left")
                            .lineLimit(1).tag(Optional(conversation.id)).contextMenu {
                                Button("删除对话", role: .destructive) { model.deleteConversation(conversation.id) }
                            }
                    }
                }.scrollContentBackground(.hidden)
            }.frame(width: 174).background(Studio.surface).disabled(model.busy)
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                chatSettings
                if messages.isEmpty {
                    ContentUnavailableView("开始对话", systemImage: "bubble.left.and.bubble.right",
                                           description: Text("在线模型回复文字，Breeze 在本机朗读。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 18) {
                                ForEach(messages) { message in
                                    bubble(message).id(message.id)
                                }
                            }.padding(.vertical, 6)
                        }
                        .onChange(of: messages.last?.id) { _, id in
                            if let id { proxy.scrollTo(id, anchor: .bottom) }
                        }
                    }
                }
                HStack(alignment: .bottom, spacing: 12) {
                    StudioEditor(text: $model.chatInput, hint: "输入消息…").frame(height: 74)
                    Button("发送", systemImage: "arrow.up") { model.sendChat() }
                        .buttonStyle(StudioActionStyle()).keyboardShortcut(.return, modifiers: .command)
                        .disabled(emptyInput)
                }.disabled(model.busy)
                Text("⌘ Return 发送 · 文字会发送到所选在线服务，参考录音仅在本机使用。")
                    .font(.callout).foregroundStyle(.secondary)
            }.padding(20)
        }
    }

    private var chatSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Picker("在线服务", selection: $model.data.settings.selectedProvider) {
                    Text("默认服务").tag(nil as UUID?)
                    ForEach(model.data.settings.providers) { Text($0.name).tag(Optional($0.id)) }
                }.frame(maxWidth: 260)
                VoiceSelector()
                Spacer(minLength: 0)
                Button("清空当前记录", systemImage: "trash", role: .destructive) { model.clearConversation() }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("清空当前记录").disabled(messages.isEmpty)
            }
            HStack(spacing: 18) {
                Toggle("自动生成语音", isOn: $model.data.settings.autoSpeech)
                Toggle("自动播放", isOn: $model.data.settings.autoPlay)
            }.toggleStyle(.switch).controlSize(.small)
            DisclosureGroup("声音与停顿设置") {
                GeometryReader { space in
                    let columns = space.size.width > 620
                        ? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
                        : AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
                    ScrollView {
                        columns {
                            if model.selectedPreset == nil { VoiceEditor(instructionHeight: 100) }
                            PauseControls()
                        }.padding(12)
                    }
                }.frame(height: 210)
            }
        }.disabled(model.busy).studioPanel(padding: 16)
    }

    private func bubble(_ message: Message) -> some View {
        let mine = message.role == "user"
        return VStack(alignment: .leading, spacing: 10) {
            Label(mine ? "你" : "Breeze", systemImage: mine ? "person.circle" : "waveform")
                .font(.callout.bold()).foregroundStyle(mine ? Color.secondary : Studio.accent)
            Text(message.content).textSelection(.enabled).font(.system(size: 15)).lineSpacing(5)
            if !mine {
                Button(model.results[message.id] == nil ? "生成语音" : "重新生成语音", systemImage: "speaker.wave.2") {
                    model.speak(message)
                }.disabled(model.busy)
                if let audio = model.results[message.id] { AudioResultView(audio: audio, messageID: message.id) }
            }
        }
        .padding(16)
        .background(mine ? Studio.accent.opacity(0.12) : Studio.surface,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }
}

struct ModelsView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var downloads: DownloadManager
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    SectionTitle(title: "本地模型", icon: "internaldrive")
                    Spacer()
                    Button("添加模型目录…", systemImage: "folder.badge.plus") { model.addModelDirectory() }
                    Button("刷新", systemImage: "arrow.clockwise") { model.refreshModels() }
                }
                Text("切换时会重启本地服务，成功合成测试短句后才会启用新模型。").foregroundStyle(.secondary)
                if model.models.isEmpty {
                    Text("没有找到本地模型。可添加已有模型目录，或在下方选择下载。")
                        .foregroundStyle(.secondary).studioPanel()
                }
                ForEach(model.models) { item in
                    let current = item.path == model.data.settings.modelPath
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(item.name).font(.headline).textSelection(.enabled)
                            if current {
                                Label("当前模型", systemImage: "checkmark.circle.fill").foregroundStyle(Studio.accent)
                            }
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                        Text(item.path).font(.callout.monospaced()).textSelection(.enabled)
                        Text(item.status).font(.callout).foregroundStyle(item.compatible ? Color.secondary : Color.orange)
                        HStack {
                            Button(model.busy ? "任务完成后切换" : (current ? "重新加载并验证" : "切换并验证")) {
                                model.switchModel(item.path)
                            }.disabled(!item.compatible)
                            if model.busy {
                                Button("取消任务并切换") { model.cancelAndSwitch(item.path) }.disabled(!item.compatible)
                            }
                            Button("在 Finder 中显示") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                            }
                            if model.data.settings.customModelDirectories.contains(item.path) {
                                Button("移除登记", role: .destructive) {
                                    model.data.settings.customModelDirectories.removeAll { $0 == item.path }
                                    model.refreshModels()
                                }.disabled(current || model.busy)
                            }
                        }
                    }.studioPanel()
                }
                if let pending = model.pendingModel {
                    Text("等待切换：\(URL(fileURLWithPath: pending).lastPathComponent)").foregroundStyle(.orange)
                }
                VStack(alignment: .leading, spacing: 14) {
                    SectionTitle(title: "下载 Breeze 预设模型", icon: "arrow.down.circle")
                    Text("点击下载才会联网，已有的完整模型会保留。较大模型需要更多统一内存。")
                        .font(.callout).foregroundStyle(.secondary)
                    ForEach(ModelManager.presets, id: \.1) { label, repo in
                        Divider()
                        HStack {
                            Text(label).font(.headline).frame(width: 60, alignment: .leading)
                            Text(repo).font(.callout.monospaced()).foregroundStyle(.secondary)
                            Spacer()
                            if model.hasLocalModel(repo) {
                                Label("本地已有", systemImage: "checkmark.circle").foregroundStyle(Studio.accent)
                            } else {
                                Button("下载 / 重试") { model.download(repo) }.disabled(downloads.running)
                            }
                        }
                    }
                    if downloads.running {
                        ProgressView(value: downloads.progress)
                        Button("取消下载") { downloads.cancel(); model.refreshModels() }
                    }
                    if downloads.status != "未下载" {
                        Text(downloads.status).font(.callout).foregroundStyle(.secondary)
                    }
                }.studioPanel()
            }.padding(24)
        }
    }
}

@MainActor
final class ProviderForm: ObservableObject {
    @Published var provider = Provider()
    @Published var secret = ""
}
struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var form = ProviderForm()
    var body: some View {
        ScrollView {
            Form {
                Section("本机环境") {
                    LabeledContent("工作区", value: model.data.settings.workspace).textSelection(.enabled)
                    Button("选择已有工作区…") { model.chooseWorkspace() }
                    Text("自动复用 .venv 与 models，不安装依赖或重新下载已有模型。统一内存：\(ByteCountFormatter.string(fromByteCount: Int64(ProcessInfo.processInfo.physicalMemory), countStyle: .memory))").font(.caption).foregroundStyle(.secondary)
                    Button("打开服务日志") {
                        let path = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Breeze Desktop")
                        NSWorkspace.shared.open(path)
                    }
                }
                Section("在线 API 服务商") {
                    ForEach(model.data.settings.providers) { provider in
                        HStack {
                            Text(provider.name); Text(provider.model).font(.caption).foregroundStyle(.secondary); Spacer()
                            Button("编辑") { form.provider = provider; form.secret = "" }
                            Button("设为当前") { model.data.settings.selectedProvider = provider.id }
                            Button("删除", role: .destructive) { model.deleteProvider(provider); if form.provider.id == provider.id { form.provider = Provider(); form.secret = "" } }
                        }
                    }
                    Button("新增服务商") { form.provider = Provider(); form.provider.name = "新服务商"; form.secret = "" }
                    TextField("名称", text: $form.provider.name)
                    Picker("类型", selection: $form.provider.kind) { ForEach(ProviderKind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                        .onChange(of: form.provider.kind) { _, kind in
                            form.provider.approvedOrigin = nil
                            if kind == .deepseek { form.provider.baseURL = "https://api.deepseek.com"; form.provider.model = "deepseek-chat" }
                            if kind == .openai { form.provider.baseURL = "https://api.openai.com/v1"; form.provider.model = "gpt-4o-mini" }
                        }
                    TextField("Base URL", text: $form.provider.baseURL).onChange(of: form.provider.baseURL) { _, _ in form.provider.approvedOrigin = nil }
                    TextField("模型名称", text: $form.provider.model)
                    SecureField("API Key（留空保留已存密钥）", text: $form.secret)
                    if form.provider.kind == .custom {
                        Text("密钥发送目标：\((try? form.provider.origin()) ?? "地址无效")").font(.caption).textSelection(.enabled)
                        Button(form.provider.approvedOrigin == (try? form.provider.origin()) && form.provider.approvedOrigin != nil ? "已确认目标；点击重新确认" : "确认允许向此目标发送密钥…") {
                            do {
                                let origin = try form.provider.origin()
                                let alert = NSAlert(); alert.messageText = "允许向自定义 API 发送密钥？"
                                alert.informativeText = "目标：\(origin)\n连接测试和聊天会将密钥及文字发送到这个目标。请确认该地址由你信任的服务管理。"
                                alert.addButton(withTitle: "确认允许"); alert.addButton(withTitle: "取消")
                                if alert.runModal() == .alertFirstButtonReturn { form.provider.approvedOrigin = origin }
                            } catch { model.error = error.localizedDescription }
                        }
                    }
                    HStack {
                        Button("保存配置") { model.saveProvider(form.provider, key: form.secret); form.secret = "" }.buttonStyle(.borderedProminent)
                        Button("测试连接（会发送请求）") { model.testProvider(form.provider, key: form.secret) }
                        Button("导入原网页 .env 配置") { model.importLegacy() }
                    }
                    Text("密钥仅存 macOS 钥匙串。自定义地址变更后需再次确认；远程 API 必须使用 HTTPS。").font(.caption).foregroundStyle(.secondary)
                }
                Section("对话与播放") {
                    TextField("系统提示词", text: $model.data.settings.systemPrompt, axis: .vertical).lineLimit(3...6)
                    Toggle("回复后自动生成语音", isOn: $model.data.settings.autoSpeech)
                    Toggle("生成后自动播放", isOn: $model.data.settings.autoPlay)
                    PauseControls()
                }
                if let error = model.error { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
                Text(model.notice).font(.caption).foregroundStyle(.secondary)
            }.formStyle(.grouped).padding(12).disabled(model.busy)
        }.frame(width: 760, height: 720)
        .onAppear { if let provider = model.provider { form.provider = provider } }
        .onDisappear { form.secret = "" }
    }
}

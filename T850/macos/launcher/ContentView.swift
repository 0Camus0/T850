import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject var model: LauncherModel

    var body: some View {
        ZStack {
            Color.t850Background.ignoresSafeArea()
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        header
                        if case .translocationUnresolved = model.mode {
                            translocationView
                        } else {
                            if case .source = model.mode {
                                buildConfigurationCard
                            }
                            HStack(alignment: .top, spacing: 12) {
                                VStack(spacing: 12) {
                                    graphicsCard
                                    displayCard
                                }
                                .frame(maxWidth: .infinity, alignment: .top)
                                VStack(spacing: 12) {
                                    snapshotCard
                                    loggingCard
                                }
                                .frame(maxWidth: .infinity, alignment: .top)
                            }
                        }
                    }
                    .padding(16)
                }
                if case .translocationUnresolved = model.mode {
                    EmptyView()
                } else {
                    statusArea
                }
                bottomBar
            }
        }
        .frame(minWidth: 900, minHeight: 680)
        .preferredColorScheme(.dark)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Text("T850 ENGINE")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundColor(.t850Accent)
                Text(model.kind == .package ? "RELEASE" : "SOURCE")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.t850Dark)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.t850Green)
                    .cornerRadius(4)
            }
            Text("Deferred Rendering Demo Launcher")
                .font(.system(size: 13))
                .foregroundColor(.t850Subtext)
        }
        .padding(.bottom, 4)
    }

    private var translocationView: some View {
        SectionCard(title: "T850 LAUNCHER") {
            Text(LauncherText.translocationMessage)
                .font(.system(size: 13))
                .foregroundColor(.t850Text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack {
                Spacer()
                LauncherButton(title: "Quit", background: Color.t850Accent, foreground: Color.t850Text, height: 34, fontSize: 13) {
                    NSApp.terminate(nil)
                }
                .frame(width: 110)
            }
        }
    }

    // MARK: Build configuration (source mode)

    private var buildConfigurationCard: some View {
        SectionCard(title: "BUILD CONFIGURATION") {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Platform")
                    LauncherPicker(options: PlatformKind.allCases.map { ChoiceOption(value: $0, label: $0.label) },
                                   selection: Binding(get: { model.platform }, set: { model.selectPlatform($0) }))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Configuration")
                    LauncherPicker(options: BuildConfiguration.allCases.map { ChoiceOption(value: $0, label: $0.rawValue) },
                                   selection: Binding(get: { model.configuration }, set: { model.selectConfiguration($0) }))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(model.isBuilding)
            if case .source(let context) = model.mode {
                Text("Runs scripts/macos/BuildMacRelease.sh or scripts/ios/BuildIOS.sh (--simulator-only) from \(context.sourceRoot.path)")
                    .font(.system(size: 11))
                    .foregroundColor(.t850Subtext)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                LauncherButton(title: model.isBuilding ? "BUILDING..." : "BUILD",
                               background: Color.t850Yellow, foreground: Color.t850Dark, height: 34, fontSize: 12) {
                    model.build(rebuild: false)
                }
                .disabled(model.isBuilding || model.isDownloading)
                LauncherButton(title: "REBUILD", background: Color.t850YellowDim, foreground: Color.t850Dark, height: 34, fontSize: 12) {
                    model.build(rebuild: true)
                }
                .disabled(model.isBuilding || model.isDownloading)
                LauncherButton(title: "CANCEL", background: Color.t850Red, foreground: Color.t850Dark, height: 34, fontSize: 12) {
                    model.cancelBuild()
                }
                .disabled(!model.isBuilding || model.isCancellingBuild)
            }
            if !model.buildStatus.isEmpty {
                HStack(spacing: 6) {
                    if model.isBuilding { ProgressView().progressViewStyle(.circular).scaleEffect(0.55).frame(width: 12, height: 12) }
                    Text(model.buildStatus)
                        .font(.system(size: 12))
                        .foregroundColor(model.buildIsError ? .t850Red : .t850Subtext)
                }
            }
            if !model.buildOutput.isEmpty || model.isBuilding {
                OutputPanel(text: model.buildOutput, maxHeight: 180, isError: model.buildIsError)
            }
        }
    }

    // MARK: Graphics API

    private var graphicsCard: some View {
        SectionCard(title: "GRAPHICS API") {
            VStack(alignment: .leading, spacing: 4) {
                FieldLabel("API")
                if model.platform == .simulator {
                    Text("Metal (iOS)")
                        .font(.system(size: 13))
                        .foregroundColor(.t850Text)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                        .background(Color.t850Surface2)
                        .cornerRadius(4)
                } else {
                    LauncherPicker(options: ApiChoice.allCases.map { ChoiceOption(value: $0.rawValue, label: $0.label) },
                                   selection: $model.settings.api)
                }
            }
            let effectiveApi = model.platform == .simulator ? ApiChoice.metal.rawValue : model.settings.api
            if effectiveApi == ApiChoice.metal.rawValue {
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Shader Flow")
                    LauncherPicker(options: model.availableShaderFlows.map { ChoiceOption(value: $0.rawValue, label: $0.label) },
                                   selection: $model.settings.shaderFlow)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                FieldLabel("Post-process Mode")
                LauncherPicker(options: PostProcessChoice.allCases.map { ChoiceOption(value: $0.rawValue, label: $0.label) },
                               selection: $model.settings.postProcess)
            }
        }
    }

    // MARK: Display

    private var sceneFileBinding: Binding<String> {
        Binding(get: { Commands.effectiveSceneFile(model.settings, catalog: model.catalog) },
                set: { model.settings.sceneFile = $0 })
    }

    private var displayCard: some View {
        SectionCard(title: "DISPLAY") {
            VStack(alignment: .leading, spacing: 4) {
                FieldLabel("Scene")
                if model.catalog.isEmpty {
                    Text("Scene catalog missing from the app bundle (scenes.json).")
                        .font(.system(size: 12))
                        .foregroundColor(.t850Red)
                } else {
                    Picker("", selection: Binding(get: { model.settings.sceneId }, set: { model.selectScene($0) })) {
                        ForEach(model.catalog) { scene in
                            Text("\(scene.id) · \(scene.name)").tag(scene.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .tint(.t850Text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if model.platform == .macOS {
                Toggle("Fullscreen", isOn: $model.settings.fullscreen)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 13))
                    .foregroundColor(.t850Text)
            }
            VStack(alignment: .leading, spacing: 4) {
                FieldLabel("Culling")
                RadioRow(options: CullingChoice.allCases.map { ChoiceOption(value: $0.rawValue, label: $0.label) },
                         selection: $model.settings.culling)
            }
            if model.settings.sceneId == 1 && model.platform == .macOS {
                Toggle("Benchmark mode (90 s)", isOn: $model.settings.benchmark)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 13))
                    .foregroundColor(.t850Text)
                if model.settings.benchmark {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Benchmark type")
                        RadioRow(options: [ChoiceOption(value: BenchmarkModeChoice.single.rawValue, label: "Single run at selected resolution"),
                                           ChoiceOption(value: BenchmarkModeChoice.matrix.rawValue, label: "Matrix: all APIs/resolutions + onscreen/offscreen")],
                                 selection: $model.settings.benchmarkMode)
                    }
                }
            }
            if model.settings.sceneId == 0 {
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Sandbox input")
                    LauncherPicker(options: SandboxInputChoice.allCases.map { ChoiceOption(value: $0.rawValue, label: $0.label) },
                                   selection: $model.settings.sandboxInput)
                }
            }
            if model.settings.sceneId == 0 && model.settings.sandboxInput == SandboxInputChoice.model.rawValue || model.settings.sceneId == 3 {
                assetRow(label: "Model (Sandbox/Ragdoll)", text: $model.settings.model,
                         options: model.modelOptions, browse: { model.browseModel() })
            }
            if model.settings.sceneId == 0 && model.settings.sandboxInput == SandboxInputChoice.scene.rawValue ||
                model.settings.sceneId == 2 || model.settings.sceneId == 4 {
                assetRow(label: "Scene file (Sandbox/Quake3/Template)", text: sceneFileBinding,
                         options: model.sceneFileOptions, browse: { model.browseSceneFile() })
                if let notice = model.sceneNotice {
                    HStack(alignment: .top, spacing: 8) {
                        Text(notice.message)
                            .font(.system(size: 11))
                            .foregroundColor(.t850Yellow)
                            .fixedSize(horizontal: false, vertical: true)
                        if notice.suggestDownload {
                            Button(model.isDownloading ? "Downloading..." : "Download Assets") { model.downloadAssets() }
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.t850Accent)
                                .disabled(model.isDownloading || model.isBuilding)
                        }
                    }
                }
            }
            if model.platform == .macOS {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Width")
                        LauncherTextField(placeholder: "Width", text: $model.settings.width)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Height")
                        LauncherTextField(placeholder: "Height", text: $model.settings.height)
                    }
                }
                HStack(spacing: 6) {
                    presetButton("1920 x 1080", width: 1920, height: 1080)
                    presetButton("2560 x 1440", width: 2560, height: 1440)
                    presetButton("3840 x 2160", width: 3840, height: 2160)
                    presetButton("Max Device", width: nil, height: nil)
                }
            }
        }
    }

    private func presetButton(_ title: String, width: Int?, height: Int?) -> some View {
        Button(action: {
            if let width, let height {
                model.settings.width = String(width)
                model.settings.height = String(height)
            } else if let screen = NSScreen.main {
                let scale = screen.backingScaleFactor
                model.settings.width = String(Int(screen.frame.width * scale))
                model.settings.height = String(Int(screen.frame.height * scale))
            }
        }) {
            Text(title)
                .font(.system(size: 11))
                .foregroundColor(.t850Text)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(Color.t850Surface2)
                .cornerRadius(4)
        }
        .buttonStyle(.plain)
    }

    private func assetRow(label: String, text: Binding<String>, options: [String], browse: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            FieldLabel(label)
            HStack(spacing: 6) {
                LauncherTextField(placeholder: label, text: text)
                Menu {
                    if options.isEmpty {
                        Text("No files found")
                    } else {
                        ForEach(options, id: \.self) { option in
                            Button(option) { text.wrappedValue = option }
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.t850Text)
                        .frame(width: 24, height: 30)
                        .background(Color.t850Surface2)
                        .cornerRadius(4)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 24)
                .disabled(options.isEmpty)
                Button("Browse") { browse() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.t850Text)
                    .frame(width: 58, height: 30)
                    .background(Color.t850Surface2)
                    .cornerRadius(4)
            }
        }
    }

    // MARK: Snapshot

    private var snapshotCard: some View {
        SectionCard(title: "SNAPSHOT") {
            Toggle("Enable snapshot dump on run", isOn: $model.settings.dumpEnabled)
                .toggleStyle(.checkbox)
                .font(.system(size: 13))
                .foregroundColor(.t850Text)
            Toggle("Debug Frames (spacebar dumps + exits)", isOn: $model.settings.debugFrames)
                .toggleStyle(.checkbox)
                .font(.system(size: 13))
                .foregroundColor(.t850Text)
            Toggle("Replay Snapshot (restore full scene state)", isOn: $model.settings.replayEnabled)
                .toggleStyle(.checkbox)
                .font(.system(size: 13))
                .foregroundColor(.t850Text)
            Toggle("Keep running after dump", isOn: $model.settings.keepRunning)
                .toggleStyle(.checkbox)
                .font(.system(size: 13))
                .foregroundColor(.t850Text)
            HStack(spacing: 6) {
                LauncherTextField(placeholder: "snapshot.json", text: $model.settings.replayPath)
                Button("Browse...") { model.browseReplay() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.t850Text)
                    .frame(width: 70, height: 30)
                    .background(Color.t850Surface2)
                    .cornerRadius(4)
            }
            .disabled(!model.settings.replayEnabled)
            VStack(alignment: .leading, spacing: 6) {
                RadioRow(options: [ChoiceOption(value: DumpTriggerChoice.seconds.rawValue, label: "Dump at second"),
                                   ChoiceOption(value: DumpTriggerChoice.frame.rawValue, label: "Dump at frame")],
                         selection: $model.settings.dumpTrigger)
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        FieldLabel("Seconds")
                        LauncherTextField(placeholder: "5", text: $model.settings.dumpSeconds)
                    }
                    .disabled(model.settings.dumpTrigger == DumpTriggerChoice.frame.rawValue)
                    VStack(alignment: .leading, spacing: 3) {
                        FieldLabel("Frame Number")
                        LauncherTextField(placeholder: "300", text: $model.settings.dumpFrame)
                    }
                    .disabled(model.settings.dumpTrigger == DumpTriggerChoice.seconds.rawValue)
                }
            }
            .disabled(!model.settings.dumpEnabled)
        }
    }

    // MARK: Logging

    private var loggingCard: some View {
        SectionCard(title: "LOGGING") {
            VStack(alignment: .leading, spacing: 4) {
                FieldLabel("Log Level")
                LauncherPicker(options: LogLevelChoice.allCases.map { ChoiceOption(value: $0.rawValue, label: $0.label) },
                               selection: $model.settings.logLevel)
            }
            Toggle("Save log to file", isOn: $model.settings.logToFile)
                .toggleStyle(.checkbox)
                .font(.system(size: 13))
                .foregroundColor(.t850Text)
            if model.platform == .macOS {
                Toggle("Runtime telemetry JSON", isOn: $model.settings.telemetry)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 13))
                    .foregroundColor(.t850Text)
                if model.settings.telemetry {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Telemetry frequency frames (0 = every frame)")
                        LauncherTextField(placeholder: "60", text: $model.settings.telemetryFrequency)
                    }
                }
            }
        }
    }

    // MARK: Fixed status area (between scroll area and buttons)

    private var statusArea: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.statusText)
                .font(.system(size: 12))
                .foregroundColor(model.statusIsError ? .t850Red : .t850Subtext)
                .fixedSize(horizontal: false, vertical: true)
            if let runMessage = model.runMessage, !runMessage.isEmpty {
                OutputPanel(text: runMessage, maxHeight: 130, isError: model.runMessageIsError)
            }
            if model.isDownloading || !model.downloadStatus.isEmpty || !model.downloadOutput.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(model.downloadStatus.isEmpty ? "Downloading assets..." : model.downloadStatus)
                            .font(.system(size: 12))
                            .foregroundColor(model.downloadIsError ? .t850Red : .t850Subtext)
                        Spacer()
                        if model.isDownloading {
                            Button("Cancel") { model.cancelDownload() }
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.t850Red)
                        }
                    }
                    if model.isDownloading {
                        if let fraction = model.downloadFraction {
                            ProgressView(value: fraction)
                                .progressViewStyle(.linear)
                                .tint(.t850Accent)
                        } else {
                            ProgressView()
                                .progressViewStyle(.linear)
                                .tint(.t850Accent)
                        }
                    }
                    if !model.downloadOutput.isEmpty {
                        OutputPanel(text: model.downloadOutput, maxHeight: 70, isError: model.downloadIsError)
                    }
                }
            }
            commandLineFooter
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .background(Color.t850Background)
    }

    // MARK: Command line (always visible in the fixed status area)

    private var commandLineFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Command Line")
                    .font(.system(size: 11))
                    .foregroundColor(.t850Subtext)
                Spacer()
                if !model.commandPreview.isEmpty {
                    Button("Copy") { model.copyCommand() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.t850Accent)
                }
            }
            Text(model.commandPreview.isEmpty ? " " : model.commandPreview)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.t850Subtext)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Bottom buttons

    private var bottomBar: some View {
        HStack(spacing: 8) {
            if case .translocationUnresolved = model.mode {
                LauncherButton(title: "Quit", background: Color.t850Accent, foreground: Color.t850Text, height: 48, fontSize: 16) {
                    NSApp.terminate(nil)
                }
            } else {
                LauncherButton(title: "▶  RUN", background: Color.t850Green, foreground: Color.t850Dark, height: 48, fontSize: 18) {
                    model.run(target: .dayScene)
                }
                .disabled(!model.canRun)
                LauncherButton(title: model.isDownloading ? "Downloading..." : "Download Assets",
                               background: Color.t850Green, foreground: Color.t850Dark, height: 48, fontSize: 15) {
                    model.downloadAssets()
                }
                .disabled(model.isDownloading || model.isBuilding)
                if model.showEditorButton {
                    LauncherButton(title: "✎  EDITOR", background: Color.t850Accent, foreground: Color.t850Text, height: 48, fontSize: 18) {
                        model.run(target: .editor)
                    }
                    .disabled(model.isBusy || model.isStartingSimulator || !model.validation(for: .editor).ok)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .background(Color.t850Background)
    }
}

import SwiftUI
import AppKit

@main
struct T850LauncherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var model: LauncherModel

    init() {
        let args = CommandLine.arguments
        if args.contains("--selftest") {
            exit(SelfTest.run() ? 0 : 1)
        }
        if args.contains("--print-command") {
            exit(LauncherCLI.printCommand(arguments: args) ? 0 : 1)
        }
        _model = StateObject(wrappedValue: LauncherModel())
    }

    var body: some Scene {
        Window("T850 Engine Launcher", id: "main") {
            ContentView()
                .environmentObject(model)
        }
        .defaultSize(width: 920, height: 820)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

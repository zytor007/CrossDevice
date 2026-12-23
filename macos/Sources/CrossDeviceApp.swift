import AppKit
import SwiftUI

private final class Lifecycle: NSObject, NSApplicationDelegate {
    weak var workspace: Workspace?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        guard let workspace, workspace.menuEnabled else { return true }
        workspace.background()
        return false
    }
    func applicationWillTerminate(_ notification: Notification) { workspace?.shutdown() }
}

@main
struct CrossDeviceApp: App {
    @NSApplicationDelegateAdaptor(Lifecycle.self) private var delegate
    @StateObject private var desk: Workspace

    init() {
        signal(SIGPIPE, SIG_IGN)
        func argument(_ key: String) -> String? {
            let values = CommandLine.arguments
            guard let index = values.firstIndex(of: key), index + 1 < values.count else { return nil }
            return values[index + 1]
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let saved = argument("--profile") ?? UserDefaults.standard.string(forKey: "profileDirectory")
        let profile = saved.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? support.appendingPathComponent("CrossDevice/Device", isDirectory: true)
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/cd-peer")
        let name = argument("--name") ?? Host.current().localizedName ?? "Mac"
        _desk = StateObject(wrappedValue: Workspace(profile: profile, name: name, executable: helper))
    }

    var body: some Scene {
        Window("CrossDevice", id: "workspace") {
            DeskView(desk: desk)
                .environment(\.locale, L10n.locale)
                .onAppear { delegate.workspace = desk }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
                    desk.screensChanged()
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
                    desk.background()
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                    desk.background()
                }
                .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in
                    desk.background()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    desk.refresh()
                }
        }
        .defaultSize(width: 1000, height: 650)
        .windowResizability(.contentMinSize)
        .commands {
            CommandMenu(L("ui.collaboration_2")) {
                Button(L("ui.workspace")) { desk.page = .home }.keyboardShortcut("1")
                Button(L("ui.devices")) { desk.page = .devices }.keyboardShortcut("2")
                Button(L("ui.activity")) { desk.page = .activity }.keyboardShortcut("3")
                Divider()
                Button(L("ui.pair_new_device")) { desk.open(.pair) }.keyboardShortcut("n")
                Button(L("ui.refresh_devices")) { desk.refresh() }.keyboardShortcut("r")
            }
        }
        MenuBarExtra("CrossDevice", systemImage: "rectangle.connected.to.line.below", isInserted: $desk.menuEnabled) {
            InboxMenu(desk: desk)
        }
    }
}

private struct InboxMenu: View {
    @ObservedObject var desk: Workspace
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let running = desk.runs[.inbox]?.active == true
        Text(running ? L("ui.inbox_on_received", "\(desk.runs[.inbox]?.receivedCount ?? 0)") : L("ui.inbox_off_2"))
        Button(L("ui.show_workspace")) {
            openWindow(id: "workspace")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button(L("ui.open_inbox_folder")) { NSWorkspace.shared.open(desk.inboxURL) }
            .disabled(!FileManager.default.fileExists(atPath: desk.inboxURL.path))
        if running {
            Button(L("ui.stop_receiving")) { desk.stop(.inbox) }
        }
        Divider()
        Button(L("ui.quit_crossdevice")) { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
    }
}

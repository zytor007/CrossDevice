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
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .onAppear { delegate.workspace = desk }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
                    desk.screensChanged()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    desk.refresh()
                }
        }
        .defaultSize(width: 1000, height: 650)
        .windowResizability(.contentMinSize)
        .commands {
            CommandMenu("协作") {
                Button("工作台") { desk.page = .home }.keyboardShortcut("1")
                Button("配对设备") { desk.page = .devices }.keyboardShortcut("2")
                Button("活动记录") { desk.page = .activity }.keyboardShortcut("3")
                Divider()
                Button("配对新设备…") { desk.open(.pair) }.keyboardShortcut("n")
                Button("刷新设备") { desk.refresh() }.keyboardShortcut("r")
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
        Text(running ? "正在收件 · 已收 \(desk.runs[.inbox]?.receivedCount ?? 0) 份" : "收件箱已关闭")
        Button("显示工作台") {
            openWindow(id: "workspace")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("打开收件目录") { NSWorkspace.shared.open(desk.inboxURL) }
            .disabled(!FileManager.default.fileExists(atPath: desk.inboxURL.path))
        if running {
            Button("停止收件") { desk.stop(.inbox) }
        }
        Divider()
        Button("退出 CrossDevice") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
    }
}

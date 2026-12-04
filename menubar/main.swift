// Menu bar agent for ssh-socks-edge. It owns no tunnel logic of its own: every
// action shells out to the bin/ssh-socks-edge CLI, which stays the single place
// where the tunnel and the Edge profile are defined.
import AppKit

// A GUI process inherits a minimal PATH from LaunchServices, and a user's shell
// profile never runs. Spell the search path out so ssh, lsof and curl resolve.
let toolSearchPath = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"

struct CommandResult {
    let status: Int32
    let stdout: String
    let stderr: String

    var succeeded: Bool { status == 0 }

    /// The CLI reports failures on stderr and falls back to stdout only when a
    /// tool it called was the one that printed.
    var failureMessage: String {
        let stderr = self.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stderr.isEmpty { return stderr }
        let stdout = self.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stdout.isEmpty { return stdout }
        return "ssh-socks-edge exited with status \(status)"
    }
}

enum CLI {
    /// Resolution order lets a developer point the app at a working tree while a
    /// packaged build stays self-contained.
    static func locate() -> String? {
        var candidates: [String] = []
        if let override = ProcessInfo.processInfo.environment["SSH_SOCKS_EDGE_CLI"] {
            candidates.append(override)
        }
        if let bundled = Bundle.main.path(forResource: "ssh-socks-edge", ofType: nil) {
            candidates.append(bundled)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        candidates.append("\(home)/.local/bin/ssh-socks-edge")
        candidates.append("/usr/local/bin/ssh-socks-edge")
        candidates.append("/opt/homebrew/bin/ssh-socks-edge")
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func run(_ arguments: [String]) -> CommandResult {
        guard let executable = locate() else {
            return CommandResult(
                status: 127,
                stdout: "",
                stderr: "ssh-socks-edge CLI not found. Set SSH_SOCKS_EDGE_CLI or install it in ~/.local/bin."
            )
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = toolSearchPath
        process.environment = environment

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            return CommandResult(status: 127, stdout: "", stderr: "could not run \(executable): \(error.localizedDescription)")
        }

        // Read before waiting: a full pipe buffer would otherwise deadlock the child.
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return CommandResult(
            status: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }
}

struct TunnelState {
    var isRunning = false
    var port = ""
    var host = ""
    var autoReconnect = false
    var keepRunning = false

    /// Parses the `key=value` lines emitted by `ssh-socks-edge --state`.
    static func parse(_ output: String) -> TunnelState {
        var state = TunnelState()
        for line in output.split(separator: "\n") {
            guard let separator = line.firstIndex(of: "=") else { continue }
            let key = String(line[line.startIndex..<separator])
            let value = String(line[line.index(after: separator)...])
            switch key {
            case "state": state.isRunning = value == "up"
            case "port": state.port = value
            case "host": state.host = value
            case "auto": state.autoReconnect = value == "on"
            case "keep": state.keepRunning = value == "on"
            default: break
            }
        }
        return state
    }

    var summary: String {
        let destination = host.isEmpty ? "no host configured" : host
        if isRunning {
            return "Tunnel up — \(destination) via 127.0.0.1:\(port)"
        }
        return "Tunnel down — \(destination)"
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    // Created in applicationDidFinishLaunching: a status item built before the
    // app has finished launching never appears in the menu bar.
    private var statusItem: NSStatusItem!
    private let work = DispatchQueue(label: "ssh-socks-edge.cli")
    private var state = TunnelState()
    private var isBusy = false
    private var refreshTimer: Timer?
    private var hosts: [String] = []

    private let statusLine = NSMenuItem(title: "Checking…", action: nil, keyEquivalent: "")
    private let hostItem = NSMenuItem(title: "Host", action: nil, keyEquivalent: "")
    private let toggleItem = NSMenuItem(title: "Start Tunnel", action: #selector(toggleTunnel), keyEquivalent: "t")
    private let edgeItem = NSMenuItem(title: "Open Tunneled Edge", action: #selector(openEdge), keyEquivalent: "e")
    private let exitIPItem = NSMenuItem(title: "Show Exit IP", action: #selector(showExitIP), keyEquivalent: "i")
    private let autoItem = NSMenuItem(title: "Auto-Reconnect Tunnel", action: #selector(toggleAutoReconnect), keyEquivalent: "")
    private let keepItem = NSMenuItem(title: "Keep Running", action: #selector(toggleKeepRunning), keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        retireOtherInstances()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        let menu = NSMenu()
        menu.delegate = self
        statusLine.isEnabled = false
        hostItem.submenu = NSMenu()
        for item in [statusLine, hostItem, toggleItem, edgeItem, exitIPItem, autoItem, keepItem] {
            item.target = self
            menu.addItem(item)
        }
        menu.insertItem(NSMenuItem.separator(), at: 1)
        menu.insertItem(NSMenuItem.separator(), at: menu.index(of: autoItem))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        render()
        refresh()
        refreshHosts()
        // Cheap poll: --state only runs lsof, so it stays off the network.
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    /// launchd and a manual launch can both start a copy. The newest one wins,
    /// so taking the agent over never leaves two icons in the menu bar.
    private func retireOtherInstances() {
        guard let identifier = Bundle.main.bundleIdentifier else { return }
        let mine = ProcessInfo.processInfo.processIdentifier
        for other in NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        where other.processIdentifier != mine {
            other.terminate()
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        refresh()
        refreshHosts()
    }

    /// ~/.ssh/config changes rarely, so it is re-read when the menu opens
    /// rather than on the poll timer.
    private func refreshHosts() {
        work.async { [weak self] in
            let result = CLI.run(["--hosts"])
            guard result.succeeded else { return }
            let parsed = result.stdout
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            DispatchQueue.main.async {
                self?.hosts = parsed
                self?.render()
            }
        }
    }

    /// Rebuilds only when the list itself changed: render runs on every poll,
    /// and replacing the items under an open submenu would reset it.
    private func renderHosts() {
        guard let submenu = hostItem.submenu else { return }
        hostItem.title = state.host.isEmpty ? "Host: none" : "Host: \(state.host)"
        hostItem.isEnabled = !isBusy

        let placeholder = "No hosts in ~/.ssh/config"
        let titles = hosts.isEmpty ? [placeholder] : hosts
        if submenu.items.map(\.title) != titles {
            submenu.removeAllItems()
            if hosts.isEmpty {
                submenu.addItem(NSMenuItem(title: placeholder, action: nil, keyEquivalent: ""))
            }
            for host in hosts {
                let item = NSMenuItem(title: host, action: #selector(selectHost(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = host
                submenu.addItem(item)
            }
        }
        for item in submenu.items where item.representedObject != nil {
            item.state = item.title == state.host ? .on : .off
            item.isEnabled = !isBusy
        }
    }

    /// The CLI saves the choice and moves a running tunnel, supervised or not.
    @objc private func selectHost(_ sender: NSMenuItem) {
        guard let host = sender.representedObject as? String, host != state.host else { return }
        perform(["--host", host]) { _ in }
    }

    private func refresh() {
        work.async { [weak self] in
            let result = CLI.run(["--state"])
            guard result.succeeded else { return }
            let parsed = TunnelState.parse(result.stdout)
            DispatchQueue.main.async {
                self?.state = parsed
                self?.render()
            }
        }
    }

    private func render() {
        let symbol = state.isRunning ? "network" : "network.slash"
        let label = state.isRunning ? "SSH SOCKS tunnel up" : "SSH SOCKS tunnel down"
        let button = statusItem.button
        button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button?.image?.isTemplate = true
        // Without this, an unavailable symbol would leave a zero-width, invisible
        // item. The fallback still has to carry the state the icon would show.
        button?.title = button?.image == nil ? (state.isRunning ? "SOCKS on" : "SOCKS off") : ""

        statusLine.title = state.summary
        toggleItem.title = state.isRunning ? "Stop Tunnel" : "Start Tunnel"
        toggleItem.isEnabled = !isBusy
        edgeItem.isEnabled = !isBusy
        exitIPItem.isEnabled = state.isRunning && !isBusy
        autoItem.state = state.autoReconnect ? .on : .off
        autoItem.isEnabled = !isBusy
        keepItem.state = state.keepRunning ? .on : .off
        keepItem.isEnabled = !isBusy
        renderHosts()
    }

    /// Supervision is a launchd concern, and launchd plists are written by the
    /// CLI, so the app only ever asks for the change and re-reads the result.
    @objc private func toggleAutoReconnect() {
        perform(["--auto", state.autoReconnect ? "off" : "on"]) { _ in }
    }

    @objc private func toggleKeepRunning() {
        perform(["--keep-running", state.keepRunning ? "off" : "on"]) { _ in }
    }

    /// Serializes user actions so a slow `ssh` handshake cannot overlap a stop.
    private func perform(_ arguments: [String], onSuccess: @escaping (CommandResult) -> Void) {
        guard !isBusy else { return }
        isBusy = true
        render()
        work.async { [weak self] in
            let result = CLI.run(arguments)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isBusy = false
                if result.succeeded {
                    onSuccess(result)
                } else {
                    self.report(title: "ssh-socks-edge failed", message: result.failureMessage)
                }
                self.refresh()
                self.render()
            }
        }
    }

    @objc private func toggleTunnel() {
        perform([state.isRunning ? "--stop" : "--start"]) { _ in }
    }

    @objc private func openEdge() {
        perform([]) { _ in }
    }

    @objc private func showExitIP() {
        perform(["--ip"]) { [weak self] result in
            let ip = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            self?.report(title: "Exit IP", message: ip.isEmpty ? "no address returned" : ip)
        }
    }

    /// An LSUIElement process is not frontmost, so an alert would open behind
    /// whatever the user is looking at unless it activates first.
    private func report(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = title == "Exit IP" ? .informational : .warning
        alert.runModal()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

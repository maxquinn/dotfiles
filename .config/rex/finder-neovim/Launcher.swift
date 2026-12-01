import AppKit

private struct LaunchError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private struct Rex {
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private let nvim = "/opt/homebrew/bin/nvim"

    private struct Clients: Decodable {
        struct Client: Decodable {
            struct Info: Decodable { let kind: String?; let platform: String? }
            struct Principal: Decodable { let pid: Int32? }
            let client_id: String
            let info: Info?
            let principal: Principal?
            let connection_state: String?
        }
        let clients: [Client]
    }

    private struct Session: Decodable { let session_id: String }

    private func run(_ args: [String]) throws -> Data {
        let executable = home.appendingPathComponent(
            "Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"
        )
        let socket = home.appendingPathComponent("Library/Application Support/rex/server.sock")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw LaunchError("Couldn’t find the Rex CLI at \(executable.path).")
        }

        let command = Process()
        let output = Pipe()
        command.executableURL = executable
        command.arguments = ["-S", "unix://\(socket.path)", "--timeout", "6s"] + args
        command.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("REX_") }
        command.standardOutput = output
        command.standardError = output
        try command.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        command.waitUntilExit()
        guard command.terminationStatus == 0 else {
            throw LaunchError(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return data
    }

    func clientID(for pid: Int32) throws -> String {
        // Rex may have just launched; give its GUI client time to connect.
        for attempt in 0..<12 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.25) }
            let data = try run(["client", "ls", "--json"])
            if let client = try JSONDecoder().decode(Clients.self, from: data).clients.first(where: {
                $0.connection_state == "connected" && $0.info?.kind == "app" &&
                    $0.info?.platform == "macos" && $0.principal?.pid == pid
            }) { return client.client_id }
        }
        throw LaunchError("Rex opened, but its Mac client didn’t connect to the local server. Open a Rex window and try again.")
    }

    func open(_ file: URL, in client: String) throws {
        guard FileManager.default.isExecutableFile(atPath: nvim) else {
            throw LaunchError("Couldn’t find Neovim at \(nvim).")
        }
        let filename = file.lastPathComponent
            .components(separatedBy: .controlCharacters).joined(separator: " ")
        let title = "Edit: \(filename.prefix(72))"
        // Pass the file literally to Neovim, even if it contains shell metacharacters.
        let result = try run(["new", "--json", "--window", "Neovim", "--shell=none",
                              "-c", file.deletingLastPathComponent().path, title,
                              "--", nvim, "--", file.path])
        let session = try JSONDecoder().decode(Session.self, from: result)
        do {
            _ = try run(["-C", client, "do", "session.select", "session_id=\(session.session_id)"])
        } catch {
            throw LaunchError("Neovim started in ‘\(title)’. Select that session in Rex.\n\n\(error.localizedDescription)")
        }
    }
}

// macOS uses the same file type for TypeScript and MPEG transport streams.
// A real stream has a sync byte at the start of each fixed-size packet.
private func isTransportStream(_ file: URL) -> Bool {
    guard file.pathExtension.lowercased() == "ts",
          (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
          let handle = try? FileHandle(forReadingFrom: file) else { return false }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: 5 * 204) else { return false }
    return [188, 192, 204].contains { size in
        (0..<size).contains { offset in
            offset + 4 * size < data.count &&
                (0..<5).allSatisfy { data[offset + $0 * size] == 0x47 }
        }
    }
}

private final class Launcher: NSObject, NSApplicationDelegate {
    private var pending: [URL] = []
    private var opening = false
    private var idle: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !opening { quitWhenIdle() }
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        idle?.cancel()
        pending.append(contentsOf: filenames.map { URL(fileURLWithPath: $0) })
        sender.reply(toOpenOrPrint: .success)
        openPending()
    }

    private func openPending() {
        guard !opening, !pending.isEmpty else { return }
        opening = true
        let batch = pending
        pending.removeAll()
        let groups = Dictionary(grouping: batch, by: isTransportStream)
        let files = groups[false] ?? []
        if let videos = groups[true] {
            guard let player = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.QuickTimePlayerX") else {
                let errors = ["Couldn’t find QuickTime Player to open the .ts video."]
                if files.isEmpty { finish(errors) }
                else { openInRex(files, errors: errors) }
                return
            }
            NSWorkspace.shared.open(videos, withApplicationAt: player, configuration: .init()) { _, error in
                DispatchQueue.main.async {
                    let errors = error.map { [$0.localizedDescription] } ?? []
                    if files.isEmpty { self.finish(errors) }
                    else { self.openInRex(files, errors: errors) }
                }
            }
        } else {
            openInRex(files, errors: [])
        }
    }

    private func openInRex(_ files: [URL], errors previousErrors: [String]) {
        guard let rexApp = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.superlogical.rex") else {
            finish(previousErrors + ["Couldn’t find Rex.app."])
            return
        }
        NSWorkspace.shared.openApplication(at: rexApp, configuration: .init()) { app, error in
            guard let pid = app?.processIdentifier else {
                DispatchQueue.main.async { self.finish(previousErrors + [error?.localizedDescription ?? "Couldn’t open Rex."]) }
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                var errors = previousErrors
                do {
                    let rex = Rex()
                    let client = try rex.clientID(for: pid)
                    for file in files {
                        do { try rex.open(file, in: client) }
                        catch { errors.append(error.localizedDescription) }
                    }
                } catch { errors.append(error.localizedDescription) }
                let messages = errors
                DispatchQueue.main.async { self.finish(messages) }
            }
        }
    }

    private func finish(_ errors: [String]) {
        if !errors.isEmpty {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = "Neovim in Rex"
            alert.informativeText = errors.joined(separator: "\n\n")
            alert.runModal()
        }
        opening = false
        if pending.isEmpty { quitWhenIdle() }
        else { openPending() }
    }

    private func quitWhenIdle() {
        idle?.cancel()
        let work = DispatchWorkItem { NSApp.terminate(nil) }
        idle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }
}

let app = NSApplication.shared
private let delegate = Launcher()
app.delegate = delegate
app.run()

import AppKit
import UniformTypeIdentifiers

// Run with swift associations.swift {scan|apply|verify} from this directory.
// Discover the real file types used by Launch Services; never set a generic
// handler for text/data, or inherit VS Code's directory association.
let workspace = NSWorkspace.shared
let files = FileManager.default
let app = files.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Neovim in Rex.app")
let protected = Set("htm html xhtml shtml txt md pdf jpg png svg csv command tool mts m2ts mp4 docx".split(separator: " ").map(String.init))
let specific = Set(["public.css", "public.json", "public.yaml", "public.xml", "public.patch-file"])
let generic: Set<UTType> = [.sourceCode, .script, .item, .data, .content, .text, .plainText]

func run(_ mode: String) async throws -> Bool {
    let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: URL(fileURLWithPath: "Info.plist")), format: nil)
    guard let info = plist as? [String: Any],
          let types = info["CFBundleDocumentTypes"] as? [[String: Any]] else { return false }
    let extensions = Set(types.flatMap { $0["CFBundleTypeExtensions"] as? [String] ?? [] })
    let scratch = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try files.createDirectory(at: scratch, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: scratch) }
    var seen = Set<String>()
    var succeeded = true
    for ext in extensions.union(protected).sorted() {
        let file = scratch.appendingPathComponent("sample.\(ext)")
        try Data().write(to: file)
        guard let type = try file.resourceValues(forKeys: [.contentTypeKey]).contentType else {
            print("No file type for .\(ext)")
            succeeded = false
            continue
        }
        let id = type.identifier
        let eligible = !protected.contains(ext) && !generic.contains(type) &&
            (type.isDynamic || type.conforms(to: .sourceCode) || specific.contains(id) ||
             (ext == "ts" && id == "public.mpeg-2-transport-stream"))
        switch mode {
        case "scan":
            print([ext, id, eligible ? "code" : "protected", workspace.urlForApplication(toOpen: file)?.path ?? "-"].joined(separator: "\t"))
        case "apply":
            guard eligible, seen.insert(id).inserted else { continue }
            do { try await workspace.setDefaultApplication(at: app, toOpenContentTypeOfFileAt: file) }
            catch {
                print("Couldn’t set .\(ext): \(error.localizedDescription)")
                succeeded = false
            }
        case "verify":
            if eligible && workspace.urlForApplication(toOpen: file) != app {
                print("Unexpected default for .\(ext): \(workspace.urlForApplication(toOpen: file)?.path ?? "none")")
                succeeded = false
            } else if protected.contains(ext) && workspace.urlForApplication(toOpen: file) == app {
                print("Protected type .\(ext) should not open in Neovim")
                succeeded = false
            }
        default:
            print("Expected scan, apply, or verify")
            return false
        }
    }
    if mode == "verify" && succeeded { print("Verified source and protected file associations.") }
    return succeeded
}

Task { @MainActor in
    do { exit(try await run(CommandLine.arguments.dropFirst().first ?? "") ? 0 : 1) }
    catch { print(error); exit(1) }
}
RunLoop.main.run()

import Foundation
import TrackFlowCore

// stdio MCP server for TrackFlow. stdout carries protocol messages only; everything else goes to stderr.
setvbuf(stdout, nil, _IOLBF, 0)
let database = URL(fileURLWithPath: Store.defaultPath)
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("trackflow-mcp: \(message)\n".utf8))
    exit(1)
}
/// The database file's identity; a restore swaps in a different file at the same path.
func fileNumber() -> UInt64? { (try? FileManager.default.attributesOfItem(atPath: database.path))?[.systemFileNumber] as? UInt64 }
// A restore is waiting for the app's next launch; writing now would be lost.
if DataExporter.restoreIsStaged(database: database) { fail("a restore is staged; open TrackFlow once to finish it") }
let server: MCPServer
var opened: UInt64?
do {
    server = MCPServer(name: "trackflow", version: "0.5.0", tools: TrackFlowTools.make(store: try Store()))
    opened = fileNumber()
} catch { fail("cannot open database: \(error)") }

// Replies follow the app's language setting (or the Mac's language).
let settings = try? Store()
while let line = readLine(strippingNewline: true) {
    guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
    L10n.apply(setting: (try? settings?.setting(L10n.settingKey)) ?? nil)
    // This process can live for hours inside an AI client. Never write into a database that is about to be
    // replaced, and follow the new file after a restore instead of the one moved aside.
    if DataExporter.restoreIsStaged(database: database) { fail("a restore was staged; reconnect after opening TrackFlow") }
    if let now = fileNumber(), now != opened {
        do { server.tools = TrackFlowTools.make(store: try Store()); opened = now }
        catch { fail("cannot reopen database: \(error)") }
    }
    if let response = server.handle(line) { FileHandle.standardOutput.write(Data((response + "\n").utf8)) }
}

// E2E helper: drives TrackFlow through the accessibility API (the terminal running it needs Accessibility permission).
//   ax press <title> [exact]     press a button; buttons inside an open sheet win over the window behind it
//   ax menu <menu> <item>        choose a menu-bar item, e.g. ax menu 表示 整理
//   ax row <text>                select the sidebar row containing <text>
//   ax has <text>                exit 0 when any element shows <text>
//   ax wait <text> <seconds>     wait until <text> shows (exit 1 on timeout)
//   ax gone <text> <seconds>     wait until <text> disappears
//   ax toggle <text>             press the checkbox whose title or row contains <text>
//   ax enabled <title>           print enabled=true|false for the first matching button
//   ax dump                      print every text in the windows (title, description, value), one per line
import AppKit
import ApplicationServices

let args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { fputs("usage: ax press|menu|row|has|wait|gone|toggle|enabled ...\n", stderr); exit(2) }
guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "local.trackflow.app").first else { fputs("TrackFlow is not running\n", stderr); exit(1) }
let root = AXUIElementCreateApplication(app.processIdentifier)

func attr(_ e: AXUIElement, _ a: String) -> AnyObject? { var v: AnyObject?; AXUIElementCopyAttributeValue(e, a as CFString, &v); return v }
func children(_ e: AXUIElement) -> [AXUIElement] { attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func role(_ e: AXUIElement) -> String { attr(e, kAXRoleAttribute) as? String ?? "" }
func texts(_ e: AXUIElement) -> [String] { [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute].compactMap { attr(e, $0) as? String } }
func all(_ e: AXUIElement, _ d: Int = 0, _ where_: (AXUIElement) -> Bool) -> [AXUIElement] {
    if d > 45 { return [] }
    var out = where_(e) ? [e] : []
    for c in children(e) { out += all(c, d + 1, where_) }
    return out
}
func matches(_ e: AXUIElement, _ t: String, exact: Bool) -> Bool { texts(e).contains { exact ? $0 == t : $0.contains(t) } }
/// Sheets first (a confirmation sheet covers a window that may hold a button with the same title).
func scopes() -> [AXUIElement] {
    let windows = attr(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
    let sheets = windows.flatMap { w in all(w) { role($0) == "AXSheet" } }
    return sheets.isEmpty ? windows : sheets
}
func has(_ t: String) -> Bool { !all(root) { matches($0, t, exact: false) }.isEmpty }

switch cmd {
case "press":
    let t = args[1], exact = args.count > 2
    for s in scopes() {
        if let b = all(s, 0, { role($0) == "AXButton" && matches($0, t, exact: exact) }).first {
            print("pressed:", texts(b).joined(separator: "|"), "enabled=\(attr(b, kAXEnabledAttribute) as? Bool ?? false)")
            exit(AXUIElementPerformAction(b, kAXPressAction as CFString) == .success ? 0 : 1)
        }
    }
    fputs("no button: \(t)\n", stderr); exit(1)
case "menu":
    guard let bar = attr(root, kAXMenuBarAttribute) as! AXUIElement?,
          let top = children(bar).first(where: { (attr($0, kAXTitleAttribute) as? String) == args[1] }) else { fputs("no menu \(args[1])\n", stderr); exit(1) }
    guard let item = all(top, 0, { role($0) == "AXMenuItem" && (attr($0, kAXTitleAttribute) as? String) == args[2] }).first else { fputs("no item \(args[2])\n", stderr); exit(1) }
    exit(AXUIElementPerformAction(item, kAXPressAction as CFString) == .success ? 0 : 1)
case "row":
    guard let r = all(root, 0, { role($0) == "AXRow" && !all($0, 0, { matches($0, args[1], exact: false) }).isEmpty }).first else { fputs("no row \(args[1])\n", stderr); exit(1) }
    exit(AXUIElementSetAttributeValue(r, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success ? 0 : 1)
case "has":
    exit(has(args[1]) ? 0 : 1)
case "wait", "gone":
    let deadline = Date().addingTimeInterval(Double(args[2]) ?? 10)
    while Date() < deadline {
        if has(args[1]) == (cmd == "wait") { exit(0) }
        Thread.sleep(forTimeInterval: 0.5)
    }
    exit(1)
case "toggle":
    // The checkbox whose nearest enclosing row/group shows <text> and holds no other checkbox.
    for b in all(root, 0, { role($0) == "AXCheckBox" }) {
        if matches(b, args[1], exact: false) { exit(AXUIElementPerformAction(b, kAXPressAction as CFString) == .success ? 0 : 1) }
        var node = b
        for _ in 0..<4 {
            guard let up = attr(node, kAXParentAttribute) else { break }
            node = up as! AXUIElement
            if all(node, 0, { role($0) == "AXCheckBox" }).count > 1 { break }
            if !all(node, 0, { matches($0, args[1], exact: false) }).isEmpty {
                exit(AXUIElementPerformAction(b, kAXPressAction as CFString) == .success ? 0 : 1)
            }
        }
    }
    fputs("no checkbox near \(args[1])\n", stderr); exit(1)
case "enabled":
    guard let b = all(root, 0, { role($0) == "AXButton" && matches($0, args[1], exact: false) }).first else { fputs("no button\n", stderr); exit(1) }
    print("enabled=\(attr(b, kAXEnabledAttribute) as? Bool ?? false)")
case "dump":
    var seen = Set<String>()
    // Windows only (the menu bar lists recent files and other apps).
    for e in (attr(root, kAXWindowsAttribute) as? [AXUIElement] ?? []).flatMap({ w in all(w, 0, { _ in true }) }) {
        for t in texts(e) where !t.isEmpty && seen.insert(t).inserted { print(t.replacingOccurrences(of: "\n", with: " ")) }
    }
default:
    fputs("unknown command \(cmd)\n", stderr); exit(2)
}

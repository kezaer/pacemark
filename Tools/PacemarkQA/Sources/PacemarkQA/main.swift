import AppKit
import ApplicationServices
import Display
import ScreenCaptureKit

struct Failure: LocalizedError {
    var errorDescription: String? { message }
    let message: String
    init(_ message: String) { self.message = message }
}

struct DisplayUnavailable: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

func permission(_ name: String) -> Failure {
    let pid = qaResponsiblePID()
    let owner = NSRunningApplication(processIdentifier: pid)
    if let url = owner?.bundleURL ?? owner?.executableURL {
        return Failure("\(name) permission required for \(owner?.localizedName ?? url.lastPathComponent) (\(url.path))")
    }
    var path = [CChar](repeating: 0, count: 4096)
    let length = proc_pidpath(pid, &path, UInt32(path.count))
    guard length > 0 else { return Failure("\(name) permission required for responsible process PID \(pid); executable path unavailable") }
    let url = URL(fileURLWithPath: String(decoding: path.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
    return Failure("\(name) permission required for \(url.lastPathComponent) (\(url.path))")
}

func value(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
    var result: CFTypeRef?
    AXUIElementCopyAttributeValue(node, key as CFString, &result)
    return result
}

func string(_ node: AXUIElement, _ key: String) -> String {
    value(node, key).map { String(describing: $0) } ?? ""
}

func walk(_ node: AXUIElement, depth: Int = 0, visit: (AXUIElement, Int) -> Void) {
    guard depth < 80 else { return }
    visit(node, depth)
    for child in value(node, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
        walk(child, depth: depth + 1, visit: visit)
    }
}

func performAction(named label: String, on element: AXUIElement) throws -> AXError {
    var actions: CFArray?
    AXUIElementCopyActionNames(element, &actions)
    let names = actions as? [String] ?? []
    guard let action = names.first(where: { name in
        var description: CFString?
        AXUIElementCopyActionDescription(element, name as CFString, &description)
        return name.contains(label) || (description as String?) == label
    }) else { throw Failure("Missing action \(label) among \(names)") }
    return AXUIElementPerformAction(element, action as CFString)
}

func drive(_ pid: pid_t, _ args: [String], _ window: String?) throws {
    guard AXIsProcessTrusted() else { throw permission("Accessibility") }
    let app = AXUIElementCreateApplication(pid)
    let windows = value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    let windowTitle = switch window {
    case "reset-confirmation": "QA Popover"
    case "settings-confirmation": "QA Settings"
    default: "QA \(window?.capitalized ?? "Settings")"
    }
    guard let fixture = windows.first(where: {
        let title = string($0, kAXTitleAttribute)
        return title == windowTitle || (window == nil && title == "QA Popover")
    }) else { throw Failure("QA window unavailable") }
    let root: AXUIElement
    if window == "reset-confirmation" {
        var confirmation: AXUIElement?
        walk(fixture) { node, _ in
            if string(node, kAXIdentifierAttribute) == "ledger.resetConfirmation" { confirmation = node }
        }
        root = try confirmation.unwrap("Reset confirmation unavailable")
    } else {
        root = fixture
    }
    if args.first == "check" {
        let expectNoCards = args == ["check", "--expect-no-cards"]
        let accounts = args == ["check", "--accounts"]
        guard args == ["check"] || expectNoCards || accounts else { throw Failure("Invalid check arguments") }
        try checkLayout(root, statusItem: window == "status",
                        expectNoCards: expectNoCards || window == "reset-confirmation", accounts: accounts)
        return
    }
    let target = args.first == "select-pane" ? "pane." + (args.dropFirst().first ?? "") : args.dropFirst().first
    var match: AXUIElement?
    walk(root) { node, depth in
        let id = string(node, kAXIdentifierAttribute), title = string(node, kAXTitleAttribute)
        let description = string(node, kAXDescriptionAttribute)
        if args.first == "tree" {
            let role = string(node, kAXRoleAttribute)
            let value = string(node, kAXValueAttribute)
            let valueDescription = role == kAXSliderRole ? string(node, kAXValueDescriptionAttribute) : ""
            print(String(repeating: " ", count: depth), role, id, title, description,
                  [value, valueDescription].filter { !$0.isEmpty }.joined(separator: " "))
        } else if match == nil && (id == target || title == target || description == target) { match = node }
    }
    if args == ["tree"] { return }
    guard let match else { throw Failure("Missing QA control: \(target ?? "")") }
    let result: AXError
    switch (args.first, args.count) {
    case ("press", 2): result = AXUIElementPerformAction(match, kAXPressAction as CFString)
    case ("action", 3): result = try performAction(named: args[2], on: match)
    case ("increment", 2): result = AXUIElementPerformAction(match, kAXIncrementAction as CFString)
    case ("decrement", 2): result = AXUIElementPerformAction(match, kAXDecrementAction as CFString)
    case ("select-pane", 2):
        var row = match
        while string(row, kAXRoleAttribute) != kAXRowRole {
            guard let parent = value(row, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            row = parent as! AXUIElement
        }
        result = AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanTrue)
    case ("set", 3):
        let newValue: CFTypeRef = value(match, kAXValueAttribute) is NSNumber
            ? NSNumber(value: try Double(args[2]).unwrap("Expected numeric AX value")) : args[2] as NSString
        result = AXUIElementSetAttributeValue(match, kAXValueAttribute as CFString, newValue)
    case ("scroll", 3):
        let edge = ["top": 0.0, "bottom": 1.0][args[2]]
        guard let fraction = edge ?? Double(args[2]), (0...1).contains(fraction) else {
            throw Failure("Expected top, bottom or a scroll fraction from 0 to 1")
        }
        if target == "popover.cards", edge != nil {
            result = try performAction(named: "QA scroll " + args[2], on: match)
        } else if let bar = value(match, kAXVerticalScrollBarAttribute) {
            result = AXUIElementSetAttributeValue(bar as! AXUIElement, kAXValueAttribute as CFString, NSNumber(value: fraction))
        } else {
            if string(match, kAXRoleAttribute) == kAXScrollAreaRole,
               (value(match, kAXChildrenAttribute) as? [AXUIElement]) != nil { return }
            throw Failure("No vertical scroll bar")
        }
    default: throw Failure("Invalid AX command")
    }
    guard result == .success else { throw Failure("AX action failed (\(result.rawValue))") }
}

extension Optional {
    func unwrap(_ message: String) throws -> Wrapped {
        guard let value = self else { throw Failure(message) }
        return value
    }
}

func displayShutdown() -> AsyncStream<Void> {
    signal(SIGTERM, SIG_IGN)
    let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    // The controller holds the write end and sends no data. Read readiness signals EOF.
    let controller = DispatchSource.makeReadSource(fileDescriptor: FileHandle.standardInput.fileDescriptor, queue: .main)
    return AsyncStream { continuation in
        termination.setEventHandler { continuation.finish() }
        controller.setEventHandler { continuation.finish() }
        continuation.onTermination = { _ in
            termination.cancel()
            controller.cancel()
        }
        termination.activate()
        controller.activate()
    }
}

func verifyDisplayDisconnected(_ id: CGDirectDisplayID) async throws {
    // Query from a fresh process after the display owner has disconnected.
    var displays = [CGDirectDisplayID](repeating: 0, count: 64)
    var count: UInt32 = 0
    for _ in 0..<20 {
        guard CGGetOnlineDisplayList(UInt32(displays.count), &displays, &count) == .success else {
            throw Failure("No online display list")
        }
        if !displays.prefix(Int(count)).contains(id) { return }
        try await Task.sleep(for: .milliseconds(100))
    }
    throw Failure("Virtual display did not disconnect")
}

func placeDisplay(_ id: CGDirectDisplayID, beside displays: ArraySlice<CGDirectDisplayID>, main: CGDirectDisplayID,
                  scale: Int) throws {
    let right = displays.map { CGDisplayBounds($0).maxX }.max() ?? 0
    let pixelWidth = 1512 * scale
    let pixelHeight = 982 * scale
    let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
    let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
    // WindowServer can restore the previous mode of this fixed display after reconnecting.
    guard let mode = modes.first(where: {
        $0.width == 1512 && $0.height == 982 && $0.pixelWidth == pixelWidth && $0.pixelHeight == pixelHeight
    }) else {
        let available = modes.map { "\($0.width)×\($0.height) at \($0.pixelWidth)×\($0.pixelHeight)" }
        throw Failure("No \(scale)x QA display mode; available: \(available)")
    }
    var config: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&config) == .success else { throw Failure("No display configuration") }
    guard CGConfigureDisplayWithDisplayMode(config, id, mode, nil) == .success,
          CGConfigureDisplayOrigin(config, id, Int32(right), 0) == .success else {
        CGCancelDisplayConfiguration(config)
        throw Failure("Cannot place virtual display")
    }
    let placement = CGCompleteDisplayConfiguration(config, .forSession)
    let bounds = CGDisplayBounds(id)
    let placedPixelWidth = CGDisplayCopyDisplayMode(id)?.pixelWidth ?? 0
    let otherBounds = displays.map { CGDisplayBounds($0) }
    // WindowServer can snap the origin to a different position on a virtual machine.
    guard placement == .success, CGMainDisplayID() == main, CGDisplayIsInMirrorSet(id) == 0,
          otherBounds.allSatisfy({ bounds.intersection($0).isEmpty }),
          bounds.size == CGSize(width: 1512, height: 982), placedPixelWidth == pixelWidth else {
        throw Failure("Virtual display placement failed (status \(placement.rawValue), requested x \(right), got \(bounds) at \(placedPixelWidth) pixels wide; existing displays: \(otherBounds))")
    }
}

func run() async throws {
    var args = Array(CommandLine.arguments.dropFirst())
    if args.count == 2, ["words", "words-fast"].contains(args[0]) {
        try captureWords(at: args[1], fastOnly: args[0] == "words-fast")
        return
    }
    if args.count == 4, args[0] == "ledger-footer", let scale = Int(args[3]) {
        try FooterCapture.check(imagePath: args[1], reportPath: args[2], scale: scale)
        return
    }
    if args.count == 2, args[0] == "display-disconnected", let id = UInt32(args[1]) {
        try await verifyDisplayDisconnected(id)
        return
    }
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    if args == ["display"] || args == ["display", "1x"] || args == ["display-smoke"] {
        guard let session, session["CGSSessionScreenIsLocked"] as? Bool != true else {
            throw DisplayUnavailable(reason: "Live window QA requires an unlocked graphical session")
        }
        let main = CGMainDisplayID()
        var screens = [CGDirectDisplayID](repeating: 0, count: 64), count: UInt32 = 0
        guard CGGetActiveDisplayList(64, &screens, &count) == .success, count > 0, main != 0 else {
            throw DisplayUnavailable(reason: "No active desktop is available to this process")
        }
        guard count < screens.count else { throw Failure("Display list is too large") }
        guard !screens.prefix(Int(count)).contains(where: isQADisplay) else {
            throw Failure("A Pacemark QA display is already in use")
        }
        let existingDisplays = screens.prefix(Int(count))
        let shutdown = displayShutdown()
        var unavailable = false
        let scale = args == ["display", "1x"] ? 1 : 2
        let id = createQADisplay(scale == 2, &unavailable)
        defer { destroyQADisplay() }
        if unavailable {
            throw DisplayUnavailable(reason: "CoreGraphics could not create a virtual display in this session")
        }
        guard id != 0, isQADisplay(id), id != main, CGMainDisplayID() == main, CGDisplayIsInMirrorSet(id) == 0 else {
            throw Failure("Separate virtual display unavailable")
        }
        if args.first == "display" {
            try placeDisplay(id, beside: existingDisplays, main: main, scale: scale)
        }
        print(id)
        fflush(nil)
        for await _ in shutdown {}
        return
    }
    guard session?["CGSSessionScreenIsLocked"] as? Bool != true else {
        throw Failure("macOS session locked. Live window QA requires an unlocked desktop.")
    }
    guard args.count >= 3, let pid = Int32(args.removeFirst()), let id = UInt32(args.removeFirst()),
          id != CGMainDisplayID(), isQADisplay(id), CGDisplayIsInMirrorSet(id) == 0
    else { throw Failure("Expected the active QA display and PID") }
    guard let owner = NSRunningApplication(processIdentifier: pid),
          owner.bundleIdentifier == "org.pacemark.qa.fixture",
          owner.bundleURL?.lastPathComponent == "QA Fixture.app" else { throw Failure("PID is not a QA fixture") }
    if args == ["placement"] {
        let display = CGDisplayBounds(id)
        let main = CGDisplayBounds(CGMainDisplayID())
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let fixtureWindows = windows.filter { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid }
        guard !fixtureWindows.isEmpty else { throw Failure("No visible QA windows") }
        for window in fixtureWindows {
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  display.contains(frame), !main.intersects(frame)
            else { throw Failure("QA window outside the separate virtual display") }
        }
        print("\(fixtureWindows.count) QA windows on virtual display \(id)")
        return
    }
    if args.first == "key" {
        guard args.count == 2, ["return", "escape"].contains(args[1]) else {
            throw Failure("Expected key return or key escape")
        }
        // The inactive fixture dispatches the keystroke inside AppKit. Global focus stays put.
        DistributedNotificationCenter.default().postNotificationName(
            .init("org.pacemark.qa.settings-key"), object: String(pid), userInfo: ["key": args[1]], deliverImmediately: true
        )
        return
    }
    if args.first == "mouse" {
        let mouse: [String: Any]
        if args == ["mouse", "cursor"] {
            mouse = ["phase": "cursor"]
        } else {
            guard args.count == 4, ["move", "down", "drag", "up", "click"].contains(args[1]),
                  let x = Double(args[2]), let y = Double(args[3]), x.isFinite, y.isFinite else {
                throw Failure("Expected mouse cursor or mouse move|down|drag|up|click x y from the QA popover's top left")
            }
            mouse = ["phase": args[1], "x": x, "y": y]
        }
        // Dispatch only inside the fixture process. No WindowServer pointer events are posted.
        DistributedNotificationCenter.default().postNotificationName(
            .init("org.pacemark.qa.popover-mouse"), object: String(pid),
            userInfo: mouse, deliverImmediately: true
        )
        return
    }
    var window: String?
    if let i = args.firstIndex(of: "--window") {
        guard i + 1 < args.count,
              ["settings", "popover", "popover-edge", "gallery", "status", "callout", "comparison", "reference",
               "reset-confirmation", "settings-confirmation"].contains(args[i + 1])
        else { throw Failure("Invalid window") }
        window = args[i+1]
        args.removeSubrange(i...i+1)
    }
    if args.first == "check" { try drive(pid, args, window); return }
    if args.first == "ax" { try drive(pid, Array(args.dropFirst()), window); return }
    guard args.count == 2, args[0] == "shot" else { throw Failure("Expected shot or ax") }
    guard CGPreflightScreenCaptureAccess() else { throw permission("Screen Recording") }
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    let display = try content.displays.first { $0.displayID == id }.unwrap("QA display unavailable")
    let filter = SCContentFilter(display: display, excludingWindows: [])
    let config = SCStreamConfiguration()
    let size: CGSize
    if let window {
        let targetTitle = switch window {
        case "comparison": "QA Callout"
        case "popover-edge": "QA Popover"
        case "reset-confirmation": "QA Popover"
        case "settings-confirmation": "QA Settings"
        default: "QA \(window.capitalized)"
        }
        let target = try content.windows.first {
            $0.owningApplication?.processID == pid && $0.title == targetTitle && display.frame.contains($0.frame)
        }.unwrap("QA window missing or outside display")
        // A desktop-independent capture loses the backdrop sampled by Liquid Glass
        // and includes the shadow child outside the panel. Capture the composited panel.
        var bounds = target.frame
        if window == "popover-edge" {
            bounds.size.height += CGFloat(FooterCapture.exteriorInset)
            guard display.frame.contains(bounds) else { throw Failure("QA popover edge outside display") }
        }
        if window == "reset-confirmation" || window == "settings-confirmation" {
            for child in content.windows where child.owningApplication?.processID == pid
                && child.windowID != target.windowID && (child.title?.isEmpty ?? true)
                && display.frame.contains(child.frame) && target.frame.intersects(child.frame) {
                bounds = bounds.union(child.frame)
            }
            bounds = bounds.insetBy(dx: -12, dy: 0).intersection(display.frame)
        }
        if window == "callout" || window == "comparison" {
            let status = try content.windows.first {
                $0.owningApplication?.processID == pid && $0.title == "QA Status" && display.frame.contains($0.frame)
            }.unwrap("QA status fixture missing or outside display")
            bounds = bounds.union(status.frame)
            if window == "comparison" {
                let reference = try content.windows.first {
                    $0.owningApplication?.processID == pid && $0.title == "QA Reference" && display.frame.contains($0.frame)
                }.unwrap("QA native popover missing or outside display")
                bounds = bounds.union(reference.frame)
            }
            bounds = bounds.insetBy(dx: -12, dy: -4)
            bounds.size.height += 12
            bounds = bounds.intersection(display.frame)
        }
        config.sourceRect = bounds.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        size = bounds.size
    } else {
        size = filter.contentRect.size
    }
    config.showsCursor = false
    config.width = Int(size.width * CGFloat(filter.pointPixelScale))
    config.height = Int(size.height * CGFloat(filter.pointPixelScale))
    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    let data = try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]).unwrap("PNG encoding failed")
    try data.write(to: URL(fileURLWithPath: args[1]), options: .atomic)
}

do { try await run() }
catch let error as DisplayUnavailable {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(77)
}
catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}

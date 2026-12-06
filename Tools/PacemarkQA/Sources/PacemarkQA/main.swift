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
    case "popover-edge", "reset-confirmation": "QA Popover"
    case "settings-confirmation": "QA Settings"
    case "comparison": "QA Callout"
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
    if args.first == "check" || args == ["geometry"] {
        let geometryOnly = args == ["geometry"]
        let expectNoCards = args == ["check", "--expect-no-cards"]
        let accounts = args == ["check", "--accounts"]
        guard args == ["check"] || geometryOnly || expectNoCards || accounts else { throw Failure("Invalid check arguments") }
        try checkLayout(root, statusItem: window == "status",
                        expectNoCards: expectNoCards || window == "reset-confirmation", accounts: accounts,
                        geometryOnly: geometryOnly)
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

func displayCommands() -> AsyncStream<Int> {
    signal(SIGTERM, SIG_IGN)
    let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    let controller = DispatchSource.makeReadSource(fileDescriptor: FileHandle.standardInput.fileDescriptor, queue: .main)
    return AsyncStream { continuation in
        termination.setEventHandler { continuation.finish() }
        // The controller sends single-byte scale commands. EOF ends display ownership.
        controller.setEventHandler {
            var byte: UInt8 = 0
            switch read(FileHandle.standardInput.fileDescriptor, &byte, 1) {
            case 1:
                if byte == 49 || byte == 50 { continuation.yield(Int(byte) - 48) }
            default:
                continuation.finish()
            }
        }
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

private let fixtureDisplaySize = CGSize(width: 1512, height: 982)

func validateDisplay(_ id: CGDirectDisplayID, scale: Int, main: CGDirectDisplayID = CGMainDisplayID()) throws {
    guard id != main, CGMainDisplayID() == main, CGDisplayIsActive(id) != 0,
          CGDisplayIsInMirrorSet(id) == 0, isQADisplay(id) else {
        throw Failure("Expected an active, separate, non-mirrored QA display")
    }
    let bounds = CGDisplayBounds(id)
    let mode = CGDisplayCopyDisplayMode(id)
    guard bounds.size == fixtureDisplaySize,
          mode?.pixelWidth == Int(bounds.width) * scale, mode?.pixelHeight == Int(bounds.height) * scale else {
        throw Failure("QA display mode does not match requested \(scale)x: \(bounds), \(mode?.pixelWidth ?? 0) × \(mode?.pixelHeight ?? 0) pixels")
    }
}

func validateWindows(_ pid: pid_t, display: CGRect) throws -> [[String: Any]] {
    let main = CGDisplayBounds(CGMainDisplayID())
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] ?? []
    let fixtureWindows = windows.filter { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid }
    guard !fixtureWindows.isEmpty else { throw Failure("No visible QA windows") }
    return try fixtureWindows.map { window in
        guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds),
              !frame.isEmpty, display.contains(frame), !main.intersects(frame)
        else { throw Failure("QA window outside the separate virtual display") }
        return ["windowID": window[kCGWindowNumber as String] ?? 0,
                "title": window[kCGWindowName as String] ?? "",
                "frame": rectValues(frame.offsetBy(dx: -display.minX, dy: -display.minY))]
    }
}

private func rectValues(_ rect: CGRect) -> [CGFloat] {
    [rect.minX, rect.minY, rect.width, rect.height]
}

private func qaDisplayMode(_ id: CGDirectDisplayID, scale: Int) -> CGDisplayMode? {
    let width = Int(fixtureDisplaySize.width), height = Int(fixtureDisplaySize.height)
    let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
    let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
    // WindowServer can restore the previous mode of this fixed display after reconnecting.
    return modes.first {
        $0.width == width && $0.height == height && $0.pixelWidth == width * scale && $0.pixelHeight == height * scale
    }
}

private func resolveDisplayMode(_ id: CGDirectDisplayID, scale: Int) async throws -> CGDisplayMode {
    if let mode = qaDisplayMode(id, scale: scale) { return mode }
    guard reconfigureQADisplay(Int32(scale)) else {
        throw DisplayUnavailable(reason: "CoreGraphics rejected the in-place \(scale)x settings")
    }
    for _ in 0..<20 {
        if let mode = qaDisplayMode(id, scale: scale) { return mode }
        try await Task.sleep(for: .milliseconds(50))
    }
    throw DisplayUnavailable(reason: "No in-place \(scale)x mode")
}

func placeDisplay(_ id: CGDirectDisplayID, mode: CGDisplayMode, beside displays: ArraySlice<CGDirectDisplayID>,
                  main: CGDirectDisplayID, scale: Int) throws {
    let right = displays.map { CGDisplayBounds($0).maxX }.max() ?? 0
    var config: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&config) == .success else { throw Failure("No display configuration") }
    guard CGConfigureDisplayWithDisplayMode(config, id, mode, nil) == .success,
          CGConfigureDisplayOrigin(config, id, Int32(right), 0) == .success else {
        CGCancelDisplayConfiguration(config)
        throw Failure("Cannot place virtual display")
    }
    let placement = CGCompleteDisplayConfiguration(config, .forSession)
    let bounds = CGDisplayBounds(id)
    let otherBounds = displays.map { CGDisplayBounds($0) }
    // WindowServer can snap the origin to a different position on a virtual machine.
    guard placement == .success, otherBounds.allSatisfy({ bounds.intersection($0).isEmpty }) else {
        throw DisplayUnavailable(reason: "Virtual display placement failed (status \(placement.rawValue), requested x \(right), got \(bounds); existing displays: \(otherBounds))")
    }
    try validateDisplay(id, scale: scale, main: main)
}

private func changeScale(_ id: CGDirectDisplayID, scale: Int, main: CGDirectDisplayID,
                         origin: CGPoint, beside displays: ArraySlice<CGDirectDisplayID>) async throws {
    guard id != main, CGMainDisplayID() == main, CGDisplayIsActive(id) != 0,
          CGDisplayIsInMirrorSet(id) == 0, isQADisplay(id) else {
        throw Failure("QA display is no longer separate and active")
    }
    let mode = try await resolveDisplayMode(id, scale: scale)
    var config: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&config) == .success else { throw Failure("No display configuration") }
    guard CGConfigureDisplayWithDisplayMode(config, id, mode, nil) == .success,
          CGConfigureDisplayOrigin(config, id, Int32(origin.x), Int32(origin.y)) == .success else {
        CGCancelDisplayConfiguration(config)
        throw DisplayUnavailable(reason: "Cannot select the in-place \(scale)x mode")
    }
    guard CGCompleteDisplayConfiguration(config, .forSession) == .success else {
        throw DisplayUnavailable(reason: "Cannot commit the in-place \(scale)x mode")
    }
    let bounds = CGDisplayBounds(id)
    guard bounds.origin == origin, displays.allSatisfy({ !bounds.intersects(CGDisplayBounds($0)) }) else {
        throw Failure("QA display moved or overlapped another display during the scale change")
    }
    let currentMode = CGDisplayCopyDisplayMode(id)
    guard currentMode?.pixelWidth == mode.pixelWidth, currentMode?.pixelHeight == mode.pixelHeight else {
        throw DisplayUnavailable(reason: "WindowServer did not retain the in-place \(scale)x mode")
    }
    try validateDisplay(id, scale: scale, main: main)
}

func run() async throws {
    var args = Array(CommandLine.arguments.dropFirst())
    if args == ["preflight"] || args == ["preflight", "--accessibility-only"] {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session["CGSSessionScreenIsLocked"] as? Bool != true else {
            throw DisplayUnavailable(reason: "Live window QA requires an unlocked graphical session")
        }
        guard AXIsProcessTrusted() else { throw DisplayUnavailable(reason: permission("Accessibility").message) }
        if args == ["preflight"], !CGPreflightScreenCaptureAccess() {
            throw DisplayUnavailable(reason: permission("Screen Recording").message)
        }
        return
    }
    if args == ["text-metrics"] {
        try textMetrics()
        return
    }
    if args.count == 2, ["words", "words-fast"].contains(args[0]) {
        try captureWords(at: args[1], fastOnly: args[0] == "words-fast")
        return
    }
    if args.count == 4 || (args.count == 5 && args[4] == "--json"),
       args[0] == "ledger-footer", let scale = Int(args[3]) {
        let report = args[2] == "-" ? FileHandle.standardInput.readDataToEndOfFile()
            : try Data(contentsOf: URL(fileURLWithPath: args[2]))
        let measurement = try FooterCapture.measure(imagePath: args[1], reportData: report, scale: scale)
        if args.last == "--json" {
            print(String(decoding: try JSONEncoder().encode(measurement), as: UTF8.self))
        } else {
            print(measurement.description)
            if let violation = measurement.violations.first { throw Failure(violation) }
        }
        return
    }
    if args.count == 2, args[0] == "display-disconnected", let id = UInt32(args[1]) {
        try await verifyDisplayDisconnected(id)
        return
    }
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    if args == ["display", "1x"] { args = ["display", "--scale", "1"] }
    var scale = 2
    if let i = args.firstIndex(of: "--scale") {
        guard args.indices.contains(i + 1), let requested = Int(args[i + 1]), [1, 2].contains(requested) else {
            throw Failure("Expected --scale 1 or --scale 2")
        }
        scale = requested
        args.removeSubrange(i...i + 1)
    }
    if args.count == 2, args[0] == "display-mode", let id = UInt32(args[1]) {
        try validateDisplay(id, scale: scale)
        return
    }
    var existingOwner: CGDirectDisplayID?
    if args.count == 3, args[0] == "display", args[1] == "--beside-owned-display",
       let id = UInt32(args[2]) {
        existingOwner = id
        args.removeLast(2)
    }
    if args == ["display"] || args == ["display-smoke"] {
        guard let session, session["CGSSessionScreenIsLocked"] as? Bool != true else {
            throw DisplayUnavailable(reason: "Live window QA requires an unlocked graphical session")
        }
        let main = CGMainDisplayID()
        var screens = [CGDirectDisplayID](repeating: 0, count: 64), count: UInt32 = 0
        guard CGGetActiveDisplayList(64, &screens, &count) == .success, count > 0, main != 0 else {
            throw DisplayUnavailable(reason: "No active desktop is available to this process")
        }
        guard count < screens.count else { throw Failure("Display list is too large") }
        let existingDisplays = screens.prefix(Int(count))
        guard existingDisplays.filter(isQADisplay) == (existingOwner.map { [$0] } ?? []) else {
            throw Failure("The QA display list does not match this run's owned displays")
        }
        let commands = displayCommands()
        var unavailable = false
        let fallback = existingOwner != nil
        // A HiDPI descriptor can advertise both backing modes on one display.
        let id = createQADisplay(Int32(fallback ? scale : 2), fallback, &unavailable)
        defer { destroyQADisplay() }
        if unavailable {
            throw DisplayUnavailable(reason: "CoreGraphics could not create a virtual display in this session")
        }
        guard id != 0, isQADisplay(id), id != existingOwner, id != main,
              CGMainDisplayID() == main, CGDisplayIsInMirrorSet(id) == 0 else {
            throw Failure("Separate virtual display unavailable")
        }
        let mode = try await resolveDisplayMode(id, scale: scale)
        if args == ["display"] {
            try placeDisplay(id, mode: mode, beside: existingDisplays, main: main, scale: scale)
        } else {
            guard CGDisplaySetDisplayMode(id, mode, nil) == .success else {
                throw DisplayUnavailable(reason: "WindowServer could not select the QA display's \(scale)x mode")
            }
            try validateDisplay(id, scale: scale, main: main)
        }
        print(id)
        fflush(nil)
        let origin = CGDisplayBounds(id).origin
        for await requestedScale in commands {
            do {
                try await changeScale(id, scale: requestedScale, main: main, origin: origin, beside: existingDisplays)
                print("ready \(requestedScale)")
            } catch let error as DisplayUnavailable {
                print("unavailable \(error.reason)")
            } catch {
                print("failed \(error.localizedDescription)")
            }
            fflush(nil)
        }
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
    try validateDisplay(id, scale: scale)
    if args == ["placement"] {
        let windows = try validateWindows(pid, display: CGDisplayBounds(id))
        print("\(windows.count) QA windows on virtual display \(id) at \(scale)x")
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
              ["settings", "popover", "popover-edge", "gallery", "status", "callout", "comparison", "import", "reference",
               "reset-confirmation", "settings-confirmation"].contains(args[i + 1])
        else { throw Failure("Invalid window") }
        window = args[i+1]
        args.removeSubrange(i...i+1)
    }
    if args.first == "check" || args == ["geometry"] { try drive(pid, args, window); return }
    if args.first == "ax" { try drive(pid, Array(args.dropFirst()), window); return }
    var contentWidth: CGFloat?
    if let i = args.firstIndex(of: "--content-width") {
        guard args.indices.contains(i + 1), let parsed = Double(args[i + 1]), parsed.isFinite, parsed > 0,
              window == "settings" || window == "popover" else { throw Failure("Invalid fixture content width") }
        contentWidth = CGFloat(parsed)
        args.removeSubrange(i...i + 1)
    }
    guard args.count == 2, args[0] == "shot" else { throw Failure("Expected shot or ax") }
    guard CGPreflightScreenCaptureAccess() else { throw permission("Screen Recording") }
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    let display = try content.displays.first { $0.displayID == id }.unwrap("QA display unavailable")
    let screenBounds = CGDisplayBounds(id)
    guard display.frame == screenBounds else { throw Failure("Capture display bounds changed") }
    let windows = try validateWindows(pid, display: screenBounds)
    let fixtureContent = content.windows.filter { $0.owningApplication?.processID == pid }
    guard !fixtureContent.isEmpty, fixtureContent.allSatisfy({ screenBounds.contains($0.frame) }) else {
        throw Failure("Fixture content is missing or outside the QA display")
    }
    let filter = SCContentFilter(display: display, including: fixtureContent)
    guard filter.pointPixelScale == Float(scale), filter.contentRect.size == screenBounds.size else {
        throw Failure("ScreenCaptureKit reports unexpected display scale or dimensions")
    }
    let config = SCStreamConfiguration()
    var bounds = screenBounds
    var targetFrame: CGRect?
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
        bounds = target.frame
        targetFrame = target.frame
        if let contentWidth {
            // AppKit rounds the native panel to a full point. The fixture's
            // hosting view retains the exact half-point proposal at 2x.
            guard contentWidth <= bounds.width, bounds.width - contentWidth < 1 else {
                throw Failure("Fixture content width does not match the panel")
            }
            bounds.size.width = contentWidth
        }
        if window == "popover-edge" {
            bounds.size.height += CGFloat(FooterCapture.exteriorInset)
            guard display.frame.contains(bounds) else { throw Failure("QA popover edge outside display") }
        }
        if window == "reset-confirmation" || window == "settings-confirmation" {
            let children = fixtureContent.filter { child in
                child.windowID != target.windowID && (child.title?.isEmpty ?? true)
                    && target.frame.intersects(child.frame)
            }
            // The AX controls can exist while the native popover is still being
            // presented. The enclosing shadow window alone cannot prove it is on screen.
            if window == "reset-confirmation", !children.contains(where: { !$0.frame.contains(target.frame) }) {
                throw Failure("QA reset confirmation hasn't reached the compositor")
            }
            for child in children {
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
    }
    // Snap the capture rectangle outwards to device pixels.
    let local = bounds.offsetBy(dx: -screenBounds.minX, dy: -screenBounds.minY)
    let pixels = local.applying(.init(scaleX: CGFloat(scale), y: CGFloat(scale))).integral
    let source = pixels.applying(.init(scaleX: 1 / CGFloat(scale), y: 1 / CGFloat(scale)))
    config.sourceRect = source
    config.showsCursor = false
    config.width = Int(pixels.width)
    config.height = Int(pixels.height)
    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    guard image.width == config.width, image.height == config.height else {
        throw Failure("Capture pixel dimensions do not match the selected scale")
    }
    let capturedOrigin = CGPoint(x: screenBounds.minX + source.minX, y: screenBounds.minY + source.minY)
    var metadata: [String: Any] = ["scale": scale, "displayID": id, "window": window ?? "display",
                                   "captureSizePixels": [image.width, image.height],
                                   "sourcePoints": rectValues(source), "fixtureWindows": windows,
                                   "desktopOrigin": [capturedOrigin.x, capturedOrigin.y]]
    if let contentWidth { metadata["contentWidthPoints"] = contentWidth }
    if let targetFrame {
        metadata["panelPoints"] = rectValues(targetFrame.offsetBy(dx: -capturedOrigin.x, dy: -capturedOrigin.y))
    }
    let data = try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]).unwrap("PNG encoding failed")
    let output = URL(fileURLWithPath: args[1])
    try data.write(to: output, options: .atomic)
    let json = try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
    try json.write(to: output.deletingPathExtension().appendingPathExtension("capture.json"), options: .atomic)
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

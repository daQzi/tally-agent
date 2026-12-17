import AppKit
import ApplicationServices
import DingPinCore
import Foundation

public enum SilentAXTextOutcome: Sendable, Equatable {
    case insertedAndSubmitted
    case insertedNeedsSubmitKey
    case failed
}

@MainActor
public final class CapturedAXSnapshot {
    public let nodes: [AXCompactNode]
    public let elementMap: [Int: AXUIElement]
    public let textDigest: String
    public let isWindowMinimized: Bool

    public init(
        nodes: [AXCompactNode],
        elementMap: [Int: AXUIElement],
        textDigest: String,
        isWindowMinimized: Bool
    ) {
        self.nodes = nodes
        self.elementMap = elementMap
        self.textDigest = textDigest
        self.isWindowMinimized = isWindowMinimized
    }

    public func renderCompactPromptTable(maxChars: Int = 3400) -> String {
        var lines: [String] = []
        var total = 0
        for node in nodes {
            let line = node.renderLine()
            if total + line.count + 1 > maxChars {
                break
            }
            lines.append(line)
            total += line.count + 1
        }
        return lines.joined(separator: "\n")
    }
}

/// Direct app-scoped Accessibility interactor for M3.5 zero-focus background passthrough.
/// Queries and invokes `AXPress`, `AXShowMenu`, scrollbar adjustment, and `AXSelectedText`
/// directly on background target PIDs without stealing foreground focus.
@MainActor
public final class SilentAccessibilityInteractor {
    private var enhancedUIBootstrappedPIDs: Set<Int32> = []

    public init() {}

    /// Enables `AXEnhancedUserInterface` lazily on background Chromium / Electron apps
    /// only when the user interacts with them, leaving the user's frontmost IDE untouched.
    public func bootstrapEnhancedUIIfNeeded(pid: Int32, capability: AppSilentCapability) {
        guard capability.needsAXEnhancedUIBootstrap,
              AXIsProcessTrusted(),
              !enhancedUIBootstrappedPIDs.contains(pid),
              NSWorkspace.shared.frontmostApplication?.processIdentifier != pid
        else {
            return
        }
        let appElement = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        enhancedUIBootstrappedPIDs.insert(pid)
    }

    public func trySilentAXClick(
        pid: Int32,
        atCGPoint point: CGPoint,
        isRightClick: Bool,
        capability: AppSilentCapability
    ) -> SilentDeliveryChannel? {
        guard AXIsProcessTrusted() else { return nil }
        bootstrapEnhancedUIIfNeeded(pid: pid, capability: capability)

        let appElement = AXUIElementCreateApplication(pid)
        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(appElement, Float(point.x), Float(point.y), &hitElement) == .success,
              var current = hitElement
        else {
            return nil
        }

        for _ in 0..<6 {
            let role = readStringAttribute(current, attribute: "AXRole") ?? ""
            let actions = readActionNames(current)

            if isRightClick {
                if actions.contains("AXShowMenu"),
                   AXUIElementPerformAction(current, "AXShowMenu" as CFString) == .success {
                    return .axShowMenu
                }
            } else if SilentPassthroughRouter.isActionableAXRole(role, actions: actions) {
                if AXUIElementPerformAction(current, "AXPress" as CFString) == .success {
                    return .axPress
                }
            }

            guard let parent = readElementAttribute(current, attribute: "AXParent") else {
                break
            }
            current = parent
        }
        return nil
    }

    public func trySilentAXScrollFallback(
        pid: Int32,
        atCGPoint point: CGPoint,
        deltaY: Int32,
        isPrecise: Bool
    ) -> Bool {
        guard AXIsProcessTrusted(), deltaY != 0 else { return false }
        let appElement = AXUIElementCreateApplication(pid)
        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(appElement, Float(point.x), Float(point.y), &hitElement) == .success,
              var current = hitElement
        else {
            return false
        }

        for _ in 0..<9 {
            let role = readStringAttribute(current, attribute: "AXRole") ?? ""
            if role == "AXScrollArea",
               let scrollBar = readElementAttribute(current, attribute: "AXVerticalScrollBar"),
               isAttributeSettable(scrollBar, attribute: "AXValue"),
               let currentValue = readDoubleAttribute(scrollBar, attribute: "AXValue") {
                let step = isPrecise ? -Double(deltaY) / 900.0 : -Double(deltaY) * 0.04
                let next = min(max(currentValue + step, 0.0), 1.0)
                if AXUIElementSetAttributeValue(scrollBar, "AXValue" as CFString, NSNumber(value: next)) == .success {
                    return true
                }
            }
            guard let parent = readElementAttribute(current, attribute: "AXParent") else {
                break
            }
            current = parent
        }
        return false
    }

    public func trySilentAXInsertText(pid: Int32, text: String) -> Bool {
        let outcome = trySilentAXSendText(
            pid: pid,
            text: text,
            submitHotkey: .none,
            anchorCGPoint: nil,
            capability: AppSilentCapability(
                isChromiumOrElectron: false,
                supportsSilentScroll: true,
                prefersAXPressForClick: true,
                supportsSilentPIDKeyboard: true,
                needsAXEnhancedUIBootstrap: false
            )
        )
        return outcome != .failed
    }

    public func trySilentAXSendText(
        pid: Int32,
        text: String,
        submitHotkey: SendSubmitHotkey,
        anchorCGPoint: CGPoint?,
        capability: AppSilentCapability
    ) -> SilentAXTextOutcome {
        guard AXIsProcessTrusted(), !text.isEmpty else { return .failed }
        bootstrapEnhancedUIIfNeeded(pid: pid, capability: capability)
        let appElement = AXUIElementCreateApplication(pid)

        var targetElement: AXUIElement?
        if let anchorCGPoint,
           let anchored = findEditableTextElement(in: appElement, atCGPoint: anchorCGPoint) {
            targetElement = anchored
        }
        if targetElement == nil,
           let focused = readElementAttribute(appElement, attribute: "AXFocusedUIElement") {
            let role = readStringAttribute(focused, attribute: "AXRole") ?? ""
            if SilentPassthroughRouter.isEditableTextAXRole(role) {
                targetElement = focused
            }
        }
        if targetElement == nil,
           let rootWindow = readElementAttribute(appElement, attribute: "AXFocusedWindow")
                ?? readElementArrayAttribute(appElement, attribute: "AXWindows").first {
            targetElement = findBestEditableTextElement(in: rootWindow)
        }

        guard let target = targetElement else { return .failed }
        return injectTextIntoElement(target, text: text, submitHotkey: submitHotkey, verifyReadBack: false)
    }

    /// Captures a compact indexed snapshot of a target window's AX controls and text nodes
    /// (including minimized/background windows when accessible) for AI silent Computer-Use.
    public func captureIndexedSnapshot(
        pid: Int32,
        matchingWindowTitle: String?,
        capability: AppSilentCapability,
        maxNodes: Int = 180
    ) -> CapturedAXSnapshot? {
        guard AXIsProcessTrusted() else { return nil }
        bootstrapEnhancedUIIfNeeded(pid: pid, capability: capability)
        let appElement = AXUIElementCreateApplication(pid)

        guard let rootWindow = resolveTargetWindowElement(in: appElement, matchingTitle: matchingWindowTitle) else {
            return nil
        }

        let isMinimized = readBoolAttribute(rootWindow, attribute: "AXMinimized") ?? false
        let interactiveRoles: Set<String> = [
            "AXButton", "AXLink", "AXMenuItem", "AXRadioButton", "AXPopUpButton",
            "AXCheckBox", "AXTabButton", "AXTextField", "AXTextArea", "AXSearchField",
            "AXComboBox", "AXStaticText"
        ]

        var queue: [(element: AXUIElement, depth: Int)] = [(rootWindow, 0)]
        var head = 0
        var nodes: [AXCompactNode] = []
        var elementMap: [Int: AXUIElement] = [:]
        var textLines: [String] = []
        var seenTextLines: Set<String> = []

        while head < queue.count && head < 420 && nodes.count < maxNodes {
            let current = queue[head]
            head += 1

            let role = readStringAttribute(current.element, attribute: "AXRole") ?? ""
            let title = [
                readStringAttribute(current.element, attribute: "AXTitle"),
                readStringAttribute(current.element, attribute: "AXDescription"),
                readStringAttribute(current.element, attribute: "AXPlaceholderValue")
            ]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
            let rawValue = (readStringAttribute(current.element, attribute: "AXValue") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let valueExcerpt = String(rawValue.prefix(80))

            let actions = readActionNames(current.element)
            let isEditable = SilentPassthroughRouter.isEditableTextAXRole(role)
            let isActionable = SilentPassthroughRouter.isActionableAXRole(role, actions: actions)
            let isEnabled = readBoolAttribute(current.element, attribute: "AXEnabled") ?? true

            if role == "AXStaticText" || isActionable || isEditable {
                let candidateText = !valueExcerpt.isEmpty ? valueExcerpt : title
                if !candidateText.isEmpty && seenTextLines.insert(candidateText).inserted && textLines.count < 80 {
                    textLines.append(candidateText)
                }
            }

            let shouldIndex = interactiveRoles.contains(role) &&
                (isActionable || isEditable || !title.isEmpty || !valueExcerpt.isEmpty)
            if shouldIndex {
                let nextIndex = nodes.count + 1
                let node = AXCompactNode(
                    index: nextIndex,
                    role: role,
                    title: String(title.prefix(48)),
                    valueExcerpt: valueExcerpt,
                    actions: actions.filter { $0 == "AXPress" || $0 == "AXConfirm" || $0 == "AXShowMenu" },
                    isEditable: isEditable,
                    isEnabled: isEnabled
                )
                nodes.append(node)
                elementMap[nextIndex] = current.element
            }

            if current.depth < 10 {
                let children = readElementArrayAttribute(current.element, attribute: "AXChildren")
                for child in children.prefix(48) {
                    if queue.count >= 420 { break }
                    queue.append((child, current.depth + 1))
                }
            }
        }

        return CapturedAXSnapshot(
            nodes: nodes,
            elementMap: elementMap,
            textDigest: textLines.joined(separator: "\n"),
            isWindowMinimized: isMinimized
        )
    }

    public func executeIndexedClick(index: Int, in snapshot: CapturedAXSnapshot) -> (ok: Bool, label: String) {
        guard let element = snapshot.elementMap[index] else {
            return (false, "索引 #\(index)")
        }
        let label = snapshot.nodes.first(where: { $0.index == index })?.title
        let displayLabel = (label?.isEmpty == false) ? label! : "#\(index)"
        let ok = AXUIElementPerformAction(element, "AXPress" as CFString) == .success
        return (ok, displayLabel)
    }

    public func executeIndexedSetText(
        index: Int,
        text: String,
        submitHotkey: SendSubmitHotkey,
        in snapshot: CapturedAXSnapshot
    ) -> SilentAXTextOutcome {
        guard let element = snapshot.elementMap[index] else {
            return .failed
        }
        return injectTextIntoElement(element, text: text, submitHotkey: submitHotkey, verifyReadBack: true)
    }

    /// Lightweight zero-screenshot AX text reader for minimized/hidden window watch fallback.
    public func readWindowTextForMinimizedWatch(
        pid: Int32,
        matchingWindowTitle: String?,
        capability: AppSilentCapability
    ) -> String? {
        guard let snapshot = captureIndexedSnapshot(
            pid: pid,
            matchingWindowTitle: matchingWindowTitle,
            capability: capability,
            maxNodes: 120
        ) else {
            return nil
        }
        let trimmed = snapshot.textDigest.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func injectTextIntoElement(
        _ target: AXUIElement,
        text: String,
        submitHotkey: SendSubmitHotkey,
        verifyReadBack: Bool
    ) -> SilentAXTextOutcome {
        if isAttributeSettable(target, attribute: "AXFocused") {
            _ = AXUIElementSetAttributeValue(target, "AXFocused" as CFString, kCFBooleanTrue)
        }

        var inserted = false
        if isAttributeSettable(target, attribute: "AXSelectedText") {
            inserted = AXUIElementSetAttributeValue(target, "AXSelectedText" as CFString, text as CFString) == .success
        }
        if !inserted && isAttributeSettable(target, attribute: "AXValue") {
            let current = readStringAttribute(target, attribute: "AXValue") ?? ""
            let nextValue = current.isEmpty ? text : (current + text)
            inserted = AXUIElementSetAttributeValue(target, "AXValue" as CFString, nextValue as CFString) == .success
        }
        guard inserted else { return .failed }

        if verifyReadBack {
            let updatedValue = readStringAttribute(target, attribute: "AXValue") ?? ""
            if !updatedValue.isEmpty && !updatedValue.contains(text) && isAttributeSettable(target, attribute: "AXValue") {
                _ = AXUIElementSetAttributeValue(target, "AXValue" as CFString, text as CFString)
            }
        }

        if submitHotkey == .none {
            return .insertedAndSubmitted
        }
        let actions = readActionNames(target)
        if actions.contains("AXConfirm"),
           AXUIElementPerformAction(target, "AXConfirm" as CFString) == .success {
            return .insertedAndSubmitted
        }
        return .insertedNeedsSubmitKey
    }

    private func resolveTargetWindowElement(in appElement: AXUIElement, matchingTitle: String?) -> AXUIElement? {
        let windows = readElementArrayAttribute(appElement, attribute: "AXWindows")
        let needle = (matchingTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !needle.isEmpty, !windows.isEmpty {
            if let exact = windows.first(where: { (readStringAttribute($0, attribute: "AXTitle") ?? "").lowercased() == needle }) {
                return exact
            }
            if let partial = windows.first(where: {
                let title = (readStringAttribute($0, attribute: "AXTitle") ?? "").lowercased()
                return !title.isEmpty && (title.contains(needle) || needle.contains(title))
            }) {
                return partial
            }
        }
        return readElementAttribute(appElement, attribute: "AXFocusedWindow") ?? windows.first
    }

    /// Never fall back to frontmost, menus or coordinates for a remote approval.
    func performStudioAction(_ action: String, pid: Int32, windowID: UInt32, title: String) -> Bool {
        guard AXIsProcessTrusted(), let window = AXWindowLookup.find(pid: pid, windowID: windowID, frame: nil),
              AXWindowLookup.windowID(of: window) == windowID,
              WindowDiscovery.matchesTitle(title, window: windowID, pid: pid) else { return false }
        if action == "raise" {
            guard AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success else { return false }
            AXWindowLookup.activateProcess(pid, windowID: windowID)
            return true
        }
        guard action == "refresh" else { return false }
        let names = ["refresh", "reload", "reload this page", "刷新", "重新加载此页", "重新加载"]
        var queue = [window], index = 0, button: AXUIElement?
        let deadline = ProcessInfo.processInfo.systemUptime + 0.8
        while index < queue.count {
            guard queue.count <= 500, ProcessInfo.processInfo.systemUptime < deadline else { return false }
            let node = queue[index]; index += 1
            let role = readStringAttribute(node, attribute: "AXRole")
            if role == "AXWebArea" { continue }
            if role == "AXButton" {
                let labels = ["AXTitle", "AXDescription"].compactMap { readStringAttribute(node, attribute: $0)?.lowercased() }
                if labels.contains(where: names.contains) {
                    guard button == nil else { return false }
                    button = node
                }
            } else { queue += readElementArrayAttribute(node, attribute: "AXChildren") }
        }
        guard let button, readBoolAttribute(button, attribute: "AXEnabled") == true,
              let owner = readElementAttribute(button, attribute: "AXWindow"), AXWindowLookup.windowID(of: owner) == windowID,
              WindowDiscovery.matchesTitle(title, window: windowID, pid: pid) else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    public func trySilentAXBrowserRefresh(pid: Int32, capability: AppSilentCapability) -> Bool {
        let targets = ["reload this page", "reload", "重新加载此页", "重新加载", "刷新"]
        for needle in targets {
            if trySilentAXClickButton(pid: pid, matchingText: needle, capability: capability) {
                return true
            }
        }
        guard AXIsProcessTrusted() else { return false }
        let appElement = AXUIElementCreateApplication(pid)
        guard let menuBar = readElementAttribute(appElement, attribute: "AXMenuBar") else {
            return false
        }
        var queue: [(AXUIElement, Int)] = [(menuBar, 0)]
        var head = 0
        while head < queue.count && head < 140 {
            let (el, depth) = queue[head]
            head += 1
            let role = readStringAttribute(el, attribute: "AXRole") ?? ""
            if role == "AXMenuItem" {
                let titles = [
                    readStringAttribute(el, attribute: "AXTitle"),
                    readStringAttribute(el, attribute: "AXDescription")
                ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                if titles.contains(where: { t in targets.contains(where: { t.contains($0) }) }),
                   readActionNames(el).contains("AXPress"),
                   AXUIElementPerformAction(el, "AXPress" as CFString) == .success {
                    return true
                }
            }
            if depth < 3 {
                for child in readElementArrayAttribute(el, attribute: "AXChildren").prefix(30) {
                    if queue.count >= 140 { break }
                    queue.append((child, depth + 1))
                }
            }
        }
        return false
    }

    /// Searches visible AX hierarchy of `pid` (bounded BFS) for a clickable button/link/menuitem
    /// matching `matchingText` and invokes `AXPress` without stealing foreground focus.
    public func trySilentAXClickButton(
        pid: Int32,
        matchingText: String,
        capability: AppSilentCapability
    ) -> Bool {
        let needle = matchingText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard AXIsProcessTrusted(), !needle.isEmpty else { return false }
        bootstrapEnhancedUIIfNeeded(pid: pid, capability: capability)

        let appElement = AXUIElementCreateApplication(pid)
        let rootWindow: AXUIElement? = readElementAttribute(appElement, attribute: "AXFocusedWindow")
            ?? readElementArrayAttribute(appElement, attribute: "AXWindows").first
        guard let rootWindow else { return false }

        let clickableRoles: Set<String> = [
            "AXButton", "AXLink", "AXMenuItem", "AXRadioButton",
            "AXPopUpButton", "AXCheckBox", "AXTabButton"
        ]

        var queue: [(element: AXUIElement, depth: Int)] = [(rootWindow, 0)]
        var head = 0
        let maxNodes = 220
        let maxDepth = 8
        var partialCandidate: AXUIElement?

        while head < queue.count && head < maxNodes {
            let current = queue[head]
            head += 1

            let role = readStringAttribute(current.element, attribute: "AXRole") ?? ""
            if clickableRoles.contains(role) {
                let actions = readActionNames(current.element)
                if actions.contains("AXPress") {
                    let labels = [
                        readStringAttribute(current.element, attribute: "AXTitle"),
                        readStringAttribute(current.element, attribute: "AXDescription"),
                        readStringAttribute(current.element, attribute: "AXValue")
                    ]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .filter { !$0.isEmpty }

                    if labels.contains(needle) {
                        if AXUIElementPerformAction(current.element, "AXPress" as CFString) == .success {
                            return true
                        }
                    } else if partialCandidate == nil,
                              labels.contains(where: { $0.contains(needle) || needle.contains($0) }) {
                        partialCandidate = current.element
                    }
                }
            }

            if current.depth < maxDepth {
                let children = readElementArrayAttribute(current.element, attribute: "AXChildren")
                for child in children.prefix(48) {
                    if queue.count >= maxNodes { break }
                    queue.append((child, current.depth + 1))
                }
            }
        }

        if let partialCandidate {
            return AXUIElementPerformAction(partialCandidate, "AXPress" as CFString) == .success
        }
        return false
    }

    // MARK: - Private AX Helpers

    private func readStringAttribute(_ element: AXUIElement, attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private func readDoubleAttribute(_ element: AXUIElement, attribute: String) -> Double? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let num = value as? NSNumber
        else {
            return nil
        }
        return num.doubleValue
    }

    private func readBoolAttribute(_ element: AXUIElement, attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let num = value as? NSNumber
        else {
            return nil
        }
        return num.boolValue
    }

    private func readElementAttribute(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let cfVal = value,
              CFGetTypeID(cfVal) == AXUIElementGetTypeID()
        else {
            return nil
        }
        return unsafeDowncast(cfVal, to: AXUIElement.self)
    }

    private func readElementArrayAttribute(_ element: AXUIElement, attribute: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let array = value as? [AXUIElement]
        else {
            return []
        }
        return array
    }

    private func readActionNames(_ element: AXUIElement) -> [String] {
        var namesRef: CFArray?
        guard AXUIElementCopyActionNames(element, &namesRef) == .success,
              let names = namesRef as? [String]
        else {
            return []
        }
        return names
    }

    private func findEditableTextElement(in appElement: AXUIElement, atCGPoint point: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(appElement, Float(point.x), Float(point.y), &hit) == .success,
              var current = hit
        else {
            return nil
        }
        for _ in 0..<7 {
            let role = readStringAttribute(current, attribute: "AXRole") ?? ""
            if SilentPassthroughRouter.isEditableTextAXRole(role) {
                return current
            }
            guard let parent = readElementAttribute(current, attribute: "AXParent") else {
                break
            }
            current = parent
        }
        return nil
    }

    private func findBestEditableTextElement(in rootWindow: AXUIElement) -> AXUIElement? {
        let hints = ["chat", "message", "prompt", "ask", "agent", "reply", "input", "消息", "回复", "发送", "输入", "提问"]
        var queue: [(element: AXUIElement, depth: Int)] = [(rootWindow, 0)]
        var head = 0
        var fallbackEditable: AXUIElement?
        while head < queue.count && head < 200 {
            let (el, depth) = queue[head]
            head += 1
            let role = readStringAttribute(el, attribute: "AXRole") ?? ""
            if SilentPassthroughRouter.isEditableTextAXRole(role) {
                let textMeta = [
                    readStringAttribute(el, attribute: "AXDescription"),
                    readStringAttribute(el, attribute: "AXTitle"),
                    readStringAttribute(el, attribute: "AXPlaceholderValue")
                ]
                .compactMap { $0?.lowercased() }
                .joined(separator: " ")

                if hints.contains(where: { textMeta.contains($0) }) {
                    return el
                }
                fallbackEditable = el
            }
            if depth < 8 {
                for child in readElementArrayAttribute(el, attribute: "AXChildren").prefix(44) {
                    if queue.count >= 200 { break }
                    queue.append((child, depth + 1))
                }
            }
        }
        return fallbackEditable
    }

    private func isAttributeSettable(_ element: AXUIElement, attribute: String) -> Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success else {
            return false
        }
        return settable.boolValue
    }
}

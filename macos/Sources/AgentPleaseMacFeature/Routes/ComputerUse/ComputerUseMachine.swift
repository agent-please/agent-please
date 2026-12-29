import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import OpenAPIRuntime
import ScreenCaptureKit

public actor ComputerUseMachine {
    public nonisolated enum Risk: String, CaseIterable, Equatable, Hashable, Sendable {
        case send
        case delete
        case purchase
        case credentials
        case permissionChange
        case install
    }

    public nonisolated struct Rect: Equatable, Sendable {
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    public nonisolated struct AppIdentity: Equatable, Sendable {
        public let bundleID: String
        public let name: String
        public let processIdentifier: Int32

        public init(bundleID: String, name: String, processIdentifier: Int32) {
            self.bundleID = bundleID
            self.name = name
            self.processIdentifier = processIdentifier
        }
    }

    public nonisolated struct Element: Equatable, Identifiable, Sendable {
        public let id: String
        public let role: String
        public let title: String?
        public let value: String?
        public let frame: Rect?
        public let actions: [String]
        public let isSecure: Bool

        public init(
            id: String,
            role: String,
            title: String?,
            value: String?,
            frame: Rect?,
            actions: [String],
            isSecure: Bool
        ) {
            self.id = id
            self.role = role
            self.title = title
            self.value = value
            self.frame = frame
            self.actions = actions
            self.isSecure = isSecure
        }
    }

    public nonisolated struct Observation: Equatable, Sendable {
        public let id: UUID
        public let app: AppIdentity
        public let windowTitle: String?
        public let focusedElementID: String?
        public let elements: [Element]
        public let screenshotJPEG: Data?
        public let capturedAt: Date

        public init(
            id: UUID = UUID(),
            app: AppIdentity,
            windowTitle: String?,
            focusedElementID: String?,
            elements: [Element],
            screenshotJPEG: Data?,
            capturedAt: Date = Date()
        ) {
            self.id = id
            self.app = app
            self.windowTitle = windowTitle
            self.focusedElementID = focusedElementID
            self.elements = elements
            self.screenshotJPEG = screenshotJPEG
            self.capturedAt = capturedAt
        }
    }

    public nonisolated enum Action: Equatable, Sendable {
        case press(elementID: String)
        case setValue(elementID: String, value: String)
        case typeText(String)
        case key(String, modifiers: [String])
        case scroll(direction: String, amount: Int)
        case clickPoint(x: Double, y: Double)
        case openApplication(bundleID: String)
        case openURL(URL)
        case finish(String)
        case needsInput(String)
        case escalate(String)
    }

    public nonisolated enum Decision: Equatable, Sendable {
        case act(Action)
        case done(String)
        case needsInput(String)
        case escalate(String)
    }

    public nonisolated struct Request: Equatable, Sendable {
        public let id: String
        public let goal: String
        public let inputs: [String: String]
        public let allowedRisks: Set<Risk>
        public let allowedBundleIDs: Set<String>
        public let targetBundleID: String?
        public let includeScreenshot: Bool
        public let maxSteps: Int

        public init(
            id: String = UUID().uuidString,
            goal: String,
            inputs: [String: String] = [:],
            allowedRisks: Set<Risk> = [],
            allowedBundleIDs: Set<String> = [],
            targetBundleID: String? = nil,
            includeScreenshot: Bool = false,
            maxSteps: Int = 30
        ) {
            self.id = id
            self.goal = goal
            self.inputs = inputs
            self.allowedRisks = allowedRisks
            self.allowedBundleIDs = allowedBundleIDs
            self.targetBundleID = targetBundleID
            self.includeScreenshot = includeScreenshot
            self.maxSteps = maxSteps
        }
    }

    public nonisolated struct PendingAction: Equatable, Sendable {
        public let action: Action
        public let risk: Risk

        public init(action: Action, risk: Risk) {
            self.action = action
            self.risk = risk
        }
    }

    public nonisolated struct Run: Equatable, Sendable {
        public let request: Request
        public var observation: Observation?
        public var approvedBundleIDs: Set<String>
        public var step: Int
        public var lastAction: Action?

        public init(
            request: Request,
            observation: Observation? = nil,
            approvedBundleIDs: Set<String>,
            step: Int = 0,
            lastAction: Action? = nil
        ) {
            self.request = request
            self.observation = observation
            self.approvedBundleIDs = approvedBundleIDs
            self.step = step
            self.lastAction = lastAction
        }
    }

    public nonisolated enum State: Equatable, Sendable {
        case idle
        case running(Run)
        case acting(Run)
        case requestingAppPermission(Run, AppIdentity)
        case confirming(Run, PendingAction)
        case needsInput(String)
        case escalated(String)
        case completed(String)
        case failed(String)
        case stopped
    }

    public nonisolated enum Event: Equatable, Sendable {
        case start(Request)
        case observationCaptured(
            runID: String,
            Result<Observation, DesktopFeatureError>
        )
        case decisionMade(runID: String, Result<Decision, DesktopFeatureError>)
        case confirmationResolved(runID: String, Bool)
        case actionPerformed(runID: String, Result<Bool, DesktopFeatureError>)
        case appPermissionResolved(runID: String, Bool)
        case stopRequested
        case userIntervened
    }

    public nonisolated enum Effect: Equatable, Sendable {
        case observe(
            runID: String,
            targetBundleID: String?,
            includeScreenshot: Bool
        )
        case decide(runID: String, Request, Observation, Int, Action?)
        case perform(runID: String, Action)
        case requestAppPermission(runID: String, AppIdentity)
    }

    public nonisolated struct Transition: Equatable, Sendable {
        public let state: State
        public let effects: [Effect]

        public init(state: State, effects: [Effect] = []) {
            self.state = state
            self.effects = effects
        }
    }

    public nonisolated struct Actors: Sendable {
        public var observe:
            @Sendable (String?, Bool) async throws -> Observation
        public var decide:
            @Sendable (Request, Observation, Int, Action?) async throws
                -> Decision
        public var perform: @Sendable (Action) async throws -> Void
        public var requestAppPermission: @Sendable (AppIdentity) async -> Bool

        public init(
            observe: @escaping @Sendable (String?, Bool) async throws
                -> Observation,
            decide: @escaping @Sendable (Request, Observation, Int, Action?) async throws
                -> Decision,
            perform: @escaping @Sendable (Action) async throws -> Void,
            requestAppPermission: @escaping @Sendable (AppIdentity) async -> Bool
        ) {
            self.observe = observe
            self.decide = decide
            self.perform = perform
            self.requestAppPermission = requestAppPermission
        }
    }

    public nonisolated let states: AsyncStream<State>
    private let continuation: AsyncStream<State>.Continuation
    private let actors: Actors
    public private(set) var state: State = .idle

    public init(actors: Actors) {
        var capturedContinuation: AsyncStream<State>.Continuation?
        states = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        continuation = capturedContinuation!
        self.actors = actors
    }

    public nonisolated static func instantDecision(
        for request: Request,
        step: Int
    ) -> Decision? {
        let goal = request.goal
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercased = goal.lowercased()
        let action: Action?
        switch lowercased {
        case "scroll down":
            action = .scroll(direction: "down", amount: 3)
        case "scroll up":
            action = .scroll(direction: "up", amount: 3)
        case "open safari":
            action = .openApplication(bundleID: "com.apple.Safari")
        case "open chrome", "open google chrome":
            action = .openApplication(bundleID: "com.google.Chrome")
        case "open finder":
            action = .openApplication(bundleID: "com.apple.finder")
        case "open mail":
            action = .openApplication(bundleID: "com.apple.mail")
        default:
            if lowercased.hasPrefix("search for ") {
                let query = goal.dropFirst("search for ".count)
                guard
                    let escaped = query.addingPercentEncoding(
                        withAllowedCharacters: .urlQueryAllowed
                    ),
                    let url = URL(
                        string: "https://www.google.com/search?q=\(escaped)"
                    )
                else {
                    return nil
                }
                action = .openURL(url)
            } else {
                action = nil
            }
        }
        guard let action else {
            return nil
        }
        if step > 0 {
            return .done("Completed \(goal)")
        }
        return .act(action)
    }

    private nonisolated static func risk(
        for action: Action,
        observation: Observation?
    ) -> Risk? {
        let element: Element?
        switch action {
        case let .press(elementID), let .setValue(elementID, _):
            element = observation?.elements.first { $0.id == elementID }
        default:
            element = nil
        }
        let text = [element?.title, element?.value]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")
        if ["send", "submit", "post", "publish", "share"].contains(where: text.contains) {
            return .send
        }
        if ["delete", "remove", "trash"].contains(where: text.contains) {
            return .delete
        }
        if ["buy", "purchase", "pay", "checkout", "subscribe"].contains(
            where: text.contains
        ) {
            return .purchase
        }
        if element?.isSecure == true {
            return .credentials
        }
        if case .typeText = action,
            let focusedID = observation?.focusedElementID,
            observation?.elements.first(where: { $0.id == focusedID })?.isSecure == true
        {
            return .credentials
        }
        return nil
    }

    public nonisolated static func transition(
        from state: State,
        on event: Event
    ) -> Transition {
        switch (state, event) {
        case let (.idle, .start(request)),
            let (.completed, .start(request)),
            let (.failed, .start(request)),
            let (.stopped, .start(request)),
            let (.needsInput, .start(request)),
            let (.escalated, .start(request)):
            let run = Run(
                request: request,
                approvedBundleIDs: request.allowedBundleIDs
            )
            return Transition(
                state: .running(run),
                effects: [
                .observe(
                    runID: request.id,
                    targetBundleID: request.targetBundleID,
                    includeScreenshot: request.includeScreenshot
                )
            ]
            )
        case let (.running(run), .observationCaptured(runID, .success(observation)))
            where runID == run.request.id:
            var run = run
            run.observation = observation
            guard run.approvedBundleIDs.contains(observation.app.bundleID) else {
                return Transition(
                    state: .requestingAppPermission(run, observation.app),
                    effects: [
                        .requestAppPermission(
                            runID: runID,
                            observation.app
                        )
                    ]
                )
            }
            return Transition(
                state: .running(run),
                effects: [
                    .decide(
                        runID: runID,
                        run.request,
                        observation,
                        run.step,
                        run.lastAction
                    )
                ]
            )
        case let (.running(run), .observationCaptured(runID, .failure(error)))
            where runID == run.request.id:
            return Transition(state: .failed(error.message))
        case let (
            .requestingAppPermission(run, app),
            .appPermissionResolved(runID, granted)
        ) where runID == run.request.id:
            guard granted else {
                return Transition(
                    state: .failed("Permission to control \(app.name) was declined.")
                )
            }
            var run = run
            run.approvedBundleIDs.insert(app.bundleID)
            guard let observation = run.observation else {
                return Transition(
                    state: .running(run),
                    effects: [
                        .observe(
                            runID: runID,
                            targetBundleID: run.request.targetBundleID,
                            includeScreenshot: run.request.includeScreenshot
                        )
                    ]
                )
            }
            return Transition(
                state: .running(run),
                effects: [
                    .decide(
                        runID: runID,
                        run.request,
                        observation,
                        run.step,
                        run.lastAction
                    )
                ]
            )
        case let (.running(run), .decisionMade(runID, .success(decision)))
            where runID == run.request.id:
            switch decision {
            case let .done(message):
                return Transition(state: .completed(message))
            case let .needsInput(question):
                return Transition(state: .needsInput(question))
            case let .escalate(reason):
                return Transition(state: .escalated(reason))
            case let .act(action):
                let risk = risk(for: action, observation: run.observation)
                if let risk, !run.request.allowedRisks.contains(risk) {
                    return Transition(
                        state: .confirming(
                            run,
                            PendingAction(action: action, risk: risk)
                        )
                    )
                }
                var run = run
                run.lastAction = action
                return Transition(
                    state: .acting(run),
                    effects: [.perform(runID: runID, action)]
                )
            }
        case let (.running(run), .decisionMade(runID, .failure(error)))
            where runID == run.request.id:
            return Transition(state: .failed(error.message))
        case let (.confirming(run, pending), .confirmationResolved(runID, approved))
            where runID == run.request.id:
            guard approved else {
                return Transition(
                    state: .failed(
                        "The \(pending.risk.rawValue) action was not approved."
                    )
                )
            }
            var run = run
            run.lastAction = pending.action
            return Transition(
                state: .acting(run),
                effects: [.perform(runID: runID, pending.action)]
            )
        case let (.acting(run), .actionPerformed(runID, .success))
            where runID == run.request.id:
            var run = run
            run.step += 1
            run.observation = nil
            guard run.step < run.request.maxSteps else {
                return Transition(
                    state: .failed("The computer-use step limit was reached.")
                )
            }
            return Transition(
                state: .running(run),
                effects: [
                    .observe(
                        runID: runID,
                        targetBundleID: run.request.targetBundleID,
                        includeScreenshot: run.request.includeScreenshot
                    )
                ]
            )
        case let (.acting(run), .actionPerformed(runID, .failure(error)))
            where runID == run.request.id:
            return Transition(state: .failed(error.message))
        case (.idle, .stopRequested),
            (.running, .stopRequested),
            (.acting, .stopRequested),
            (.requestingAppPermission, .stopRequested),
            (.confirming, .stopRequested),
            (.needsInput, .stopRequested),
            (.escalated, .stopRequested):
            return Transition(state: .stopped)
        case (.running, .userIntervened),
            (.acting, .userIntervened),
            (.requestingAppPermission, .userIntervened),
            (.confirming, .userIntervened):
            return Transition(state: .stopped)
        default:
            return Transition(state: state)
        }
    }

    public func send(_ event: Event) {
        let transition = Self.transition(from: state, on: event)
        state = transition.state
        continuation.yield(state)
        for effect in transition.effects {
            Task { [weak self] in
                await self?.run(effect)
            }
        }
    }

    private func run(_ effect: Effect) async {
        switch effect {
        case let .observe(runID, targetBundleID, includeScreenshot):
            do {
                send(
                    .observationCaptured(
                        runID: runID,
                        .success(
                            try await actors.observe(
                                targetBundleID,
                                includeScreenshot
                            )
                        )
                    )
                )
            } catch {
                send(
                    .observationCaptured(
                        runID: runID,
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case let .decide(runID, request, observation, step, lastAction):
            do {
                send(
                    .decisionMade(
                        runID: runID,
                        .success(
                            try await actors.decide(
                                request,
                                observation,
                                step,
                                lastAction
                            )
                        )
                    )
                )
            } catch {
                send(
                    .decisionMade(
                        runID: runID,
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case let .perform(runID, action):
            do {
                try await actors.perform(action)
                send(.actionPerformed(runID: runID, .success(true)))
            } catch {
                send(
                    .actionPerformed(
                        runID: runID,
                        .failure(DesktopFeatureError(error.localizedDescription))
                    )
                )
            }
        case let .requestAppPermission(runID, app):
            let granted = await actors.requestAppPermission(app)
            send(.appPermissionResolved(runID: runID, granted))
        }
    }
}

private final class AXElementBox: @unchecked Sendable {
    let element: AXUIElement

    init(_ element: AXUIElement) {
        self.element = element
    }
}

private actor NativeComputerUseController {
    private var elements: [String: AXElementBox] = [:]

    func observe(targetBundleID: String?, includeScreenshot: Bool) async throws
        -> ComputerUseMachine.Observation
    {
        let runningApplication: NSRunningApplication?
        if let targetBundleID {
            runningApplication = NSRunningApplication
                .runningApplications(withBundleIdentifier: targetBundleID)
                .first
        } else {
            runningApplication = await MainActor.run {
                NSWorkspace.shared.frontmostApplication
            }
        }
        guard let runningApplication,
            let bundleID = runningApplication.bundleIdentifier
        else {
            throw DesktopFeatureError("No controllable application is active.")
        }
        let applicationElement = AXUIElementCreateApplication(
            runningApplication.processIdentifier
        )
        let focusedWindow = axElementAttribute(
            applicationElement,
            kAXFocusedWindowAttribute
        )
        let root = focusedWindow ?? applicationElement
        var elements: [String: AXElementBox] = [:]
        var descriptors: [ComputerUseMachine.Element] = []
        let focusedElement = axElementAttribute(
            root,
            kAXFocusedUIElementAttribute
        )
        walk(root, path: "0", elements: &elements, descriptors: &descriptors)
        let focusedElementID = focusedElement.flatMap { focusedElement in
            elements.first { CFEqual($0.value.element, focusedElement) }?.key
        }
        self.elements = elements
        let windowTitle = stringAttribute(root, kAXTitleAttribute)
        let screenshot = includeScreenshot ? await captureScreenshot() : nil
        return ComputerUseMachine.Observation(
            app: ComputerUseMachine.AppIdentity(
                bundleID: bundleID,
                name: runningApplication.localizedName ?? bundleID,
                processIdentifier: runningApplication.processIdentifier
            ),
            windowTitle: windowTitle,
            focusedElementID: focusedElementID,
            elements: descriptors,
            screenshotJPEG: screenshot
        )
    }

    func perform(_ action: ComputerUseMachine.Action) async throws {
        switch action {
        case let .press(elementID):
            guard let element = elements[elementID]?.element else {
                throw DesktopFeatureError("The requested control is no longer available.")
            }
            let actions = actionNames(element)
            if actions.contains(kAXPressAction) {
                let result = AXUIElementPerformAction(
                    element,
                    kAXPressAction as CFString
                )
                guard result == .success else {
                    throw DesktopFeatureError("The control could not be pressed.")
                }
            } else if let frame = frame(for: element) {
                click(
                    x: frame.origin.x + frame.width / 2,
                    y: frame.origin.y + frame.height / 2
                )
            } else {
                throw DesktopFeatureError("The control cannot be pressed.")
            }
        case let .setValue(elementID, value):
            guard let element = elements[elementID]?.element else {
                throw DesktopFeatureError("The requested control is no longer available.")
            }
            AXUIElementSetAttributeValue(
                element,
                kAXFocusedAttribute as CFString,
                kCFBooleanTrue
            )
            let result = AXUIElementSetAttributeValue(
                element,
                kAXValueAttribute as CFString,
                value as CFString
            )
            guard result == .success else {
                throw DesktopFeatureError("The control's value could not be changed.")
            }
        case let .typeText(text):
            type(text)
        case let .key(key, modifiers):
            press(key, modifiers: modifiers)
        case let .scroll(direction, amount):
            scroll(direction: direction, amount: amount)
        case let .clickPoint(x, y):
            click(x: x, y: y)
        case let .openApplication(bundleID):
            guard let url = await MainActor.run(body: {
                NSWorkspace.shared.urlForApplication(
                    withBundleIdentifier: bundleID
                )
            }) else {
                throw DesktopFeatureError("The application is not installed.")
            }
            _ = try await NSWorkspace.shared.openApplication(
                at: url,
                configuration: NSWorkspace.OpenConfiguration()
            )
        case let .openURL(url):
            _ = await MainActor.run {
                NSWorkspace.shared.open(url)
            }
        case .finish, .needsInput, .escalate:
            return
        }
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        guard
            AXUIElementCopyAttributeValue(
                element,
                name as CFString,
                &value
            ) == .success
        else {
            return nil
        }
        return value
    }

    private func axElementAttribute(
        _ element: AXUIElement,
        _ name: String
    ) -> AXUIElement? {
        guard let value = attribute(element, name) else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func stringAttribute(
        _ element: AXUIElement,
        _ name: String
    ) -> String? {
        attribute(element, name) as? String
    }

    private func actionNames(_ element: AXUIElement) -> [String] {
        var actions: CFArray?
        guard AXUIElementCopyActionNames(element, &actions) == .success else {
            return []
        }
        return actions as? [String] ?? []
    }

    private func frame(for element: AXUIElement) -> CGRect? {
        guard
            let positionValue = attribute(element, kAXPositionAttribute),
            let sizeValue = attribute(element, kAXSizeAttribute),
            CFGetTypeID(positionValue) == AXValueGetTypeID(),
            CFGetTypeID(sizeValue) == AXValueGetTypeID()
        else {
            return nil
        }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard
            AXValueGetValue(
                positionValue as! AXValue,
                .cgPoint,
                &position
            ),
            AXValueGetValue(
                sizeValue as! AXValue,
                .cgSize,
                &size
            )
        else {
            return nil
        }
        return CGRect(origin: position, size: size)
    }

    private func walk(
        _ element: AXUIElement,
        path: String,
        elements: inout [String: AXElementBox],
        descriptors: inout [ComputerUseMachine.Element]
    ) {
        guard descriptors.count < 200 else {
            return
        }
        let role = stringAttribute(element, kAXRoleAttribute) ?? ""
        let title = stringAttribute(element, kAXTitleAttribute)
        let value = stringAttribute(element, kAXValueAttribute)
        let secure = role == "AXSecureTextField"
        var rect: ComputerUseMachine.Rect?
        if let frame = frame(for: element) {
            rect = ComputerUseMachine.Rect(
                x: frame.origin.x,
                y: frame.origin.y,
                width: frame.width,
                height: frame.height
            )
        }
        elements[path] = AXElementBox(element)
        descriptors.append(
            ComputerUseMachine.Element(
                id: path,
                role: role,
                title: title,
                value: secure ? nil : value,
                frame: rect,
                actions: actionNames(element),
                isSecure: secure
            )
        )
        guard let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement]
        else {
            return
        }
        for (index, child) in children.enumerated() {
            walk(
                child,
                path: "\(path).\(index)",
                elements: &elements,
                descriptors: &descriptors
            )
        }
    }

    private func captureScreenshot() async -> Data? {
        guard
            let content = try? await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            ),
            let display = content.displays.first
        else {
            return nil
        }
        let filter = SCContentFilter(
            display: display,
            excludingWindows: []
        )
        let configuration = SCStreamConfiguration()
        configuration.width = min(display.width, 1440)
        configuration.height = max(
            1,
            display.height * configuration.width / max(1, display.width)
        )
        configuration.showsCursor = false
        guard
            let image = try? await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: configuration
            )
        else {
            return nil
        }
        let bitmap = NSBitmapImageRep(cgImage: image)
        return bitmap.representation(
            using: .jpeg,
            properties: [.compressionFactor: 0.7]
        )
    }

    private func click(x: Double, y: Double) {
        let point = CGPoint(x: x, y: y)
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseDown,
            mouseCursorPosition: point,
            mouseButton: .left
        )
        let up = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseUp,
            mouseCursorPosition: point,
            mouseButton: .left
        )
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    private func type(_ text: String) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for character in text {
            let utf16 = Array(character.utf16)
            let down = CGEvent(
                keyboardEventSource: source,
                virtualKey: 0,
                keyDown: true
            )
            let up = CGEvent(
                keyboardEventSource: source,
                virtualKey: 0,
                keyDown: false
            )
            utf16.withUnsafeBufferPointer { buffer in
                down?.keyboardSetUnicodeString(
                    stringLength: buffer.count,
                    unicodeString: buffer.baseAddress
                )
                up?.keyboardSetUnicodeString(
                    stringLength: buffer.count,
                    unicodeString: buffer.baseAddress
                )
            }
            down?.post(tap: .cghidEventTap)
            up?.post(tap: .cghidEventTap)
        }
    }

    private func press(_ key: String, modifiers: [String]) {
        let keyCodes: [String: CGKeyCode] = [
            "return": 36,
            "enter": 36,
            "tab": 48,
            "space": 49,
            "escape": 53,
            "delete": 51,
            "up": 126,
            "down": 125,
            "left": 123,
            "right": 124,
        ]
        guard let keyCode = keyCodes[key.lowercased()] else {
            return
        }
        var flags: CGEventFlags = []
        for modifier in modifiers.map({ $0.lowercased() }) {
            switch modifier {
            case "command":
                flags.insert(.maskCommand)
            case "shift":
                flags.insert(.maskShift)
            case "option":
                flags.insert(.maskAlternate)
            case "control":
                flags.insert(.maskControl)
            default:
                break
            }
        }
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(
            keyboardEventSource: source,
            virtualKey: keyCode,
            keyDown: true
        )
        let up = CGEvent(
            keyboardEventSource: source,
            virtualKey: keyCode,
            keyDown: false
        )
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    private func scroll(direction: String, amount: Int) {
        let delta = Int32(amount)
        let vertical: Int32
        let horizontal: Int32
        switch direction.lowercased() {
        case "up":
            vertical = delta
            horizontal = 0
        case "left":
            vertical = 0
            horizontal = delta
        case "right":
            vertical = 0
            horizontal = -delta
        default:
            vertical = -delta
            horizontal = 0
        }
        let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .line,
            wheelCount: 2,
            wheel1: vertical,
            wheel2: horizontal,
            wheel3: 0
        )
        event?.post(tap: .cghidEventTap)
    }
}

extension ComputerUseMachine.Actors {
    public static func live(
        api: DesktopAPIClient,
        userID: String
    ) -> ComputerUseMachine.Actors {
        let decisionClient = ComputerUseDecisionClient(
            api: api,
            userID: userID
        )
        return live { request, observation, step, lastAction in
            try await decisionClient.decide(
                request: request,
                observation: observation,
                step: step,
                lastAction: lastAction
            )
        }
    }

    public static func live(
        decide: @escaping @Sendable (
            ComputerUseMachine.Request,
            ComputerUseMachine.Observation,
            Int,
            ComputerUseMachine.Action?
        ) async throws -> ComputerUseMachine.Decision
    ) -> ComputerUseMachine.Actors {
        let controller = NativeComputerUseController()
        return ComputerUseMachine.Actors(
            observe: { targetBundleID, includeScreenshot in
                try await controller.observe(
                    targetBundleID: targetBundleID,
                    includeScreenshot: includeScreenshot
                )
            },
            decide: { request, observation, step, lastAction in
                if let decision = ComputerUseMachine.instantDecision(
                    for: request,
                    step: step
                ) {
                    return decision
                }
                return try await decide(
                    request,
                    observation,
                    step,
                    lastAction
                )
            },
            perform: { action in
                try await controller.perform(action)
            },
            requestAppPermission: { app in
                await MainActor.run {
                    let alert = NSAlert()
                    alert.messageText = "Allow Agent Please to control \(app.name)?"
                    alert.informativeText = "Agent Please will use accessibility and screen recording to complete your request."
                    alert.addButton(withTitle: "Allow")
                    alert.addButton(withTitle: "Deny")
                    return alert.runModal() == .alertFirstButtonReturn
                }
            }
        )
    }
}

struct ComputerUseDecisionClient {
    let api: DesktopAPIClient
    let userID: String

    func decide(
        request: ComputerUseMachine.Request,
        observation: ComputerUseMachine.Observation,
        step: Int,
        lastAction: ComputerUseMachine.Action?
    ) async throws -> ComputerUseMachine.Decision {
        let criteria = Self.criteria(
            for: observation,
            inputKeys: request.inputs.keys.sorted()
        )
        let question = Components.Schemas.DecisionRequestPayload
            .questionsPayload.additionalPropertiesPayload(
                _type: .choice,
                instructions: "Choose the next action for the user's goal.",
                criteria: try OpenAPIValueContainer(
                    unvalidatedValue: criteria
                )
            )
        let questions = Components.Schemas.DecisionRequestPayload
            .questionsPayload(
                additionalProperties: ["next": question]
            )
        let state = try Self.state(
            request: request,
            observation: observation,
            step: step,
            lastAction: lastAction
        )
        let transition = Components.Schemas.UserTransitionRequest
            .decision_period_requested(
                Components.Schemas.DecisionRequestedRequest(
                    _type: .decision_period_requested,
                    payload: .init(state: state, questions: questions)
                )
            )
        let response = try await api.userTransition(
            transition,
            userID: userID
        )
        switch response {
        case let .decision_period_created(created):
            guard
                let answer = created.payload.answers.value["next"]
                    as? [String: (any Sendable)?],
                let choice = answer["choice"] as? String
            else {
                throw DesktopFeatureError(
                    "The decision service returned an invalid answer."
                )
            }
            return Self.decision(
                forChoice: choice,
                request: request,
                observation: observation
            )
        case let .decision_period_failed(failed):
            throw DesktopFeatureError(failed.payload.error.message)
        default:
            throw DesktopFeatureError(
                "The Agent Please service returned an unexpected decision response."
            )
        }
    }

    static func criteria(
        for observation: ComputerUseMachine.Observation,
        inputKeys: [String]
    ) -> [String: String] {
        var criteria: [String: String] = [
            "scroll:down": "Scroll down",
            "scroll:up": "Scroll up",
            "done": "The goal is complete",
            "escalate": "The screen is ambiguous or needs help",
        ]
        for key in inputKeys {
            criteria["type:\(key)"] = "Type the \(key) input"
        }
        for element in observation.elements.prefix(80) {
            let label = element.title
                ?? element.value
                ?? element.role
            if element.actions.contains("AXPress")
                || element.role.contains("Button")
                || element.role == "AXLink"
            {
                criteria["press:\(element.id)"] = "Press \(label)"
            }
            if element.role.contains("TextField")
                || element.role.contains("TextArea")
            {
                for key in inputKeys {
                    criteria["set:\(element.id):\(key)"] =
                        "Set \(label) to the \(key) input"
                }
            }
        }
        return criteria
    }

    private static func state(
        request: ComputerUseMachine.Request,
        observation: ComputerUseMachine.Observation,
        step: Int,
        lastAction: ComputerUseMachine.Action?
    ) throws -> OpenAPIValueContainer {
        var elements: [[String: any Sendable]] = []
        for element in observation.elements.prefix(80) {
            var item: [String: any Sendable] = [
                "id": element.id,
                "role": element.role,
                "isSecure": element.isSecure,
            ]
            if let title = element.title {
                item["title"] = title
            }
            if let value = element.value {
                item["value"] = value
            }
            elements.append(item)
        }
        var state: [String: any Sendable] = [
            "goal": request.goal,
            "app": observation.app.name,
            "windowTitle": observation.windowTitle ?? "",
            "elements": elements,
            "inputKeys": request.inputs.keys.sorted(),
            "step": step,
            "lastAction": lastAction.map { String(describing: $0) } ?? "none",
        ]
        if let focused = observation.focusedElementID {
            state["focusedElementID"] = focused
        }
        return try OpenAPIValueContainer(unvalidatedValue: state)
    }

    static func decision(
        forChoice choice: String,
        request: ComputerUseMachine.Request,
        observation: ComputerUseMachine.Observation
    ) -> ComputerUseMachine.Decision {
        switch choice {
        case "done":
            return .done("Completed \(request.goal)")
        case "scroll:down":
            return .act(.scroll(direction: "down", amount: 3))
        case "scroll:up":
            return .act(.scroll(direction: "up", amount: 3))
        case "escalate":
            return .escalate("The decision model needs help with this screen.")
        default:
            break
        }
        if choice.hasPrefix("press:") {
            return .act(
                .press(elementID: String(choice.dropFirst("press:".count)))
            )
        }
        if choice.hasPrefix("type:") {
            let inputKey = String(choice.dropFirst("type:".count))
            guard let value = request.inputs[inputKey] else {
                return .escalate("The decision model needs the \(inputKey) input.")
            }
            return .act(.typeText(value))
        }
        if choice.hasPrefix("set:") {
            let parts = choice.split(
                separator: ":",
                maxSplits: 2,
                omittingEmptySubsequences: false
            )
            guard parts.count == 3 else {
                return .escalate("The decision model returned an invalid action.")
            }
            let elementID = String(parts[1])
            let inputKey = String(parts[2])
            guard let value = request.inputs[inputKey] else {
                return .escalate("The decision model needs the \(inputKey) input.")
            }
            return .act(
                .setValue(elementID: elementID, value: value)
            )
        }
        return .escalate("The decision model returned an unknown action.")
    }
}
import Foundation
import Darwin
import Observation

#if canImport(AWSBedrockRuntime) && canImport(AWSSDKIdentity)
import AWSBedrockRuntime
import AWSSDKIdentity
#endif

#if os(iOS)
import AVFAudio
import os
#endif

#if canImport(WebRTC) && (os(iOS) || os(macOS))
import WebRTC

public final class WebRTCResourceHandle: @unchecked Sendable {
    public let peerConnectionFactory: RTCPeerConnectionFactory
    public let peerConnection: RTCPeerConnection
    public let dataChannel: RTCDataChannel?
    public let delegate: LiveConversationMachine.WebRTCDelegate

    public init(
        peerConnectionFactory: RTCPeerConnectionFactory,
        peerConnection: RTCPeerConnection,
        dataChannel: RTCDataChannel?,
        delegate: LiveConversationMachine.WebRTCDelegate
    ) {
        self.peerConnectionFactory = peerConnectionFactory
        self.peerConnection = peerConnection
        self.dataChannel = dataChannel
        self.delegate = delegate
    }
}
#endif

@MainActor
@Observable
public final class LiveConversationMachine {
    #if os(iOS)
    public nonisolated final class AudioEngineResource: @unchecked Sendable {
        private final class PCMConverter: @unchecked Sendable {
            private let converter: AVAudioConverter
            private let outputFormat: AVAudioFormat

            init?(
                from inputFormat: AVAudioFormat,
                to outputFormat: AVAudioFormat
            ) {
                guard let converter = AVAudioConverter(
                    from: inputFormat,
                    to: outputFormat
                ) else {
                    return nil
                }
                self.converter = converter
                self.outputFormat = outputFormat
            }

            func convert(
                _ input: AVAudioPCMBuffer
            ) -> AVAudioPCMBuffer? {
                let ratio = outputFormat.sampleRate
                    / input.format.sampleRate
                let capacity = AVAudioFrameCount(
                    Double(input.frameLength) * ratio
                ) + 1
                guard let output = AVAudioPCMBuffer(
                    pcmFormat: outputFormat,
                    frameCapacity: capacity
                ) else {
                    return nil
                }
                var didProvideInput = false
                var conversionError: NSError?
                converter.convert(
                    to: output,
                    error: &conversionError,
                    withInputFrom: {
                        _, outputStatus in
                        if didProvideInput {
                            outputStatus.pointee = .noDataNow
                            return nil
                        }
                        didProvideInput = true
                        outputStatus.pointee = .haveData
                        return input
                    }
                )
                guard conversionError == nil, output.frameLength > 0 else {
                    return nil
                }
                return output
            }

            func convert(
                _ input: AVReadOnlyAudioPCMBuffer
            ) -> AVAudioPCMBuffer? {
                convert(AVAudioPCMBuffer(copying: input))
            }
        }

        private struct State {
            enum Session {
                case inactive
                case activating
                case active
                case deactivating
            }

            enum Engine {
                case idle
                case configured
                case starting
                case waitingForConfiguration
                case running
            }

            enum Capture {
                case idle
                case waiting
                case capturing
            }

            enum Playback {
                case idle
                case playing
            }

            enum Interruption {
                case active
                case interrupted
            }

            var session: Session = .inactive
            var engine: Engine = .idle
            var capture: Capture = .idle
            var playback: Playback = .idle
            var interruption: Interruption = .active
        }

        private enum Event {
            case startRequested
            case playRequested(Data)
            case flushRequested
            case stopRequested
            case interruptionBegan
            case interruptionEnded(shouldResume: Bool)
            case routeChanged
            case mediaServicesReset
            case engineConfigurationChanged
            case engineStartCompleted(isRunning: Bool)
            case activationRequested
            case activationCompleted
            case activationFailed
            case deactivationCompleted
            case captureStarted
            case captureDeferred
            case startFailed
        }

        private enum Effect {
            case configureSession
            case configureEngine
            case activateSession
            case deactivateSession
            case startEngine
            case stopCapture
            case startPlayback
            case schedulePlayback(Data)
            case flushPlayback
            case stopPlayback
            case startNotifications
            case stopNotifications
            case pauseEngine
            case stopEngine
        }

        public init() {}

        private static let sampleRate = 24_000.0

        private let engine = AVAudioEngine()
        private let player = AVAudioPlayerNode()
        private var captureFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: true
        )!
        private let playbackInputFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: true
        )!
        private let playbackFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        )!
        private var state = State()
        private var captureContinuation: AsyncStream<Data>.Continuation?
        private var playbackConverter: PCMConverter?
        private var notificationTasks: [Task<Void, Never>] = []

        private static func transition(
            from state: State,
            on event: Event
        ) -> (state: State, effects: [Effect]) {
            var next = state
            var effects: [Effect] = []

            switch event {
            case .startRequested:
                if next.engine == .idle {
                    next.engine = .configured
                    effects.append(.configureEngine)
                }
                next.capture = .waiting
                next.playback = .playing
                effects.append(.startNotifications)
                switch next.session {
                case .active:
                    if next.engine == .configured
                        || next.engine == .running
                    {
                        next.engine = .starting
                        effects.append(.startEngine)
                    }
                case .inactive:
                    next.session = .activating
                    effects.append(.activateSession)
                case .activating, .deactivating:
                    break
                }
            case let .playRequested(audio):
                if next.engine == .idle {
                    next.engine = .configured
                    effects.append(.configureEngine)
                }
                next.playback = .playing
                effects.append(.startNotifications)
                switch next.session {
                case .active:
                    if next.engine == .configured {
                        next.engine = .starting
                        effects.append(.startEngine)
                    } else if next.engine == .running {
                        effects.append(.startPlayback)
                    }
                case .inactive:
                    next.session = .activating
                    effects.append(.activateSession)
                case .activating, .deactivating:
                    break
                }
                effects.append(.schedulePlayback(audio))
            case .flushRequested:
                next.playback = .idle
                effects.append(.flushPlayback)
            case .stopRequested:
                let session = next.session
                next = State()
                effects = [
                    .stopNotifications,
                    .stopCapture,
                    .stopPlayback,
                    .stopEngine,
                ]
                switch session {
                case .active:
                    next.session = .deactivating
                    effects.append(.deactivateSession)
                case .activating:
                    next.session = .deactivating
                case .inactive, .deactivating:
                    break
                }
            case .interruptionBegan:
                next.interruption = .interrupted
                effects.append(.pauseEngine)
            case let .interruptionEnded(shouldResume):
                next.interruption = .active
                guard shouldResume else {
                    break
                }
                switch next.session {
                case .active:
                    next.engine = .starting
                    effects.append(.startEngine)
                case .inactive:
                    next.session = .activating
                    effects.append(.activateSession)
                case .activating, .deactivating:
                    break
                }
            case .routeChanged:
                next.playback = .idle
                effects.append(.flushPlayback)
            case .mediaServicesReset:
                next = State()
                next.session = .activating
                effects = [
                    .stopCapture,
                    .stopPlayback,
                    .stopEngine,
                    .configureSession,
                    .activateSession,
                ]
            case .engineConfigurationChanged:
                switch next.engine {
                case .starting, .waitingForConfiguration, .running:
                    next.engine = .configured
                    if next.capture == .capturing {
                        next.capture = .waiting
                    }
                    effects.append(.startEngine)
                case .idle, .configured:
                    break
                }
            case let .engineStartCompleted(isRunning):
                guard next.engine == .starting
                    || next.engine == .waitingForConfiguration
                else {
                    break
                }
                if isRunning {
                    next.engine = .running
                    if next.playback == .playing {
                        effects.append(.startPlayback)
                    }
                } else {
                    next.engine = .waitingForConfiguration
                }
            case .activationRequested:
                if next.session == .inactive {
                    next.session = .activating
                    effects.append(.activateSession)
                }
            case .activationCompleted:
                switch next.session {
                case .activating:
                    next.session = .active
                    if next.engine == .configured
                        || next.engine == .running
                    {
                        next.engine = .starting
                        effects.append(.startEngine)
                    }
                case .deactivating:
                    effects.append(.deactivateSession)
                case .inactive, .active:
                    break
                }
            case .activationFailed:
                next.session = .inactive
                next.capture = .idle
                next.playback = .idle
            case .deactivationCompleted:
                next.session = .inactive
                if next.capture == .waiting
                    || next.playback == .playing
                {
                    next.session = .activating
                    effects.append(.activateSession)
                }
            case .captureStarted:
                if next.capture == .waiting {
                    next.capture = .capturing
                }
            case .captureDeferred:
                if next.capture == .waiting {
                    next.engine = .waitingForConfiguration
                }
            case .startFailed:
                next.capture = .idle
                if next.engine == .starting
                    || next.engine == .waitingForConfiguration
                {
                    next.engine = .configured
                }
            }

            return (next, effects)
        }

        private func transition(_ event: Event) -> [Effect] {
            let transition = Self.transition(from: state, on: event)
            state = transition.state
            return transition.effects
        }

        private func run(_ effects: [Effect]) async throws {
            var pending = effects
            while !pending.isEmpty {
                let effect = pending.removeFirst()
                switch effect {
                case .configureSession:
                    try configureSession()
                case .configureEngine:
                    try configureEngine()
                case .activateSession:
                    do {
                        try await activateSession()
                        pending.append(
                            contentsOf: transition(.activationCompleted)
                        )
                    } catch {
                        pending.append(
                            contentsOf: transition(.activationFailed)
                        )
                        throw error
                    }
                case .deactivateSession:
                    await deactivateSession()
                    pending.append(
                        contentsOf: transition(.deactivationCompleted)
                    )
                case .startEngine:
                    if engine.isRunning {
                        engine.stop()
                    }
                    engine.prepare()
                    if state.capture == .waiting {
                        if try startCapture() {
                            pending.append(
                                contentsOf: transition(.captureStarted)
                            )
                        } else {
                            pending.append(
                                contentsOf: transition(.captureDeferred)
                            )
                        }
                    }
                    try engine.start()
                    pending.append(
                        contentsOf: transition(
                            .engineStartCompleted(isRunning: engine.isRunning)
                        )
                    )
                case .stopCapture:
                    stopCapture()
                case .startPlayback:
                    try player.playAudio()
                case let .schedulePlayback(audio):
                    try schedulePlayback(audio)
                case .flushPlayback:
                    player.stop()
                    player.reset()
                case .stopPlayback:
                    player.stop()
                case .startNotifications:
                    startNotificationTasks()
                case .stopNotifications:
                    notificationTasks.forEach { $0.cancel() }
                    notificationTasks.removeAll()
                case .pauseEngine:
                    player.stop()
                    engine.pause()
                case .stopEngine:
                    engine.stop()
                }
            }
        }

        private func configureSession() throws {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playAndRecord,
                mode: .voiceChat,
                options: [.allowBluetoothHFP, .defaultToSpeaker]
            )
            try session.setPreferredSampleRate(Self.sampleRate)
            try session.setPreferredIOBufferDuration(0.02)
        }

        private func activateSession() async throws {
            // ! AVAudioSession.activate(options:) leaves the input format at 0 Hz on iOS 27.
            // * Synchronous activation must run off the main thread to avoid blocking the UI.
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try AVAudioSession.sharedInstance().setActive(true)
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }

        private func deactivateSession() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    try? AVAudioSession.sharedInstance().setActive(
                        false,
                        options: .notifyOthersOnDeactivation
                    )
                    continuation.resume()
                }
            }
        }

        public func requestPermission() async throws {
            let granted = await AVAudioApplication.requestRecordPermission()
            guard granted else {
                throw LiveTransportError(
                    failure: .init(
                        code: "microphone_permission_denied",
                        message: "Microphone access is needed for a live conversation.",
                        retryable: false
                    )
                )
            }
            try configureSession()
            let effects = transition(.activationRequested)
            try await run(effects)
        }

        public func start(
            captureSampleRate: Double = 24_000
        ) async throws -> AsyncStream<Data> {
            captureFormat = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: captureSampleRate,
                channels: 1,
                interleaved: true
            )!
            let (stream, continuation) = AsyncStream<Data>.makeStream()
            captureContinuation = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.stop() }
            }
            let effects = transition(.startRequested)
            do {
                try await run(effects)
                return stream
            } catch {
                _ = transition(.startFailed)
                continuation.finish()
                captureContinuation = nil
                throw error
            }
        }

        public func play(_ audio: Data) async {
            guard !audio.isEmpty else {
                return
            }
            let effects = transition(.playRequested(audio))
            do {
                try await run(effects)
            } catch {
                _ = transition(.startFailed)
            }
        }

        public func flush() async {
            let effects = transition(.flushRequested)
            _ = try? await run(effects)
        }

        public func stop() async {
            let effects = transition(.stopRequested)
            _ = try? await run(effects)
        }

        private func configureEngine() throws {
            // * Echo cancellation only removes playback rendered through this engine.
            // ! Voice processing reconfigures the I/O unit after start and stops the engine.
            try engine.inputNode.setVoiceProcessingEnabled(true)
            engine.attach(player)
            try engine.connectNode(
                player,
                to: engine.mainMixerNode,
                format: playbackFormat
            )
        }

        private func startCapture() throws -> Bool {
            guard let continuation = captureContinuation else {
                return false
            }
            let input = engine.inputNode
            let outputFormat = captureFormat
            let captureConverter =
                OSAllocatedUnfairLock<PCMConverter?>(initialState: nil)
            input.removeTap(onBus: 0)
            try input.installAudioTap(
                onBus: 0,
                bufferSize: 1_024,
                format: nil
            ) { buffer, _ in
                let data = captureConverter.withLock { converter -> Data? in
                    if converter == nil {
                        converter = PCMConverter(
                            from: buffer.format,
                            to: outputFormat
                        )
                    }
                    guard let converted = converter?.convert(buffer) else {
                        return nil
                    }
                    return Self.pcmData(from: converted)
                }
                guard let data else {
                    return
                }
                continuation.yield(data)
            }
            return true
        }

        private func stopCapture() {
            engine.inputNode.removeTap(onBus: 0)
            captureContinuation?.finish()
            captureContinuation = nil
        }

        private func schedulePlayback(_ audio: Data) throws {
            if playbackConverter == nil {
                playbackConverter = PCMConverter(
                    from: playbackInputFormat,
                    to: playbackFormat
                )
            }
            guard let playbackConverter,
                  let sourceBuffer = pcmBuffer(from: audio),
                  let outputBuffer = playbackConverter.convert(sourceBuffer)
            else {
                return
            }
            if !player.isPlaying {
                try player.playAudio()
            }
            schedule(outputBuffer, on: player)
        }

        private nonisolated func schedule(
            _ buffer: AVAudioPCMBuffer,
            on player: AVAudioPlayerNode
        ) {
            player.scheduleBuffer(buffer, completionHandler: nil)
        }

        private func pcmBuffer(from audio: Data) -> AVAudioPCMBuffer? {
            let frameCount = audio.count / MemoryLayout<Int16>.size
            guard frameCount > 0,
                  let buffer = AVAudioPCMBuffer(
                    pcmFormat: playbackInputFormat,
                    frameCapacity: AVAudioFrameCount(frameCount)
                  ),
                  let destination = buffer.audioBufferList
                    .pointee.mBuffers.mData
            else {
                return nil
            }
            buffer.frameLength = AVAudioFrameCount(frameCount)
            audio.withUnsafeBytes { source in
                guard let baseAddress = source.baseAddress else {
                    return
                }
                destination.copyMemory(
                    from: baseAddress,
                    byteCount: frameCount * MemoryLayout<Int16>.size
                )
            }
            return buffer
        }

        private nonisolated static func pcmData(
            from buffer: AVAudioPCMBuffer
        ) -> Data? {
            let audioBuffer = buffer.audioBufferList.pointee.mBuffers
            guard let data = audioBuffer.mData else {
                return nil
            }
            return Data(
                bytes: data,
                count: Int(buffer.frameLength) * MemoryLayout<Int16>.size
            )
        }

        private func startNotificationTasks() {
            guard notificationTasks.isEmpty else {
                return
            }
            notificationTasks = [
                Task { [weak self] in
                    guard let engine = self?.engine else {
                        return
                    }
                    let notifications =
                        NotificationCenter.default.notifications(
                            named: .AVAudioEngineConfigurationChange,
                            object: engine
                        )
                    for await _ in notifications {
                        guard let self else {
                            continue
                        }
                        let effects = self.transition(
                            .engineConfigurationChanged
                        )
                        _ = try? await self.run(effects)
                    }
                },
                Task { [weak self] in
                    let notifications =
                        NotificationCenter.default.notifications(
                            named: AVAudioSession.didBecomeInactiveNotification
                        )
                    for await notification in notifications {
                        guard let self,
                              let context = notification.userInfo?[
                                AVAudioSession.deactivationContextKey
                              ] as? AVAudioSession.DeactivationContext,
                              context.source == .system
                        else {
                            continue
                        }
                        let effects = self.transition(.interruptionBegan)
                        _ = try? await self.run(effects)
                    }
                },
                Task { [weak self] in
                    let notifications =
                        NotificationCenter.default.notifications(
                            named: AVAudioSession
                                .resumptionRecommendationNotification
                        )
                    for await notification in notifications {
                        guard let self,
                              let context = notification.userInfo?[
                                AVAudioSession.resumptionContextKey
                              ] as? AVAudioSession.ResumptionContext
                        else {
                            continue
                        }
                        let effects = self.transition(
                            .interruptionEnded(
                                shouldResume: context.recommendation
                                    == .shouldResume
                            )
                        )
                        _ = try? await self.run(effects)
                    }
                },
                Task { [weak self] in
                    let notifications =
                        NotificationCenter.default.notifications(
                            named: AVAudioSession.routeChangeNotification
                        )
                    for await _ in notifications {
                        guard let self else {
                            continue
                        }
                        let effects = self.transition(.routeChanged)
                        _ = try? await self.run(effects)
                    }
                },
                Task { [weak self] in
                    let notifications =
                        NotificationCenter.default.notifications(
                            named: AVAudioSession
                                .mediaServicesWereResetNotification
                        )
                    for await _ in notifications {
                        guard let self else {
                            continue
                        }
                        let effects = self.transition(.mediaServicesReset)
                        _ = try? await self.run(effects)
                    }
                },
            ]
        }
    }
    #else
    public nonisolated final class AudioEngineResource: @unchecked Sendable {
        public init() {}

        public func requestPermission() async throws {
            throw LiveTransportError(
                failure: .init(
                    code: "audio_unavailable",
                    message: "Live audio is only available on iOS.",
                    retryable: false
                )
            )
        }

        public func start(
            captureSampleRate: Double = 24_000
        ) async throws -> AsyncStream<Data> {
            _ = captureSampleRate
            throw LiveTransportError(
                failure: .init(
                    code: "audio_unavailable",
                    message: "Live audio is only available on iOS.",
                    retryable: false
                )
            )
        }

        public func play(_ audio: Data) async {}
        public func flush() async {}
        public func stop() async {}
    }
    #endif

    public nonisolated enum Provider: String, CaseIterable, Codable, Sendable {
        case vertexGemini = "vertex-gemini"
        case amazonNovaSonic = "amazon-nova-sonic"
        case azureGPTLive = "azure-gpt-live"
    }

    public nonisolated enum TranscriptRole: String, Codable, Sendable {
        case user
        case assistant
        case system
        case tool
    }

    public nonisolated struct Transcript: Equatable, Hashable, Sendable, Identifiable, Codable {
        public let id: UUID
        public let role: TranscriptRole
        public let text: String
        public let isDelta: Bool
        public let appendsWithSpace: Bool
        public let timestamp: Date

        public init(
            id: UUID = UUID(),
            role: TranscriptRole,
            text: String,
            isDelta: Bool = false,
            appendsWithSpace: Bool = false,
            timestamp: Date = Date()
        ) {
            self.id = id
            self.role = role
            self.text = text
            self.isDelta = isDelta
            self.appendsWithSpace = appendsWithSpace
            self.timestamp = timestamp
        }

        public static func == (lhs: Transcript, rhs: Transcript) -> Bool {
            lhs.role == rhs.role
                && lhs.text == rhs.text
                && lhs.isDelta == rhs.isDelta
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(role)
            hasher.combine(text)
            hasher.combine(isDelta)
        }
    }

    public nonisolated struct AWSCredentials: Equatable, Sendable {
        public let accessKeyID: String
        public let secretAccessKey: String
        public let sessionToken: String
        public let expiresAt: Date

        public init(
            accessKeyID: String,
            secretAccessKey: String,
            sessionToken: String,
            expiresAt: Date
        ) {
            self.accessKeyID = accessKeyID
            self.secretAccessKey = secretAccessKey
            self.sessionToken = sessionToken
            self.expiresAt = expiresAt
        }
    }

    public nonisolated enum Transport: Equatable, Sendable {
        case relayWebSocket(URL)
        case awsWebSocket(
            region: String,
            modelID: String,
            credentials: AWSCredentials,
            systemInstructions: String?
        )
        case webRTC(sdpAnswer: String)
    }

    public nonisolated enum TransportFrame: Equatable, Sendable {
        case data(Data)
        case remoteAudioStarted
    }

    public nonisolated struct ToolResponse: Equatable, Sendable {
        public let name: String
        public let callId: String
        public let contentId: String?
        public let responseJSON: String

        public init(
            name: String,
            callId: String,
            contentId: String? = nil,
            responseJSON: String
        ) {
            self.name = name
            self.callId = callId
            self.contentId = contentId
            self.responseJSON = responseJSON
        }
    }

    public nonisolated struct ConnectionResource: Sendable {
        public let nextFrame: @Sendable () async throws -> TransportFrame?
        public let sendAudio: @Sendable (Data) async throws -> Void
        public let sendText: @Sendable (String) async throws -> Void
        public let sendToolResponse: @Sendable (ToolResponse) async throws -> Void
        public let sendVideo: @Sendable (Data, String) async throws -> Void
        public let interrupt: @Sendable () async throws -> Void
        public let end: @Sendable () async -> Void
        public let close: @Sendable () async -> Void

        public init(
            nextFrame: @escaping @Sendable () async throws -> TransportFrame?,
            sendAudio: @escaping @Sendable (Data) async throws -> Void,
            sendText: @escaping @Sendable (String) async throws -> Void,
            sendToolResponse: @escaping @Sendable (ToolResponse) async throws -> Void = { _ in },
            sendVideo: @escaping @Sendable (Data, String) async throws -> Void = { _, _ in },
            interrupt: @escaping @Sendable () async throws -> Void,
            end: @escaping @Sendable () async -> Void,
            close: @escaping @Sendable () async -> Void
        ) {
            self.nextFrame = nextFrame
            self.sendAudio = sendAudio
            self.sendText = sendText
            self.sendToolResponse = sendToolResponse
            self.sendVideo = sendVideo
            self.interrupt = interrupt
            self.end = end
            self.close = close
        }
    }

    #if canImport(WebRTC) && (os(iOS) || os(macOS))
    public nonisolated final class WebRTCDelegate: NSObject,
        RTCPeerConnectionDelegate,
        RTCDataChannelDelegate,
        @unchecked Sendable {
        private enum State {
            case idle
            case waitingForOffer
            case offerReady(String)
            case connected
            case closed
            case failed(String)
        }

        private enum Event {
            case start
            case iceGatheringCompleted(String)
            case connectionEstablished
            case connectionFailed(String)
            case connectionClosed
            case dataChannelClosed
            case remoteAudioStarted
            case dataReceived(Data)
            case finish
        }

        private enum Effect {
            case resumeOffer(Result<String, Error>)
            case yieldFrame(TransportFrame)
            case fail(LiveTransportError)
            case close
        }

        private let stateLock = NSLock()
        private var state: State = .idle
        private var eventContinuation: AsyncThrowingStream<
            TransportFrame,
            Error
        >.Continuation?
        private var eventIterator: AsyncThrowingStream<
            TransportFrame,
            Error
        >.AsyncIterator?
        private var offerContinuation: CheckedContinuation<String, Error>?

        public override init() {
            super.init()
        }

        public func start() {
            let (stream, continuation) =
                AsyncThrowingStream<TransportFrame, Error>.makeStream()
            stateLock.lock()
            eventContinuation = continuation
            eventIterator = stream.makeAsyncIterator()
            stateLock.unlock()
            send(.start)
        }

        public func waitForOffer() async throws -> String {
            try await withCheckedThrowingContinuation { continuation in
                stateLock.lock()
                switch state {
                case let .offerReady(sdp):
                    stateLock.unlock()
                    continuation.resume(returning: sdp)
                case let .failed(message):
                    stateLock.unlock()
                    continuation.resume(
                        throwing: LiveTransportError(
                            failure: .init(
                                code: "webrtc_connection_failed",
                                message: message,
                                retryable: true
                            )
                        )
                    )
                case .closed:
                    stateLock.unlock()
                    continuation.resume(
                        throwing: LiveTransportError(
                            failure: .init(
                                code: "webrtc_closed",
                                message: "The WebRTC connection closed.",
                                retryable: true
                            )
                        )
                    )
                case .idle, .waitingForOffer, .connected:
                    offerContinuation = continuation
                    stateLock.unlock()
                }
            }
        }

        public func nextFrame() async throws -> TransportFrame? {
            guard var iterator = eventIterator else {
                return nil
            }
            let frame = try await iterator.next()
            eventIterator = iterator
            return frame
        }

        public func finish() {
            send(.finish)
        }

        private static func transition(
            from state: State,
            on event: Event
        ) -> (state: State, effect: Effect?) {
            switch (state, event) {
            case (.idle, .start), (.closed, .start), (.failed, .start):
                return (.waitingForOffer, nil)
            case let (.waitingForOffer, .iceGatheringCompleted(sdp)):
                return (.offerReady(sdp), .resumeOffer(.success(sdp)))
            case (_, .connectionEstablished):
                return (.connected, nil)
            case let (_, .connectionFailed(message)):
                let error = LiveTransportError(
                    failure: .init(
                        code: "webrtc_connection_failed",
                        message: message,
                        retryable: true
                    )
                )
                return (.failed(message), .fail(error))
            case (_, .connectionClosed), (_, .dataChannelClosed), (_, .finish):
                return (.closed, .close)
            case (_, .remoteAudioStarted):
                return (state, .yieldFrame(.remoteAudioStarted))
            case let (_, .dataReceived(data)):
                return (state, .yieldFrame(.data(data)))
            case (.waitingForOffer, _), (.offerReady, _), (.connected, _),
                 (.closed, _), (.failed, _), (.idle, _):
                return (state, nil)
            }
        }

        private func send(_ event: Event) {
            stateLock.lock()
            let transition = Self.transition(from: state, on: event)
            state = transition.state
            stateLock.unlock()

            switch transition.effect {
            case let .resumeOffer(result):
                stateLock.lock()
                let continuation = offerContinuation
                offerContinuation = nil
                stateLock.unlock()
                switch result {
                case let .success(sdp):
                    continuation?.resume(returning: sdp)
                case let .failure(error):
                    continuation?.resume(throwing: error)
                }
            case let .yieldFrame(frame):
                stateLock.lock()
                eventContinuation?.yield(frame)
                stateLock.unlock()
            case let .fail(error):
                stateLock.lock()
                eventContinuation?.finish(throwing: error)
                eventContinuation = nil
                eventIterator = nil
                let continuation = offerContinuation
                offerContinuation = nil
                stateLock.unlock()
                continuation?.resume(throwing: error)
            case .close:
                stateLock.lock()
                eventContinuation?.finish()
                eventContinuation = nil
                eventIterator = nil
                let continuation = offerContinuation
                offerContinuation = nil
                stateLock.unlock()
                continuation?.resume(
                    throwing: LiveTransportError(
                        failure: .init(
                            code: "webrtc_closed",
                            message: "The WebRTC connection closed.",
                            retryable: true
                        )
                    )
                )
            case nil:
                break
            }
        }

        public func peerConnection(
            _ peerConnection: RTCPeerConnection,
            didChange stateChanged: RTCSignalingState
        ) {}

        public func peerConnection(
            _ peerConnection: RTCPeerConnection,
            didAdd stream: RTCMediaStream
        ) {
            if !stream.audioTracks.isEmpty {
                send(.remoteAudioStarted)
            }
        }

        public func peerConnection(
            _ peerConnection: RTCPeerConnection,
            didRemove stream: RTCMediaStream
        ) {}

        public func peerConnectionShouldNegotiate(
            _ peerConnection: RTCPeerConnection
        ) {}

        public func peerConnection(
            _ peerConnection: RTCPeerConnection,
            didChange newState: RTCIceConnectionState
        ) {}

        public func peerConnection(
            _ peerConnection: RTCPeerConnection,
            didChange newState: RTCIceGatheringState
        ) {
            guard newState == .complete else {
                return
            }
            send(
                .iceGatheringCompleted(
                    peerConnection.localDescription?.sdp ?? ""
                )
            )
        }

        public func peerConnection(
            _ peerConnection: RTCPeerConnection,
            didGenerate candidate: RTCIceCandidate
        ) {}

        public func peerConnection(
            _ peerConnection: RTCPeerConnection,
            didRemove candidates: [RTCIceCandidate]
        ) {}

        public func peerConnection(
            _ peerConnection: RTCPeerConnection,
            didOpen dataChannel: RTCDataChannel
        ) {
            dataChannel.delegate = self
        }

        public func peerConnection(
            _ peerConnection: RTCPeerConnection,
            didChange newState: RTCPeerConnectionState
        ) {
            switch newState {
            case .failed:
                send(
                    .connectionFailed(
                        "The WebRTC connection failed."
                    )
                )
            case .disconnected:
                send(
                    .connectionFailed(
                        "The WebRTC connection disconnected."
                    )
                )
            case .closed:
                send(.connectionClosed)
            case .connected:
                send(.connectionEstablished)
            case .new, .connecting:
                break
            @unknown default:
                break
            }
        }

        public func peerConnection(
            _ peerConnection: RTCPeerConnection,
            didStartReceivingOn transceiver: RTCRtpTransceiver
        ) {
            if transceiver.receiver.track?.kind == "audio" {
                send(.remoteAudioStarted)
            }
        }

        public func dataChannelDidChangeState(
            _ dataChannel: RTCDataChannel
        ) {
            if dataChannel.readyState == .closed {
                send(.dataChannelClosed)
            }
        }

        public func dataChannel(
            _ dataChannel: RTCDataChannel,
            didReceiveMessageWith buffer: RTCDataBuffer
        ) {
            send(.dataReceived(buffer.data))
        }
    }
    #endif

    #if canImport(WebRTC) && (os(iOS) || os(macOS))
    public nonisolated struct PreparedWebRTCConnection: Sendable {
        public let sdpOffer: String
        public let webRTCResource: WebRTCResourceHandle
        public let close: @Sendable () -> Void
        public let connect: @Sendable (String) async throws -> Void
    }
    #endif

    public nonisolated final class PreparedConnection: @unchecked Sendable {
        private let lock = NSLock()
        private var storedSDPOffer: String?
        private var storedClose: @Sendable () -> Void
        private var storedConnect: @Sendable (String) async throws -> Void
        #if canImport(WebRTC) && (os(iOS) || os(macOS))
        private var storedWebRTCResource: WebRTCResourceHandle?
        #endif

        public var sdpOffer: String? {
            lock.withLock { storedSDPOffer }
        }

        public var close: @Sendable () -> Void {
            lock.withLock { storedClose }
        }

        public var connect: @Sendable (String) async throws -> Void {
            lock.withLock { storedConnect }
        }

        #if canImport(WebRTC) && (os(iOS) || os(macOS))
        public var webRTCResource: WebRTCResourceHandle? {
            lock.withLock { storedWebRTCResource }
        }
        #endif

        public init(
            sdpOffer: String?,
            close: @escaping @Sendable () -> Void,
            connect: @escaping @Sendable (String) async throws -> Void
        ) {
            storedSDPOffer = sdpOffer
            storedClose = close
            storedConnect = connect
        }

        #if canImport(WebRTC) && (os(iOS) || os(macOS))
        public init(
            sdpOffer: String,
            webRTCResource: WebRTCResourceHandle,
            close: @escaping @Sendable () -> Void,
            connect: @escaping @Sendable (String) async throws -> Void
        ) {
            storedSDPOffer = sdpOffer
            storedWebRTCResource = webRTCResource
            storedClose = close
            storedConnect = connect
        }

        public func update(with prepared: PreparedWebRTCConnection) {
            lock.withLock {
                storedSDPOffer = prepared.sdpOffer
                storedWebRTCResource = prepared.webRTCResource
                storedClose = prepared.close
                storedConnect = prepared.connect
            }
        }
        #endif
    }

    public nonisolated struct Session: Equatable, Sendable {
        public let id: String
        public let provider: Provider
        public let transport: Transport
        public var excludedProviders: [Provider]
        public var transcripts: [Transcript]
        public var hasAssistantAudioStarted: Bool
        public var conversationID: String?
        public var startedAt: Date?
        public var context: String?
        public var requiresVideo: Bool
        fileprivate var toolCalls: [ToolCallIdentity: ToolCallPhase] = [:]

        public init(
            id: String,
            provider: Provider,
            transport: Transport,
            excludedProviders: [Provider] = [],
            transcripts: [Transcript] = [],
            hasAssistantAudioStarted: Bool = false,
            conversationID: String? = nil,
            startedAt: Date? = nil,
            context: String? = nil,
            requiresVideo: Bool = false
        ) {
            self.id = id
            self.provider = provider
            self.transport = transport
            self.excludedProviders = excludedProviders
            self.transcripts = transcripts
            self.hasAssistantAudioStarted = hasAssistantAudioStarted
            self.conversationID = conversationID
            self.startedAt = startedAt
            self.context = context
            self.requiresVideo = requiresVideo
        }
    }

    fileprivate nonisolated struct ToolCallIdentity: Hashable, Sendable {
        let name: String
        let callIdentifier: String
        let contentIdentifier: String?
    }

    fileprivate nonisolated enum ToolCallPhase: Sendable {
        case started
        case finished
    }

    public nonisolated struct SessionRequest: Equatable, Sendable {
        public let excludedProviders: [Provider]
        public let context: String?
        public let conversationID: String?
        public let startedAt: Date?
        public let requiresVideo: Bool
        public let transcripts: [Transcript]

        public init(
            excludedProviders: [Provider] = [],
            context: String? = nil,
            conversationID: String? = nil,
            startedAt: Date? = nil,
            requiresVideo: Bool = false,
            transcripts: [Transcript] = []
        ) {
            self.excludedProviders = excludedProviders
            self.context = context
            self.conversationID = conversationID
            self.startedAt = startedAt
            self.requiresVideo = requiresVideo
            self.transcripts = transcripts
        }

        public init(
            preserving session: Session,
            excludedProviders: [Provider]
        ) {
            self.init(
                excludedProviders: excludedProviders,
                context: session.context,
                conversationID: session.conversationID,
                startedAt: session.startedAt,
                requiresVideo: session.requiresVideo,
                transcripts: session.transcripts
            )
        }
    }

    public nonisolated struct TransportFailure: Equatable, Sendable {
        public let code: String?
        public let message: String
        public let retryable: Bool

        public init(
            code: String? = nil,
            message: String,
            retryable: Bool
        ) {
            self.code = code
            self.message = message
            self.retryable = retryable
        }
    }

    public nonisolated struct Reconnection: Equatable, Sendable {
        public let request: SessionRequest
        public let failedProvider: Provider
        public let reason: String

        public init(
            request: SessionRequest,
            failedProvider: Provider,
            reason: String
        ) {
            self.request = request
            self.failedProvider = failedProvider
            self.reason = reason
        }
    }

    public nonisolated struct ToolCall: Equatable, Sendable {
        public let name: String
        public let callId: String
        public let contentId: String?
        public let argumentsJSON: String

        public init(
            name: String,
            callId: String,
            contentId: String? = nil,
            argumentsJSON: String = "{}"
        ) {
            self.name = name
            self.callId = callId
            self.contentId = contentId
            self.argumentsJSON = argumentsJSON
        }

        public init(
            name: String,
            callId: String,
            contentId: String? = nil,
            arguments: [String: Any]
        ) {
            self.init(
                name: name,
                callId: callId,
                contentId: contentId,
                argumentsJSON: Self.serializeArguments(arguments)
            )
        }

        public var arguments: [String: Any] {
            guard
                let data = argumentsJSON.data(using: .utf8),
                let object = try? JSONSerialization.jsonObject(with: data),
                let arguments = object as? [String: Any]
            else {
                return [:]
            }
            return arguments
        }

        fileprivate var activityName: String {
            switch name {
            case "save_artifact": "saving an artifact"
            case "update_artifact": "updating an artifact"
            case "web_search": "searching the web"
            case "submit_feedback": "submitting feedback"
            case "list_files": "listing shared files"
            case "read_file": "reading a shared file"
            case "write_file": "writing a shared file"
            case "create_directory": "creating a shared directory"
            case "delete_path": "deleting a shared path"
            default: "a tool call"
            }
        }

        static func serializeArguments(_ arguments: [String: Any]) -> String {
            guard
                JSONSerialization.isValidJSONObject(arguments),
                let data = try? JSONSerialization.data(withJSONObject: arguments),
                let json = String(data: data, encoding: .utf8)
            else {
                return "{}"
            }
            return json
        }
    }

    public nonisolated enum TransportEvent: Equatable, Sendable {
        case audio(Data)
        case toolCall(ToolCall)
        case remoteAudioStarted
        case transcript(Transcript)
        case userSpeechStarted
        case userSpeechEnded
        case turnComplete
        case sessionEnded(reason: String?)
        case error(TransportFailure)
    }

    public nonisolated enum State: Equatable, Sendable {
        case idle
        case requestingPermission
        case creatingSession(SessionRequest)
        case connecting(Session)
        case listening(Session)
        case thinking(Session)
        case speaking(Session)
        case reconnecting(Reconnection, Session?)
        case failed(TransportFailure, Session?)
        case ended(reason: String, Session?)
    }

    public nonisolated enum MicrophoneMode: Equatable, Sendable {
        case live
        case muted
    }

    public nonisolated enum Event: Sendable {
        case startRequested
        case microphoneMuteToggled
        case permissionResolved(granted: Bool, message: String?)
        case sessionCreated(Session)
        case sessionCreationFailed(TransportFailure)
        case connectionEstablished(sessionID: String)
        case connectionFailed(sessionID: String, TransportFailure)
        case connectionEnded(sessionID: String)
        case transportFrame(sessionID: String, TransportFrame)
        case audioCaptured(sessionID: String, Data)
        case videoFrameCaptured(
            sessionID: String,
            Data,
            mimeType: String
        )
        case audioFailed(sessionID: String, String)
        case textSubmitted(String)
        case toolResponseSubmitted(ToolResponse)
        case interruptRequested
        case endRequested
        case dismissed
    }

    public nonisolated enum Effect: Equatable, Sendable {
        case requestMicrophonePermission
        case createSession(SessionRequest)
        case connect(Session)
        case startAudio(Session)
        case sendAudio(Data)
        case sendText(String)
        case sendToolResponse(ToolResponse)
        case emitToolCall(ToolCall)
        case sendVideo(Data, mimeType: String)
        case playAudio(Data)
        case flushAudio
        case interrupt
        case endConversation
        case saveConversation(Session)
    }

    public nonisolated struct Transition: Equatable, Sendable {
        public let state: State
        public let effect: Effect?
        public let microphoneMode: MicrophoneMode?

        public init(
            state: State,
            effect: Effect? = nil,
            microphoneMode: MicrophoneMode? = nil
        ) {
            self.state = state
            self.effect = effect
            self.microphoneMode = microphoneMode
        }
    }

    public nonisolated struct Actors: Sendable {
        public var makeAudioResource: @Sendable () -> AudioEngineResource
        public var requestMicrophonePermission: @Sendable (
            _ audio: AudioEngineResource
        ) async throws -> Void
        public var prepareConnection: @Sendable () async throws -> PreparedConnection
        public var createSession: @Sendable (
            _ userID: String,
            _ request: SessionRequest,
            _ prepared: PreparedConnection
        ) async throws -> Session
        public var connect: @Sendable (
            _ session: Session,
            _ prepared: PreparedConnection?
        ) async throws -> ConnectionResource
        public var nextFrame: @Sendable (
            _ connection: ConnectionResource
        ) async throws -> TransportFrame?
        public var startAudio: @Sendable (
            _ session: Session,
            _ audio: AudioEngineResource
        ) async throws -> AsyncStream<Data>
        public var sendAudio: @Sendable (
            _ connection: ConnectionResource,
            _ audio: Data
        ) async -> Void
        public var sendText: @Sendable (
            _ connection: ConnectionResource,
            _ text: String
        ) async -> Void
        public var sendToolResponse: @Sendable (
            _ connection: ConnectionResource,
            _ response: ToolResponse
        ) async -> Void
        public var sendVideo: @Sendable (
            _ connection: ConnectionResource,
            _ data: Data,
            _ mimeType: String
        ) async -> Void
        public var playAudio: @Sendable (
            _ audio: AudioEngineResource,
            _ data: Data
        ) async -> Void
        public var flushAudio: @Sendable (
            _ audio: AudioEngineResource
        ) async -> Void
        public var stopAudio: @Sendable (
            _ audio: AudioEngineResource
        ) async -> Void
        public var interrupt: @Sendable (
            _ connection: ConnectionResource
        ) async -> Void
        public var end: @Sendable (
            _ connection: ConnectionResource?,
            _ audio: AudioEngineResource?
        ) async -> Void
        public var closeConnection: @Sendable (
            _ connection: ConnectionResource
        ) async -> Void
        public var saveConversation: @Sendable (
            _ conversation: SavedConversation
        ) async throws -> Void

        public init(
            makeAudioResource: @escaping @Sendable () -> AudioEngineResource = {
                AudioEngineResource()
            },
            requestMicrophonePermission: @escaping @Sendable (
                _ audio: AudioEngineResource
            ) async throws -> Void = { _ in },
            prepareConnection: @escaping @Sendable () async throws -> PreparedConnection = {
                PreparedConnection(
                    sdpOffer: nil,
                    close: {},
                    connect: { _ in }
                )
            },
            createSession: @escaping @Sendable (
                _ userID: String,
                _ request: SessionRequest,
                _ prepared: PreparedConnection
            ) async throws -> Session = { _, _, _ in
                throw AgentPleaseAPIError(
                    statusCode: nil,
                    body: nil,
                    message: "No live session actor is configured."
                )
            },
            connect: @escaping @Sendable (
                _ session: Session,
                _ prepared: PreparedConnection?
            ) async throws -> ConnectionResource = { _, _ in
                throw AgentPleaseAPIError(
                    statusCode: nil,
                    body: nil,
                    message: "No live connection actor is configured."
                )
            },
            nextFrame: @escaping @Sendable (
                _ connection: ConnectionResource
            ) async throws -> TransportFrame? = { _ in nil },
            startAudio: @escaping @Sendable (
                _ session: Session,
                _ audio: AudioEngineResource
            ) async throws -> AsyncStream<Data> = { _, _ in
                AsyncStream { continuation in
                    continuation.finish()
                }
            },
            sendAudio: @escaping @Sendable (
                _ connection: ConnectionResource,
                _ audio: Data
            ) async -> Void = { _, _ in },
            sendText: @escaping @Sendable (
                _ connection: ConnectionResource,
                _ text: String
            ) async -> Void = { _, _ in },
            sendToolResponse: @escaping @Sendable (
                _ connection: ConnectionResource,
                _ response: ToolResponse
            ) async -> Void = { _, _ in },
            sendVideo: @escaping @Sendable (
                _ connection: ConnectionResource,
                _ data: Data,
                _ mimeType: String
            ) async -> Void = { _, _, _ in },
            playAudio: @escaping @Sendable (
                _ audio: AudioEngineResource,
                _ data: Data
            ) async -> Void = { _, _ in },
            flushAudio: @escaping @Sendable (
                _ audio: AudioEngineResource
            ) async -> Void = { _ in },
            stopAudio: @escaping @Sendable (
                _ audio: AudioEngineResource
            ) async -> Void = { _ in },
            interrupt: @escaping @Sendable (
                _ connection: ConnectionResource
            ) async -> Void = { _ in },
            end: @escaping @Sendable (
                _ connection: ConnectionResource?,
                _ audio: AudioEngineResource?
            ) async -> Void = { _, _ in },
            closeConnection: @escaping @Sendable (
                _ connection: ConnectionResource
            ) async -> Void = { _ in },
            saveConversation: @escaping @Sendable (
                _ conversation: SavedConversation
            ) async throws -> Void = { _ in }
        ) {
            self.makeAudioResource = makeAudioResource
            self.requestMicrophonePermission = requestMicrophonePermission
            self.prepareConnection = prepareConnection
            self.createSession = createSession
            self.connect = connect
            self.nextFrame = nextFrame
            self.startAudio = startAudio
            self.sendAudio = sendAudio
            self.sendText = sendText
            self.sendToolResponse = sendToolResponse
            self.sendVideo = sendVideo
            self.playAudio = playAudio
            self.flushAudio = flushAudio
            self.stopAudio = stopAudio
            self.interrupt = interrupt
            self.end = end
            self.closeConnection = closeConnection
            self.saveConversation = saveConversation
        }
    }

    private struct Context {
        var audio: AudioEngineResource?
        var microphoneMode: MicrophoneMode = .live
        var pendingConnection: PreparedConnection?
        var connection: ConnectionResource?
        #if canImport(WebRTC) && (os(iOS) || os(macOS))
        var webRTCResource: WebRTCResourceHandle?
        #endif
        var permissionTask: Task<Void, Never>?
        var sessionTask: Task<Void, Never>?
        var connectionTask: Task<Void, Never>?
        var audioTask: Task<Void, Never>?
        var audioSendTask: Task<Void, Never>?
        var playbackTask: Task<Void, Never>?
        var persistenceTask: Task<Void, Never>?
        var pendingSessionRequest: SessionRequest?
    }

    public let userID: String
    public private(set) var state: State
    public var onToolCall:
        (@MainActor (ToolCall) -> Void)?

    private let actors: Actors
    private let conversationStorage: ConversationStorageController?
    @ObservationIgnored private(set) lazy var folderSharing = FolderSharingController { [weak self] response in
        Task { @MainActor in self?.send(.toolResponseSubmitted(response)) }
    }
    #if os(iOS)
    private let liveActivityCoordinator = LiveActivityCoordinator()
    #endif
    private var context = Context()
    private var initialContext: String?
    private let savedConversation: SavedConversation?

    public init(
        userID: String,
        state: State = .idle,
        initialContext: String? = nil,
        savedConversation: SavedConversation? = nil,
        actors: Actors? = nil,
        conversationStorage: ConversationStorageController? = nil
    ) {
        self.userID = userID
        self.state = state
        self.initialContext = initialContext
        self.savedConversation = savedConversation
        self.actors = actors ?? .live()
        self.conversationStorage = conversationStorage
    }

    public func send(_ event: Event) {
        if case .startRequested = event {
            context.microphoneMode = .live
            let previous: Session?
            if case let .ended(_, session) = state {
                previous = session
            } else {
                previous = nil
            }
            let conversationIdentifier = previous.map { $0.conversationID ?? $0.id }
                ?? savedConversation?.id ?? UUID().uuidString
            let startedAt = previous?.startedAt ?? savedConversation?.createdAt ?? Date()
            context.pendingSessionRequest = SessionRequest(
                context: previous.flatMap { session in
                    guard !session.transcripts.isEmpty else { return nil }
                    return SavedConversation(
                        id: conversationIdentifier, userID: userID, provider: session.provider,
                        createdAt: startedAt, updatedAt: startedAt, messages: session.transcripts
                    ).contextText
                } ?? savedConversation?.contextText ?? initialContext,
                conversationID: conversationIdentifier,
                startedAt: startedAt,
                transcripts: previous?.transcripts ?? savedConversation?.messages ?? []
            )
            initialContext = nil
        }
        var transition = Self.transition(
            from: state,
            on: event,
            microphoneMode: context.microphoneMode
        )
        if case .requestingPermission = state,
           case let .permissionResolved(granted, _) = event,
           granted,
           case .creatingSession = transition.state {
            let request = context.pendingSessionRequest
                ?? SessionRequest()
            transition = Transition(
                state: .creatingSession(request),
                effect: .createSession(request)
            )
        }
        let previousSession = session(in: state)
        state = transition.state
        if let microphoneMode = transition.microphoneMode {
            context.microphoneMode = microphoneMode
        }
        let currentSession = session(in: state)
        let isTerminal: Bool
        switch state {
        case .ended, .failed:
            isTerminal = true
        default:
            isTerminal = false
        }
        if isTerminal {
            folderSharing.send(.conversationEnded)
        }
        if let currentSession,
           !currentSession.transcripts.isEmpty,
           (currentSession.transcripts != previousSession?.transcripts
            || isTerminal) {
            run(.saveConversation(currentSession))
        }
        if let previousSession, isTerminal || currentSession?.id != previousSession.id {
            conversationStorage?.send(.artifactConversationEnded(sessionIdentifier: previousSession.id))
        }
        if let effect = transition.effect {
            run(effect)
        }
        syncLiveActivity()
    }

    public func observeLiveActivity() {
        #if os(iOS)
        Task { [weak self] in
            await self?.liveActivityCoordinator.observe { [weak self] state in
                guard let self else {
                    return
                }
                if state.isMuted != isMicrophoneMuted {
                    send(.microphoneMuteToggled)
                }
                if state.endRequested {
                    send(.endRequested)
                }
            }
        }
        #endif
    }

    public func updateLiveActivityVisual(
        isScreenSharing: Bool,
        isCameraSharing: Bool
    ) {
        #if os(iOS)
        Task {
            await liveActivityCoordinator.updateVisual(
                isScreenSharing: isScreenSharing,
                isCameraSharing: isCameraSharing
            )
        }
        #endif
    }

    private func syncLiveActivity() {
        #if os(iOS)
        let status: String
        let isActive: Bool
        switch state {
        case .idle:
            status = "Ready"
            isActive = false
        case .requestingPermission, .creatingSession:
            status = "Starting…"
            isActive = true
        case .connecting:
            status = "Connecting…"
            isActive = true
        case .listening:
            status = "Listening"
            isActive = true
        case .thinking:
            status = "Thinking…"
            isActive = true
        case .speaking:
            status = "Speaking"
            isActive = true
        case .reconnecting:
            status = "Reconnecting…"
            isActive = true
        case .failed:
            status = "Connection failed"
            isActive = false
        case .ended:
            status = "Ended"
            isActive = false
        }
        if isActive {
            Task {
                await liveActivityCoordinator.updateStatus(
                    status,
                    isMuted: context.microphoneMode == .muted
                )
            }
        } else {
            Task {
                await liveActivityCoordinator.end()
            }
        }
        #endif
    }

    public var activeSession: Session? {
        session(in: state)
    }

    public var currentConversationID: String? {
        switch state {
        case .requestingPermission:
            nil
        case let .creatingSession(request):
            request.conversationID
        case let .connecting(session),
             let .listening(session),
             let .thinking(session),
             let .speaking(session):
            session.conversationID
        case let .reconnecting(_, session):
            session?.conversationID
        case .idle, .failed, .ended:
            nil
        }
    }

    public var isMicrophoneMuted: Bool {
        context.microphoneMode == .muted
    }

    private func session(in state: State) -> Session? {
        switch state {
        case let .connecting(session),
             let .listening(session),
             let .thinking(session),
             let .speaking(session):
            session
        case let .reconnecting(_, session):
            session
        case let .failed(_, session):
            session
        case let .ended(_, session):
            session
        default:
            nil
        }
    }

    public static func transition(
        from state: State,
        on event: Event,
        microphoneMode: MicrophoneMode = .live
    ) -> Transition {
        if case .microphoneMuteToggled = event {
            return Transition(
                state: state,
                microphoneMode: microphoneMode == .live ? .muted : .live
            )
        }
        if case .audioCaptured = event, microphoneMode == .muted {
            return Transition(state: state)
        }
        switch (state, event) {
        case (.idle, .startRequested),
             (.failed(_, _), .startRequested),
             (.ended(_, _), .startRequested):
            return Transition(
                state: .requestingPermission,
                effect: .requestMicrophonePermission
            )

        case let (.requestingPermission, .permissionResolved(granted, message)):
            if granted {
                let request = SessionRequest()
                return Transition(
                    state: .creatingSession(request),
                    effect: .createSession(request)
                )
            }
            return Transition(
                state: .failed(
                    TransportFailure(
                        code: "microphone_permission_denied",
                        message: message
                            ?? "Microphone access is needed for a live conversation.",
                        retryable: false
                    ),
                    nil
                )
            )

        case let (.creatingSession(request), .sessionCreated(session)):
            var createdSession = session
            createdSession.conversationID = request.conversationID
            createdSession.startedAt = request.startedAt
            createdSession.context = request.context
            createdSession.requiresVideo = request.requiresVideo
            createdSession.transcripts = request.transcripts
            return Transition(
                state: .connecting(createdSession),
                effect: .connect(createdSession)
            )

        case let (.creatingSession, .sessionCreationFailed(failure)):
            return Transition(state: .failed(failure, nil))

        case let (.reconnecting(reconnection, previousSession),
                  .sessionCreated(session)):
            var createdSession = session
            createdSession.conversationID =
                previousSession?.conversationID
                ?? reconnection.request.conversationID
            createdSession.startedAt =
                previousSession?.startedAt
                ?? reconnection.request.startedAt
            createdSession.context =
                previousSession?.context
                ?? reconnection.request.context
            createdSession.requiresVideo =
                previousSession?.requiresVideo
                ?? reconnection.request.requiresVideo
            createdSession.transcripts = previousSession?.transcripts ?? reconnection.request.transcripts
            return Transition(
                state: .connecting(createdSession),
                effect: .connect(createdSession)
            )

        case let (.reconnecting(_, previousSession), .sessionCreationFailed(failure)):
            return Transition(state: .failed(failure, previousSession))

        case let (.connecting(session), .connectionEstablished(sessionID))
        where session.id == sessionID:
            return Transition(
                state: .listening(session),
                effect: .startAudio(session)
            )

        case let (.connecting(session), .connectionFailed(sessionID, failure)),
             let (.listening(session), .connectionFailed(sessionID, failure)),
             let (.thinking(session), .connectionFailed(sessionID, failure)):
            guard session.id == sessionID else {
                return Transition(state: state)
            }
            let mayFallback = !session.hasAssistantAudioStarted
                && !session.excludedProviders.contains(session.provider)
            guard mayFallback else {
                return Transition(
                    state: .failed(failure, session),
                    effect: .endConversation
                )
            }
            let excludedProviders = session.excludedProviders + [session.provider]
            guard Set(excludedProviders).count < Provider.allCases.count else {
                return Transition(
                    state: .failed(failure, session),
                    effect: .endConversation
                )
            }
            let request = SessionRequest(
                preserving: session,
                excludedProviders: excludedProviders
            )
            let reconnection = Reconnection(
                request: request,
                failedProvider: session.provider,
                reason: failure.message
            )
            return Transition(
                state: .reconnecting(reconnection, session),
                effect: .createSession(request)
            )

        case let (.connecting(session), .connectionEnded(sessionID))
        where session.id == sessionID:
            let failure = TransportFailure(
                code: "connection_closed",
                message: "The live connection closed before it was ready.",
                retryable: true
            )
            let mayFallback = !session.hasAssistantAudioStarted
                && !session.excludedProviders.contains(session.provider)
            guard mayFallback else {
                return Transition(
                    state: .failed(failure, session),
                    effect: .endConversation
                )
            }
            let excludedProviders = session.excludedProviders + [session.provider]
            guard Set(excludedProviders).count < Provider.allCases.count else {
                return Transition(
                    state: .failed(failure, session),
                    effect: .endConversation
                )
            }
            let request = SessionRequest(
                preserving: session,
                excludedProviders: excludedProviders
            )
            let reconnection = Reconnection(
                request: request,
                failedProvider: session.provider,
                reason: failure.message
            )
            return Transition(
                state: .reconnecting(reconnection, session),
                effect: .createSession(request)
            )

        case let (.listening(session), .connectionEnded(sessionID)),
             let (.thinking(session), .connectionEnded(sessionID)):
            guard session.id == sessionID else {
                return Transition(state: state)
            }
            let failure = TransportFailure(
                code: "connection_closed",
                message: "The live connection closed.",
                retryable: true
            )
            let mayFallback = !session.hasAssistantAudioStarted
                && !session.excludedProviders.contains(session.provider)
            guard mayFallback else {
                return Transition(
                    state: .failed(failure, session),
                    effect: .endConversation
                )
            }
            let excludedProviders = session.excludedProviders + [session.provider]
            guard Set(excludedProviders).count < Provider.allCases.count else {
                return Transition(
                    state: .failed(failure, session),
                    effect: .endConversation
                )
            }
            let request = SessionRequest(
                preserving: session,
                excludedProviders: excludedProviders
            )
            let reconnection = Reconnection(
                request: request,
                failedProvider: session.provider,
                reason: failure.message
            )
            return Transition(
                state: .reconnecting(reconnection, session),
                effect: .createSession(request)
            )

        case let (.speaking(session), .connectionFailed(sessionID, failure))
        where session.id == sessionID:
            return Transition(
                state: .failed(failure, session),
                effect: .endConversation
            )

        case let (.speaking(session), .connectionEnded(sessionID))
        where session.id == sessionID:
            return Transition(
                state: .failed(
                    TransportFailure(
                        code: "connection_closed",
                        message: "The live connection closed.",
                        retryable: false
                    ),
                    session
                ),
                effect: .endConversation
            )

        case let (.connecting(session), .transportFrame(sessionID, frame)),
             let (.listening(session), .transportFrame(sessionID, frame)),
             let (.thinking(session), .transportFrame(sessionID, frame)),
             let (.speaking(session), .transportFrame(sessionID, frame)):
            guard session.id == sessionID else {
                return Transition(state: state)
            }

            var transportEventValue: TransportEvent?
            switch frame {
            case .remoteAudioStarted:
                transportEventValue = .remoteAudioStarted
            case let .data(data):
                switch session.transport {
                case .relayWebSocket:
                    if let message = (try? JSONSerialization.jsonObject(
                        with: data
                    )) as? [String: Any] {
                        if let type = message["type"] as? String {
                            switch type {
                            case "audio":
                                if let encoded = message["audio"] as? String,
                                   let audio = Data(base64Encoded: encoded) {
                                    transportEventValue = .audio(audio)
                                } else {
                                    transportEventValue = .error(
                                        TransportFailure(
                                            code: "invalid_transport_message",
                                            message: "The relay audio event had no valid audio.",
                                            retryable: false
                                        )
                                    )
                                }
                            case "transcript":
                                if let roleValue = message["role"] as? String,
                                   let text = message["text"] as? String {
                                    let role = TranscriptRole(
                                        rawValue: roleValue.lowercased()
                                    ) ?? .system
                                    transportEventValue = .transcript(
                                        Transcript(role: role, text: text)
                                    )
                                } else {
                                    transportEventValue = .error(
                                        TransportFailure(
                                            code: "invalid_transport_message",
                                            message: "The relay transcript event was incomplete.",
                                            retryable: false
                                        )
                                    )
                                }
                            case "tool_call":
                                if let name = message["name"] as? String,
                                   let callId = message["callId"] as? String {
                                    let arguments = message["arguments"]
                                        as? [String: Any]
                                    transportEventValue = .toolCall(
                                        ToolCall(
                                            name: name,
                                            callId: callId,
                                            arguments: arguments ?? [:]
                                        )
                                    )
                                } else {
                                    transportEventValue = .error(
                                        TransportFailure(
                                            code: "invalid_transport_message",
                                            message: "The relay tool call was incomplete.",
                                            retryable: false
                                        )
                                    )
                                }
                            case "turn_complete":
                                transportEventValue = .turnComplete
                            case "session_ended":
                                transportEventValue = .sessionEnded(
                                    reason: message["reason"] as? String
                                )
                            case "error":
                                let error = message["error"] as? [String: Any]
                                    ?? message
                                transportEventValue = .error(
                                    TransportFailure(
                                        code: error["code"] as? String,
                                        message: error["message"] as? String
                                            ?? "The live provider returned an error.",
                                        retryable: error["retryable"] as? Bool
                                            ?? false
                                    )
                                )
                            default:
                                transportEventValue = nil
                            }
                        } else {
                            transportEventValue = .error(
                                TransportFailure(
                                    code: "invalid_transport_message",
                                    message: "The relay message had no type.",
                                    retryable: false
                                )
                            )
                        }
                    } else {
                        transportEventValue = .error(
                            TransportFailure(
                                code: "invalid_transport_message",
                                message: "The relay sent invalid JSON.",
                                retryable: false
                            )
                        )
                    }

                case .webRTC:
                    if let event = (try? JSONSerialization.jsonObject(
                        with: data
                    )) as? [String: Any],
                       let type = event["type"] as? String {
                        switch type {
                        case "response.audio.delta",
                             "response.output_audio.delta":
                            if let encoded = event["delta"] as? String,
                               let audio = Data(base64Encoded: encoded) {
                                transportEventValue = .audio(audio)
                            }
                        case "response.audio_transcript.delta",
                             "response.output_audio_transcript.delta":
                            if let delta = event["delta"] as? String {
                                transportEventValue = .transcript(
                                    Transcript(
                                        role: .assistant,
                                        text: delta,
                                        isDelta: true
                                    )
                                )
                            }
                        case "response.audio_transcript.done",
                             "response.output_audio_transcript.done":
                            if let transcript = event["transcript"] as? String {
                                transportEventValue = .transcript(
                                    Transcript(
                                        role: .assistant,
                                        text: transcript
                                    )
                                )
                            }
                        case "response.text.delta", "response.output_text.delta":
                            if let delta = event["delta"] as? String {
                                transportEventValue = .transcript(
                                    Transcript(
                                        role: .assistant,
                                        text: delta,
                                        isDelta: true
                                    )
                                )
                            }
                        case "response.text.done", "response.output_text.done":
                            if let text = event["text"] as? String {
                                transportEventValue = .transcript(
                                    Transcript(role: .assistant, text: text)
                                )
                            }
                        case "conversation.item.input_audio_transcription.completed":
                            if let transcript = event["transcript"] as? String {
                                transportEventValue = .transcript(
                                    Transcript(role: .user, text: transcript)
                                )
                            }
                        case "response.output_audio_buffer.started",
                             "output_audio_buffer.started":
                            transportEventValue = .remoteAudioStarted
                        case "input_audio_buffer.speech_started":
                            transportEventValue = .userSpeechStarted
                        case "input_audio_buffer.speech_stopped":
                            transportEventValue = .userSpeechEnded
                        case "response.function_call_arguments.done":
                            if let name = event["name"] as? String,
                               let callId = event["call_id"] as? String {
                                var arguments: [String: Any] = [:]
                                if let argumentsText = event["arguments"]
                                    as? String,
                                   let data = argumentsText.data(using: .utf8),
                                   let parsed = (try? JSONSerialization
                                    .jsonObject(with: data))
                                    as? [String: Any] {
                                    arguments = parsed
                                }
                                transportEventValue = .toolCall(
                                    ToolCall(
                                        name: name,
                                        callId: callId,
                                        argumentsJSON:
                                            (event["arguments"] as? String)
                                            ?? ToolCall.serializeArguments(
                                                arguments
                                            )
                                    )
                                )
                            }
                        case "response.done":
                            if let response = event["response"] as? [String: Any],
                               response["status"] as? String == "failed" {
                                let details = response["status_details"]
                                    as? [String: Any]
                                let error = details?["error"] as? [String: Any]
                                transportEventValue = .error(
                                    TransportFailure(
                                        code: error?["code"] as? String
                                            ?? error?["type"] as? String,
                                        message: error?["message"] as? String
                                            ?? "The realtime response failed.",
                                        retryable: true
                                    )
                                )
                            } else {
                                transportEventValue = .turnComplete
                            }
                        case "error":
                            let error = event["error"] as? [String: Any]
                                ?? event
                            transportEventValue = .error(
                                TransportFailure(
                                    code: error["code"] as? String
                                        ?? error["type"] as? String,
                                    message: error["message"] as? String
                                        ?? "The realtime provider returned an error.",
                                    retryable: error["retryable"] as? Bool
                                        ?? true
                                )
                            )
                        case "session.ended", "session_ended":
                            transportEventValue = .sessionEnded(
                                reason: event["reason"] as? String
                            )
                        default:
                            transportEventValue = nil
                        }
                    } else {
                        transportEventValue = .error(
                            TransportFailure(
                                code: "invalid_oai_event",
                                message: "The realtime data channel sent an invalid event.",
                                retryable: false
                            )
                        )
                    }

                case .awsWebSocket:
                    if let root = (try? JSONSerialization.jsonObject(
                        with: data
                    )) as? [String: Any] {
                        let errorKeys = [
                            "modelStreamErrorException",
                            "modelErrorException",
                            "throttlingException",
                            "serviceUnavailableException",
                            "internalServerException",
                            "validationException",
                            "accessDeniedException",
                        ]
                        var matchedError: (key: String, payload: [String: Any])?
                        for key in errorKeys where matchedError == nil {
                            if let payload = root[key] as? [String: Any] {
                                matchedError = (key, payload)
                            }
                        }
                        if let matchedError {
                            let retryable = matchedError.key == "throttlingException"
                                || matchedError.key == "serviceUnavailableException"
                                || matchedError.key == "internalServerException"
                                || matchedError.key == "modelStreamErrorException"
                            transportEventValue = .error(
                                TransportFailure(
                                    code: matchedError.key,
                                    message: matchedError.payload["message"]
                                        as? String
                                        ?? matchedError.payload["originalMessage"]
                                            as? String
                                        ?? matchedError.key,
                                    retryable: retryable
                                )
                            )
                        } else if let error = root["error"] as? [String: Any] {
                            transportEventValue = .error(
                                TransportFailure(
                                    code: error["code"] as? String,
                                    message: error["message"] as? String
                                        ?? "Bedrock returned an error.",
                                    retryable: error["retryable"] as? Bool
                                        ?? false
                                )
                            )
                        } else if let event = root["event"] as? [String: Any] {
                            if let audio = event["audioOutput"] as? [String: Any],
                               let encoded = audio["content"] as? String,
                               let audioData = Data(base64Encoded: encoded) {
                                transportEventValue = .audio(audioData)
                            } else if let textOutput = event["textOutput"]
                                as? [String: Any],
                                      let text = textOutput["content"] as? String {
                                let role: TranscriptRole
                                switch (textOutput["role"] as? String)?.lowercased() {
                                case "user":
                                    role = .user
                                case "assistant":
                                    role = .assistant
                                default:
                                    role = .system
                                }
                                transportEventValue = .transcript(
                                    Transcript(
                                        role: role,
                                        text: text,
                                        isDelta: true,
                                        appendsWithSpace: true
                                    )
                                )
                            } else if let toolUse = event["toolUse"]
                                as? [String: Any],
                                          let name = toolUse["toolName"]
                                              as? String,
                                          let callId = toolUse["toolUseId"]
                                              as? String {
                                var arguments: [String: Any] = [:]
                                if let content = toolUse["content"]
                                    as? String,
                                   let data = content.data(using: .utf8),
                                   let parsed = (try? JSONSerialization
                                    .jsonObject(with: data))
                                    as? [String: Any] {
                                    arguments = parsed
                                }
                                transportEventValue = .toolCall(
                                    ToolCall(
                                        name: name,
                                        callId: callId,
                                        contentId: toolUse["contentId"]
                                            as? String,
                                        argumentsJSON:
                                            (toolUse["content"] as? String)
                                            ?? ToolCall.serializeArguments(
                                                arguments
                                            )
                                    )
                                )
                            } else if let contentStart = event["contentStart"]
                                as? [String: Any],
                                          (contentStart["role"] as? String)?
                                .uppercased() == "USER" {
                                transportEventValue = .userSpeechStarted
                            } else if let contentEnd = event["contentEnd"]
                                as? [String: Any] {
                                if (contentEnd["type"] as? String)?
                                    .uppercased() == "AUDIO" {
                                    transportEventValue = .turnComplete
                                }
                            } else if event["completionEnd"] != nil {
                                transportEventValue = .turnComplete
                            } else if event["sessionEnd"] != nil {
                                transportEventValue = .sessionEnded(reason: nil)
                            }
                        }
                    } else {
                        transportEventValue = .error(
                            TransportFailure(
                                code: "invalid_aws_event",
                                message: "Bedrock returned invalid event JSON.",
                                retryable: false
                            )
                        )
                    }
                }
            }

            guard let transportEventValue else {
                return Transition(state: state)
            }

            var updatedSession = session
            switch transportEventValue {
            case let .toolCall(call):
                let identity = ToolCallIdentity(
                    name: call.name, callIdentifier: call.callId, contentIdentifier: call.contentId
                )
                guard session.toolCalls[identity] == nil else { return Transition(state: state) }
                updatedSession.toolCalls[identity] = .started
                updatedSession.transcripts.append(.init(role: .tool, text: "Started \(call.activityName)"))
                let updatedState: State = switch state {
                case .connecting: .connecting(updatedSession)
                case .listening: .listening(updatedSession)
                case .thinking: .thinking(updatedSession)
                case .speaking: .speaking(updatedSession)
                default: state
                }
                return Transition(
                    state: updatedState,
                    effect: .emitToolCall(call)
                )

            case let .audio(audioData):
                updatedSession.hasAssistantAudioStarted = true
                var effect: Effect?
                if !audioData.isEmpty {
                    switch session.transport {
                    case .webRTC:
                        break
                    case .relayWebSocket, .awsWebSocket:
                        effect = .playAudio(audioData)
                    }
                }
                return Transition(
                    state: .speaking(updatedSession),
                    effect: effect
                )

            case .remoteAudioStarted:
                updatedSession.hasAssistantAudioStarted = true
                return Transition(state: .speaking(updatedSession))

            case let .transcript(transcript):
                if transcript.text.isEmpty || transcript.role == .tool {
                    return Transition(state: state)
                }
                if let lastIndex = updatedSession.transcripts.indices.last,
                   updatedSession.transcripts[lastIndex].role == transcript.role {
                    let previous = updatedSession.transcripts[lastIndex]
                    let replacesDeltaWithComplete =
                        previous.isDelta && !transcript.isDelta
                    let needsSpace = transcript.isDelta
                        ? transcript.appendsWithSpace
                        : true
                    let hasBoundaryWhitespace =
                        previous.text.last?.isWhitespace == true
                        || transcript.text.first?.isWhitespace == true
                    let separator = needsSpace && !hasBoundaryWhitespace
                        ? " "
                        : ""
                    let combined = Transcript(
                        id: previous.id,
                        role: transcript.role,
                        text: replacesDeltaWithComplete
                            ? transcript.text
                            : previous.text + separator + transcript.text,
                        isDelta: transcript.isDelta,
                        appendsWithSpace: transcript.appendsWithSpace
                    )
                    updatedSession.transcripts[lastIndex] = combined
                } else {
                    updatedSession.transcripts.append(transcript)
                }
                switch transcript.role {
                case .assistant:
                    return Transition(state: .speaking(updatedSession))
                case .user, .system, .tool:
                    return Transition(state: .listening(updatedSession))
                }

            case .userSpeechStarted:
                return Transition(
                    state: .listening(updatedSession),
                    effect: .flushAudio
                )

            case .userSpeechEnded:
                return Transition(state: .thinking(updatedSession))

            case .turnComplete:
                return Transition(state: .listening(updatedSession))

            case let .sessionEnded(reason):
                for entry in updatedSession.toolCalls.filter({ $0.value == .started })
                    .sorted(by: { $0.key.callIdentifier < $1.key.callIdentifier }) {
                    let activityName = ToolCall(name: entry.key.name, callId: entry.key.callIdentifier).activityName
                    updatedSession.transcripts.append(.init(role: .tool, text: "Cancelled: \(activityName)"))
                    updatedSession.toolCalls[entry.key] = .finished
                }
                return Transition(
                    state: .ended(
                        reason: reason ?? "The live session ended.",
                        updatedSession
                    ),
                    effect: .endConversation
                )

            case let .error(failure):
                let isRateLimited = failure.code?.lowercased()
                    .contains("rate") == true
                    || failure.code?.lowercased().contains("throttl") == true
                    || failure.code == "429"
                let mayFallback = !updatedSession.hasAssistantAudioStarted
                    && (failure.retryable || isRateLimited)
                    && !updatedSession.excludedProviders.contains(
                        updatedSession.provider
                    )
                guard mayFallback else {
                    return Transition(
                        state: .failed(failure, updatedSession),
                        effect: .endConversation
                    )
                }
                let excludedProviders = updatedSession.excludedProviders
                    + [updatedSession.provider]
                guard Set(excludedProviders).count < Provider.allCases.count else {
                    return Transition(
                        state: .failed(failure, updatedSession),
                        effect: .endConversation
                    )
                }
                let request = SessionRequest(
                    preserving: updatedSession,
                    excludedProviders: excludedProviders
                )
                let reconnection = Reconnection(
                    request: request,
                    failedProvider: updatedSession.provider,
                    reason: failure.message
                )
                return Transition(
                    state: .reconnecting(reconnection, updatedSession),
                    effect: .createSession(request)
                )
            }

        case let (.listening(session), .audioCaptured(sessionID, audio))
        where session.id == sessionID:
            return Transition(state: state, effect: .sendAudio(audio))

        case let (.thinking(session), .audioCaptured(sessionID, audio))
        where session.id == sessionID:
            return Transition(state: state, effect: .sendAudio(audio))

        case let (.listening(session),
                  .videoFrameCaptured(sessionID, data, mimeType))
        where session.id == sessionID:
            return Transition(
                state: state,
                effect: .sendVideo(data, mimeType: mimeType)
            )

        case let (.thinking(session),
                  .videoFrameCaptured(sessionID, data, mimeType))
        where session.id == sessionID:
            return Transition(
                state: state,
                effect: .sendVideo(data, mimeType: mimeType)
            )

        case let (.speaking(session),
                  .videoFrameCaptured(sessionID, data, mimeType))
        where session.id == sessionID:
            return Transition(
                state: state,
                effect: .sendVideo(data, mimeType: mimeType)
            )

        case let (.connecting(session),
                  .videoFrameCaptured(sessionID, data, mimeType))
        where session.id == sessionID:
            return Transition(
                state: state,
                effect: .sendVideo(data, mimeType: mimeType)
            )

        case let (.speaking(session), .audioCaptured(sessionID, audio))
        where session.id == sessionID:
            return Transition(state: state, effect: .sendAudio(audio))

        case let (.listening(session), .audioFailed(sessionID, message))
        where session.id == sessionID:
            return Transition(
                state: .failed(
                    TransportFailure(
                        code: "audio_capture_failed",
                        message: message,
                        retryable: false
                    ),
                    session
                ),
                effect: .endConversation
            )

        case let (.listening(session), .textSubmitted(text)),
             let (.thinking(session), .textSubmitted(text)),
             let (.speaking(session), .textSubmitted(text)):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return Transition(state: state)
            }
            return Transition(
                state: .thinking(session),
                effect: .sendText(trimmed)
            )

        case let (.connecting(session), .toolResponseSubmitted(response)),
             let (.listening(session), .toolResponseSubmitted(response)),
             let (.thinking(session), .toolResponseSubmitted(response)),
             let (.speaking(session), .toolResponseSubmitted(response)):
            let identity = ToolCallIdentity(
                name: response.name, callIdentifier: response.callId, contentIdentifier: response.contentId
            )
            guard session.toolCalls[identity] == .started else { return Transition(state: state) }
            let payload = (try? JSONSerialization.jsonObject(with: Data(response.responseJSON.utf8))) as? [String: Any]
            let outcome = switch payload?["status"] as? String {
            case "ok", "saved", "updated", "submitted": "Succeeded"
            case "cancelled": "Cancelled"
            case "error", "failed": "Failed"
            default: "Returned a result"
            }
            var updatedSession = session
            updatedSession.toolCalls[identity] = .finished
            let activityName = ToolCall(name: response.name, callId: response.callId).activityName
            updatedSession.transcripts.append(.init(role: .tool, text: "\(outcome): \(activityName)"))
            let updatedState: State = switch state {
            case .connecting: .connecting(updatedSession)
            case .listening: .listening(updatedSession)
            case .thinking: .thinking(updatedSession)
            case .speaking: .speaking(updatedSession)
            default: state
            }
            return Transition(
                state: updatedState,
                effect: .sendToolResponse(response)
            )

        case let (.listening(session), .interruptRequested),
             let (.thinking(session), .interruptRequested),
             let (.speaking(session), .interruptRequested):
            return Transition(
                state: .listening(session),
                effect: .interrupt
            )

        case (.requestingPermission, .endRequested),
             (.creatingSession, .endRequested),
             (.connecting, .endRequested),
             (.listening, .endRequested),
             (.thinking, .endRequested),
             (.speaking, .endRequested),
             (.reconnecting(_, _), .endRequested):
            var session: Session?
            switch state {
            case let .connecting(value), let .listening(value),
                 let .thinking(value), let .speaking(value):
                session = value
            case let .reconnecting(_, previousSession):
                session = previousSession
            default:
                session = nil
            }
            if var endingSession = session {
                for entry in endingSession.toolCalls.filter({ $0.value == .started })
                    .sorted(by: { $0.key.callIdentifier < $1.key.callIdentifier }) {
                    let activityName = ToolCall(name: entry.key.name, callId: entry.key.callIdentifier).activityName
                    endingSession.transcripts.append(.init(role: .tool, text: "Cancelled: \(activityName)"))
                    endingSession.toolCalls[entry.key] = .finished
                }
                session = endingSession
            }
            return Transition(
                state: .ended(reason: "Ended by you.", session),
                effect: .endConversation
            )

        case (.failed(_, _), .dismissed),
             (.ended(_, _), .dismissed):
            return Transition(state: .idle)

        default:
            return Transition(state: state)
        }
    }

    private func run(_ effect: Effect) {
        switch effect {
        case .requestMicrophonePermission:
            context.permissionTask?.cancel()
            if context.audio == nil {
                context.audio = actors.makeAudioResource()
            }
            guard let audio = context.audio else {
                return
            }
            context.permissionTask = Task { [weak self] in
                guard let self else { return }
                do {
                    try await actors.requestMicrophonePermission(audio)
                    send(.permissionResolved(granted: true, message: nil))
                } catch {
                    send(
                        .permissionResolved(
                            granted: false,
                            message: (error as? LocalizedError)?
                                .errorDescription
                                ?? error.localizedDescription
                        )
                    )
                }
            }

        case let .createSession(request):
            context.sessionTask?.cancel()
            context.connectionTask?.cancel()
            context.audioTask?.cancel()
            let previousConnection = context.connection
            let previousPending = context.pendingConnection
            let audio = context.audio
            context.connection = nil
            context.pendingConnection = nil
            context.sessionTask = Task { [weak self, actors] in
                if previousConnection != nil, let audio {
                    await actors.stopAudio(audio)
                }
                if let previousConnection {
                    await actors.closeConnection(previousConnection)
                }
                previousPending?.close()
                guard let self else { return }
                do {
                    let prepared = try await actors.prepareConnection()
                    self.context.pendingConnection = prepared
                    #if canImport(WebRTC) && (os(iOS) || os(macOS))
                    self.context.webRTCResource = prepared.webRTCResource
                    #endif
                    let session = try await actors.createSession(
                        self.userID,
                        request,
                        prepared
                    )
                    #if canImport(WebRTC) && (os(iOS) || os(macOS))
                    self.context.webRTCResource = prepared.webRTCResource
                    #endif
                    self.send(.sessionCreated(session))
                } catch {
                    self.context.pendingConnection?.close()
                    self.context.pendingConnection = nil
                    #if canImport(WebRTC) && (os(iOS) || os(macOS))
                    self.context.webRTCResource = nil
                    #endif
                    let failure: TransportFailure
                    if let transportError = error as? LiveTransportError {
                        failure = transportError.failure
                    } else if let apiError = error as? AgentPleaseAPIError {
                        failure = TransportFailure(
                            code: apiError.statusCode.map(String.init),
                            message: apiError.message,
                            retryable: apiError.statusCode == 429
                                || (apiError.statusCode ?? 0) >= 500
                        )
                    } else if let urlError = error as? URLError {
                        failure = TransportFailure(
                            code: String(urlError.code.rawValue),
                            message: urlError.localizedDescription,
                            retryable: true
                        )
                    } else {
                        failure = TransportFailure(
                            message: (error as? LocalizedError)?
                                .errorDescription
                                ?? error.localizedDescription,
                            retryable: false
                        )
                    }
                    self.send(.sessionCreationFailed(failure))
                }
            }

        case let .connect(session):
            context.connectionTask?.cancel()
            let previousConnection = context.connection
            context.connection = nil
            context.connectionTask = Task { [weak self, actors] in
                if let previousConnection {
                    await actors.closeConnection(previousConnection)
                }
                guard let self else { return }
                do {
                    #if canImport(WebRTC) && (os(iOS) || os(macOS))
                    self.context.webRTCResource =
                        self.context.pendingConnection?.webRTCResource
                    #endif
                    let connection = try await actors.connect(
                        session,
                        self.context.pendingConnection
                    )
                    guard !Task.isCancelled else {
                        await actors.closeConnection(connection)
                        return
                    }
                    self.context.connection = connection
                    self.context.pendingConnection = nil
                    self.send(
                        .connectionEstablished(sessionID: session.id)
                    )
                    while let frame = try await actors.nextFrame(connection) {
                        try Task.checkCancellation()
                        self.send(
                            .transportFrame(
                                sessionID: session.id,
                                frame
                            )
                        )
                    }
                    self.send(.connectionEnded(sessionID: session.id))
                } catch is CancellationError {
                    return
                } catch {
                    if Task.isCancelled {
                        return
                    }
                    self.context.pendingConnection?.close()
                    self.context.pendingConnection = nil
                    #if canImport(WebRTC) && (os(iOS) || os(macOS))
                    self.context.webRTCResource = nil
                    #endif
                    let failure: TransportFailure
                    if let transportError = error as? LiveTransportError {
                        failure = transportError.failure
                    } else if let apiError = error as? AgentPleaseAPIError {
                        failure = TransportFailure(
                            code: apiError.statusCode.map(String.init),
                            message: apiError.message,
                            retryable: apiError.statusCode == 429
                                || (apiError.statusCode ?? 0) >= 500
                        )
                    } else if let urlError = error as? URLError {
                        failure = TransportFailure(
                            code: String(urlError.code.rawValue),
                            message: urlError.localizedDescription,
                            retryable: true
                        )
                    } else {
                        failure = TransportFailure(
                            message: (error as? LocalizedError)?
                                .errorDescription
                                ?? error.localizedDescription,
                            retryable: false
                        )
                    }
                    self.send(
                        .connectionFailed(
                            sessionID: session.id,
                            failure
                        )
                    )
                }
            }

        case let .startAudio(session):
            context.audioTask?.cancel()
            guard let audio = context.audio else {
                send(
                    .audioFailed(
                        sessionID: session.id,
                        "Audio is not available."
                    )
                )
                return
            }
            context.audioTask = Task { [weak self, actors] in
                guard let self else { return }
                do {
                    let audioStream = try await actors.startAudio(
                        session,
                        audio
                    )
                    for await data in audioStream {
                        if Task.isCancelled {
                            return
                        }
                        self.send(
                            .audioCaptured(
                                sessionID: session.id,
                                data
                            )
                        )
                    }
                } catch {
                    self.send(
                        .audioFailed(
                            sessionID: session.id,
                            (error as? LocalizedError)?.errorDescription
                                ?? error.localizedDescription
                        )
                    )
                }
            }

        case let .sendAudio(audio):
            guard let connection = context.connection else {
                return
            }
            let previousTask = context.audioSendTask
            context.audioSendTask = Task { [actors] in
                await previousTask?.value
                await actors.sendAudio(connection, audio)
            }

        case let .sendText(text):
            guard let connection = context.connection else {
                return
            }
            let previousTask = context.audioSendTask
            context.audioSendTask = Task { [actors] in
                await previousTask?.value
                await actors.sendText(connection, text)
            }

        case let .sendToolResponse(response):
            guard let connection = context.connection else {
                return
            }
            let previousTask = context.audioSendTask
            context.audioSendTask = Task { [actors] in
                await previousTask?.value
                await actors.sendToolResponse(connection, response)
            }

        case let .emitToolCall(call):
            if [ConversationStorageMachine.artifactToolName, ConversationStorageMachine.updateArtifactToolName].contains(call.name),
               let session = activeSession, let conversationStorage {
                let conversation = SavedConversation(
                    id: session.conversationID ?? session.id, userID: userID, provider: session.provider,
                    createdAt: session.startedAt ?? Date(), updatedAt: Date(), messages: session.transcripts
                )
                conversationStorage.send(.artifactRequested(.init(
                    sessionIdentifier: session.id, call: call, conversation: conversation,
                    respond: { [weak self] response in
                        Task { @MainActor in
                            guard let self, self.currentConversationID != nil,
                                  self.activeSession?.id == session.id else { return }
                            self.send(.toolResponseSubmitted(response))
                        }
                    }
                )))
            } else if ["list_files", "read_file", "write_file", "create_directory", "delete_path"].contains(call.name) {
                let arguments = call.arguments
                folderSharing.send(.toolCallReceived(.init(
                    name: call.name,
                    callId: call.callId,
                    contentId: call.contentId,
                    shareId: arguments["shareId"] as? String ?? "",
                    path: arguments["path"] as? String,
                    content: arguments["content"] as? String
                )))
            } else {
                onToolCall?(call)
            }

        case let .sendVideo(data, mimeType):
            guard let connection = context.connection else {
                return
            }
            let previousTask = context.audioSendTask
            context.audioSendTask = Task { [actors] in
                await previousTask?.value
                await actors.sendVideo(connection, data, mimeType)
            }

        case let .playAudio(audio):
            guard let audioResource = context.audio else {
                return
            }
            let previousTask = context.playbackTask
            context.playbackTask = Task { [actors] in
                await previousTask?.value
                await actors.playAudio(audioResource, audio)
            }

        case .flushAudio:
            guard let audio = context.audio else {
                return
            }
            context.playbackTask?.cancel()
            context.playbackTask = Task { [actors] in
                await actors.flushAudio(audio)
            }

        case .interrupt:
            let connection = context.connection
            let audio = context.audio
            context.playbackTask?.cancel()
            context.playbackTask = Task { [actors] in
                if let audio {
                    await actors.flushAudio(audio)
                }
                if let connection {
                    await actors.interrupt(connection)
                }
            }

        case let .saveConversation(session):
            guard !session.transcripts.isEmpty else {
                return
            }
            let conversation = SavedConversation(
                id: session.conversationID ?? session.id,
                userID: userID,
                provider: session.provider,
                createdAt: session.startedAt ?? Date(),
                updatedAt: Date(),
                messages: session.transcripts
            )
            let previousTask = context.persistenceTask
            context.persistenceTask = Task { [actors, conversationStorage] in
                await previousTask?.value
                if let conversationStorage {
                    try? await conversationStorage.persist(conversation)
                } else {
                    try? await actors.saveConversation(conversation)
                }
            }

        case .endConversation:
            context.permissionTask?.cancel()
            context.sessionTask?.cancel()
            context.connectionTask?.cancel()
            context.audioTask?.cancel()
            context.audioSendTask?.cancel()
            context.playbackTask?.cancel()
            let connection = context.connection
            let pendingConnection = context.pendingConnection
            let audio = context.audio
            context.connection = nil
            context.pendingConnection = nil
            #if canImport(WebRTC) && (os(iOS) || os(macOS))
            context.webRTCResource = nil
            #endif
            Task { [actors] in
                await actors.end(connection, audio)
                pendingConnection?.close()
            }
        }
    }

}

public nonisolated struct LiveTransportError: Error, LocalizedError, Sendable {
    public let failure: LiveConversationMachine.TransportFailure

    public init(failure: LiveConversationMachine.TransportFailure) {
        self.failure = failure
    }

    public var errorDescription: String? {
        failure.message
    }
}

typealias Machine = LiveConversationMachine

final class RelayConnectionResource: @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    private init(task: URLSessionWebSocketTask) {
        self.task = task
    }

    static func connect(
        url: URL
    ) async throws -> RelayConnectionResource {
        let task = URLSession.shared.webSocketTask(with: url)
        task.resume()
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error {
                    continuation.resume(
                        throwing: LiveTransportError(
                            failure: .init(
                                code: "relay_connection_failed",
                                message: error.localizedDescription,
                                retryable: true
                            )
                        )
                    )
                } else {
                    continuation.resume()
                }
            }
        }
        return RelayConnectionResource(task: task)
    }

    func nextFrame() async throws -> Machine.TransportFrame? {
        let message = try await task.receive()
        switch message {
        case let .string(text):
            return .data(Data(text.utf8))
        case let .data(data):
            return .data(data)
        @unknown default:
            return nil
        }
    }

    func sendAudio(_ audio: Data) async throws {
        try await sendJSON([
            "type": "input_audio",
            "audio": audio.base64EncodedString(),
        ])
    }

    func sendText(_ text: String) async throws {
        try await sendJSON([
            "type": "input_text",
            "text": text,
        ])
    }

    func sendToolResponse(_ response: Machine.ToolResponse) async throws {
        guard let responseData = response.responseJSON.data(using: .utf8),
              let payload = (try? JSONSerialization.jsonObject(
                with: responseData
              )) as? [String: Any]
        else {
            throw LiveTransportError(
                failure: .init(
                    code: "invalid_tool_response",
                    message: "The tool response could not be encoded.",
                    retryable: false
                )
            )
        }
        try await sendJSON([
            "type": "tool_response",
            "name": response.name,
            "callId": response.callId,
            "response": payload,
        ])
    }

    func sendVideo(_ video: Data, mimeType: String) async throws {
        try await sendJSON([
            "type": "input_video",
            "video": video.base64EncodedString(),
            "mimeType": mimeType,
        ])
    }

    func interrupt() async throws {
        try await sendJSON(["type": "interrupt"])
    }

    func end() async {
        try? await sendJSON(["type": "end"])
        close()
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
    }

    private func sendJSON(_ object: [String: Any]) async throws {
        do {
            let data = try JSONSerialization.data(withJSONObject: object)
            guard let text = String(data: data, encoding: .utf8) else {
                throw LiveTransportError(
                    failure: .init(
                        code: "invalid_transport_message",
                        message: "The relay message could not be encoded.",
                        retryable: false
                    )
                )
            }
            try await task.send(.string(text))
        } catch let error as LiveTransportError {
            throw error
        } catch {
            throw LiveTransportError(
                failure: .init(
                    code: "relay_send_failed",
                    message: error.localizedDescription,
                    retryable: true
                )
            )
        }
    }
}

#if canImport(AWSBedrockRuntime) && canImport(AWSSDKIdentity)
public final class AWSConnectionResource: @unchecked Sendable {
    private static let defaultSystemInstructions = """
        You are Agent P, a warm and capable voice assistant. 
        Keep replies concise, natural, and helpful.
        If you do not know an answer or need current information, use the available web_search tool before answering. Do not guess; if the search results do not support an answer, say you do not know.
        """

    private let inputContinuation: AsyncThrowingStream<
        BedrockRuntimeClientTypes.InvokeModelWithBidirectionalStreamInput,
        Error
    >.Continuation
    private let promptName = UUID().uuidString
    private let audioContentName = UUID().uuidString
    private let systemContentName = UUID().uuidString
    private var outputIterator: AsyncThrowingStream<
        BedrockRuntimeClientTypes.InvokeModelWithBidirectionalStreamOutput,
        Error
    >.AsyncIterator?

    init(
        modelID: String,
        credentials: Machine.AWSCredentials,
        region: String,
        systemInstructions: String?
    ) async throws {
        let identity = AWSCredentialIdentity(
            accessKey: credentials.accessKeyID,
            secret: credentials.secretAccessKey,
            expiration: credentials.expiresAt,
            sessionToken: credentials.sessionToken
        )
        let configuration = try await BedrockRuntimeClient
            .BedrockRuntimeClientConfig(
                awsCredentialIdentityResolver:
                    StaticAWSCredentialIdentityResolver(identity),
                region: region
            )
        let client = BedrockRuntimeClient(config: configuration)
        let (inputStream, inputContinuation) =
            AsyncThrowingStream<
                BedrockRuntimeClientTypes.InvokeModelWithBidirectionalStreamInput,
                Error
            >.makeStream()
        self.inputContinuation = inputContinuation
        for event in try Self.preambleEvents(
            promptName: promptName,
            audioContentName: audioContentName,
            systemContentName: systemContentName,
            systemInstructions: systemInstructions
        ) {
            inputContinuation.yield(
                .chunk(
                    BedrockRuntimeClientTypes.BidirectionalInputPayloadPart(
                        bytes: event
                    )
                )
            )
        }

        let output = try await client.invokeModelWithBidirectionalStream(
            input: InvokeModelWithBidirectionalStreamInput(
                body: inputStream,
                modelId: modelID
            )
        )
        guard let body = output.body else {
            throw LiveTransportError(
                failure: .init(
                    code: "aws_stream_missing",
                    message: "Bedrock did not return a response stream.",
                    retryable: true
                )
            )
        }
        outputIterator = body.makeAsyncIterator()
    }

    func nextFrame() async throws -> Machine.TransportFrame? {
        guard var iterator = outputIterator else {
            return nil
        }
        let event = try await iterator.next()
        outputIterator = iterator
        guard let event else {
            return nil
        }
        switch event {
        case let .chunk(payload):
            guard let bytes = payload.bytes else {
                return try await nextFrame()
            }
            return .data(bytes)
        case let .sdkUnknown(value):
            throw LiveTransportError(
                failure: .init(
                    code: "aws_unknown_event",
                    message: "Bedrock returned an unknown event: \(value).",
                    retryable: false
                )
            )
        }
    }

    func sendAudio(_ audio: Data) async {
        inputContinuation.yield(
            .chunk(
                BedrockRuntimeClientTypes.BidirectionalInputPayloadPart(
                    bytes: Self.eventData([
                        "audioInput": [
                            "promptName": promptName,
                            "contentName": audioContentName,
                            "content": audio.base64EncodedString(),
                        ],
                    ])
                )
            )
        )
    }

    func sendToolResponse(_ response: Machine.ToolResponse) async {
        inputContinuation.yield(
            .chunk(
                BedrockRuntimeClientTypes.BidirectionalInputPayloadPart(
                    bytes: Self.eventData([
                        "toolResult": [
                            "promptName": promptName,
                            "contentName":
                                response.contentId ?? response.callId,
                            "toolUseId": response.callId,
                            "content": response.responseJSON,
                        ],
                    ])
                )
            )
        )
    }

    func sendText(_ text: String) async {
        let contentName = UUID().uuidString
        for event in [
            [
                "contentStart": [
                    "promptName": promptName,
                    "contentName": contentName,
                    "type": "TEXT",
                    "interactive": true,
                    "role": "USER",
                    "textInputConfiguration": [
                        "mediaType": "text/plain",
                    ],
                ],
            ],
            [
                "textInput": [
                    "promptName": promptName,
                    "contentName": contentName,
                    "content": text,
                ],
            ],
            [
                "contentEnd": [
                    "promptName": promptName,
                    "contentName": contentName,
                ],
            ],
        ] {
            inputContinuation.yield(
                .chunk(
                    BedrockRuntimeClientTypes.BidirectionalInputPayloadPart(
                        bytes: Self.eventData(event)
                    )
                )
            )
        }
    }

    func end() {
        for event in [
            ["contentEnd": [
                "promptName": promptName,
                "contentName": audioContentName,
            ]],
            ["promptEnd": [
                "promptName": promptName,
            ]],
            ["sessionEnd": [:]],
        ] {
            inputContinuation.yield(
                .chunk(
                    BedrockRuntimeClientTypes.BidirectionalInputPayloadPart(
                        bytes: Self.eventData(event)
                    )
                )
            )
        }
        inputContinuation.finish()
    }

    func close() {
        inputContinuation.finish()
    }

    static func preambleEvents(
        promptName: String,
        audioContentName: String,
        systemContentName: String,
        systemInstructions: String?
    ) throws -> [Data] {
        let instructions = systemInstructions?.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        let systemPrompt: String
        if let instructions, !instructions.isEmpty {
            systemPrompt = instructions
        } else {
            systemPrompt = defaultSystemInstructions
        }
        let toolSchema = try JSONSerialization.data(
            withJSONObject: [
                "type": "object",
                "properties": [
                    "kind": [
                        "type": "string",
                        "enum": [
                            "bug",
                            "feature",
                            "feedback",
                        ],
                        "description": "The kind of feedback: bug for a defect, feature for a requested capability, feedback for anything else.",
                    ],
                    "title": [
                        "type": "string",
                        "description": "A short, specific issue title, at most 200 characters.",
                    ],
                    "description": [
                        "type": "string",
                        "description": "What happened or what is wanted, including steps to reproduce, expected behavior, and actual behavior when relevant.",
                    ],
                ],
                "required": [
                    "kind",
                    "title",
                    "description",
                ],
            ]
        )
        let searchToolSchema = try JSONSerialization.data(
            withJSONObject: [
                "type": "object",
                "properties": [
                    "query": [
                        "type": "string",
                        "description": "A concise web search query.",
                    ],
                ],
                "required": ["query"],
            ]
        )
        let artifactToolSchema = try JSONSerialization.data(withJSONObject: [
            "type": "object",
            "properties": [
                "filename": ["type": "string", "description": "A filename, not a path, such as summary.md."],
                "content": ["type": "string", "description": "The complete UTF-8 text to save."],
            ],
            "required": ["filename", "content"],
        ])
        return [
            eventData([
                "sessionStart": [
                    "inferenceConfiguration": [
                        "maxTokens": 10_000,
                        "topP": 0.95,
                        "temperature": 0.9,
                    ],
                    "turnDetectionConfiguration": [
                        "endpointingSensitivity": "HIGH",
                    ],
                ],
            ]),
            eventData([
                "promptStart": [
                    "promptName": promptName,
                    "textOutputConfiguration": [
                        "mediaType": "text/plain",
                    ],
                    "audioOutputConfiguration": [
                        "mediaType": "audio/lpcm",
                        "sampleRateHertz": 24_000,
                        "sampleSizeBits": 16,
                        "channelCount": 1,
                        "voiceId": "tiffany",
                        "encoding": "base64",
                        "audioType": "SPEECH",
                    ],
                    "toolUseOutputConfiguration": [
                        "mediaType": "application/json",
                    ],
                    "toolConfiguration": [
                        "tools": [
                            [
                                "toolSpec": [
                                    "name": FeedbackMachine.toolName,
                                    "description":
                                        FeedbackMachine.toolDescription,
                                    "inputSchema": [
                                        "json": String(
                                            decoding: toolSchema,
                                            as: UTF8.self
                                        ),
                                    ],
                                ],
                            ],
                            [
                                "toolSpec": [
                                    "name": SearchMachine.toolName,
                                    "description":
                                        SearchMachine.toolDescription,
                                    "inputSchema": [
                                        "json": String(
                                            decoding: searchToolSchema,
                                            as: UTF8.self
                                        ),
                                    ],
                                ],
                            ],
                            [
                                "toolSpec": [
                                    "name": ConversationStorageMachine.artifactToolName,
                                    "description": ConversationStorageMachine.artifactToolDescription,
                                    "inputSchema": ["json": String(decoding: artifactToolSchema, as: UTF8.self)],
                                ],
                            ],
                            [
                                "toolSpec": [
                                    "name": ConversationStorageMachine.updateArtifactToolName,
                                    "description": ConversationStorageMachine.updateArtifactToolDescription,
                                    "inputSchema": ["json": String(decoding: artifactToolSchema, as: UTF8.self)],
                                ],
                            ],
                        ],
                        "toolChoice": [
                            "auto": [:],
                        ],
                    ],
                ],
            ]),
            eventData([
                "contentStart": [
                    "promptName": promptName,
                    "contentName": systemContentName,
                    "type": "TEXT",
                    "interactive": false,
                    "role": "SYSTEM",
                    "textInputConfiguration": [
                        "mediaType": "text/plain",
                    ],
                ],
            ]),
            eventData([
                "textInput": [
                    "promptName": promptName,
                    "contentName": systemContentName,
                    "content": systemPrompt,
                ],
            ]),
            eventData([
                "contentEnd": [
                    "promptName": promptName,
                    "contentName": systemContentName,
                ],
            ]),
            eventData([
                "contentStart": [
                    "promptName": promptName,
                    "contentName": audioContentName,
                    "type": "AUDIO",
                    "interactive": true,
                    "role": "USER",
                    "audioInputConfiguration": [
                        "mediaType": "audio/lpcm",
                        "sampleRateHertz": 16_000,
                        "sampleSizeBits": 16,
                        "channelCount": 1,
                        "audioType": "SPEECH",
                        "encoding": "base64",
                    ],
                ],
            ]),
        ]
    }

    private static func eventData(_ event: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["event": event]))
            ?? Data()
    }
}
#endif

extension Machine.Actors {
    public static func live(
        conversationStore: ConversationStore = ManagedConversationStore.shared
    ) -> LiveConversationMachine.Actors {
        let transitionTransport = TransitionTransportMachine()
        #if canImport(WebRTC) && (os(iOS) || os(macOS))
        let prepareWebRTC: @Sendable () async throws
            -> Machine.PreparedWebRTCConnection = {
                let delegate = Machine.WebRTCDelegate()
                let factory = RTCPeerConnectionFactory()
                let configuration = RTCConfiguration()
                configuration.sdpSemantics = .unifiedPlan
                configuration.continualGatheringPolicy = .gatherOnce
                configuration.iceServers = [
                    RTCIceServer(
                        urlStrings: ["stun:stun.l.google.com:19302"]
                    ),
                ]
                let constraints = RTCMediaConstraints(
                    mandatoryConstraints: nil,
                    optionalConstraints: nil
                )
                guard let peerConnection = factory.peerConnection(
                    with: configuration,
                    constraints: constraints,
                    delegate: delegate
                ) else {
                    throw LiveTransportError(
                        failure: .init(
                            code: "webrtc_unavailable",
                            message: "WebRTC could not create a peer connection.",
                            retryable: false
                        )
                    )
                }
                delegate.start()

                let audioSource = factory.audioSource(with: constraints)
                let audioTrack = factory.audioTrack(
                    with: audioSource,
                    trackId: "agentp-audio"
                )
                peerConnection.add(
                    audioTrack,
                    streamIds: ["agentp-stream"]
                )
                let channelConfiguration = RTCDataChannelConfiguration()
                channelConfiguration.isOrdered = true
                let dataChannel = peerConnection.dataChannel(
                    forLabel: "oai-events",
                    configuration: channelConfiguration
                )
                dataChannel?.delegate = delegate

                #if os(iOS)
                try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<Void, Error>) in
                    DispatchQueue.global(qos: .userInitiated).async {
                        let audioSession = RTCAudioSession.sharedInstance()
                        audioSession.lockForConfiguration()
                        defer {
                            audioSession.unlockForConfiguration()
                        }
                        do {
                            try audioSession.setCategory(
                                .playAndRecord,
                                mode: .voiceChat,
                                options: [
                                    .allowBluetoothHFP,
                                    .defaultToSpeaker,
                                ]
                            )
                            continuation.resume()
                        } catch {
                            continuation.resume(
                                throwing: LiveTransportError(
                                    failure: .init(
                                        code: "audio_session_failed",
                                        message: error.localizedDescription,
                                        retryable: false
                                    )
                                )
                            )
                        }
                    }
                }
                #endif

                let offerSDP = try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<String, Error>) in
                    peerConnection.offer(for: constraints) {
                        description,
                        error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else if let description {
                            continuation.resume(
                                returning: description.sdp
                            )
                        } else {
                            continuation.resume(
                                throwing: LiveTransportError(
                                    failure: .init(
                                        code: "webrtc_offer_failed",
                                        message: "WebRTC did not create an SDP offer.",
                                        retryable: true
                                    )
                                )
                            )
                        }
                    }
                }
                let offer = RTCSessionDescription(
                    type: .offer,
                    sdp: offerSDP
                )
                try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<Void, Error>) in
                    peerConnection.setLocalDescription(offer) { error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else {
                            continuation.resume()
                        }
                    }
                }
                let sdp = try await delegate.waitForOffer()
                let resource = WebRTCResourceHandle(
                    peerConnectionFactory: factory,
                    peerConnection: peerConnection,
                    dataChannel: dataChannel,
                    delegate: delegate
                )
                let close: @Sendable () -> Void = { [resource] in
                    resource.peerConnection.close()
                    resource.dataChannel?.close()
                    resource.delegate.finish()
                }
                let connect: @Sendable (
                    String
                ) async throws -> Void = { [resource] answer in
                    let description = RTCSessionDescription(
                        type: .answer,
                        sdp: answer
                    )
                    try await withCheckedThrowingContinuation {
                        (continuation: CheckedContinuation<Void, Error>) in
                        resource.peerConnection.setRemoteDescription(
                            description
                        ) { error in
                            if let error {
                                continuation.resume(throwing: error)
                            } else {
                                continuation.resume()
                            }
                        }
                    }
                }
                return Machine.PreparedWebRTCConnection(
                    sdpOffer: sdp,
                    webRTCResource: resource,
                    close: close,
                    connect: connect
                )
            }
        #else
        let prepareWebRTC: @Sendable () async throws -> Void = {
            throw LiveTransportError(
                failure: .init(
                    code: "webrtc_unavailable",
                    message: "The WebRTC transport is not available on this platform.",
                    retryable: false
                )
            )
        }
        #endif
        return Machine.Actors(
            makeAudioResource: {
                Machine.AudioEngineResource()
            },
            requestMicrophonePermission: { audio in
                try await audio.requestPermission()
            },
            prepareConnection: {
                Machine.PreparedConnection(
                    sdpOffer: nil,
                    close: {},
                    connect: { _ in }
                )
            },
            createSession: { userID, request, prepared in
                var result = try await transitionTransport.perform(
                    .liveSessionRequested(
                        request,
                        sdpOffer: prepared.sdpOffer
                    ),
                    userID: userID
                )
                #if canImport(WebRTC) && (os(iOS) || os(macOS))
                if case let .liveSessionFailed(failure) = result,
                   failure.code == "missing_sdp_offer"
                {
                    let webRTC = try await prepareWebRTC()
                    prepared.update(with: webRTC)
                    result = try await transitionTransport.perform(
                        .liveSessionRequested(
                            request,
                            sdpOffer: webRTC.sdpOffer
                        ),
                        userID: userID
                    )
                }
                #endif
                switch result {
                case let .liveSessionCreated(createdSession):
                    var session = createdSession
                    session.excludedProviders = request.excludedProviders
                    return session
                case let .liveSessionFailed(failure):
                    throw LiveTransportError(failure: failure)
                default:
                    throw AgentPleaseAPIError(
                        statusCode: 200,
                        body: String(describing: result),
                        message: "Unexpected live session response."
                    )
                }
            },
            connect: { session, prepared in
                switch session.transport {
                case let .relayWebSocket(url):
                    prepared?.close()
                    let resource = try await RelayConnectionResource.connect(
                        url: url
                    )
                    return Machine.ConnectionResource(
                        nextFrame: { try await resource.nextFrame() },
                        sendAudio: { try await resource.sendAudio($0) },
                        sendText: { try await resource.sendText($0) },
                        sendToolResponse: {
                            try await resource.sendToolResponse($0)
                        },
                        sendVideo: { data, mimeType in
                            try await resource.sendVideo(
                                data,
                                mimeType: mimeType
                            )
                        },
                        interrupt: { try await resource.interrupt() },
                        end: { await resource.end() },
                        close: { resource.close() }
                    )
                case let .awsWebSocket(
                    region,
                    modelID,
                    credentials,
                    systemInstructions
                ):
                    prepared?.close()
                    #if canImport(AWSBedrockRuntime) && canImport(AWSSDKIdentity)
                    let resource = try await AWSConnectionResource(
                        modelID: modelID,
                        credentials: credentials,
                        region: region,
                        systemInstructions: systemInstructions
                    )
                    return Machine.ConnectionResource(
                        nextFrame: { try await resource.nextFrame() },
                        sendAudio: { await resource.sendAudio($0) },
                        sendText: { await resource.sendText($0) },
                        sendToolResponse: {
                            await resource.sendToolResponse($0)
                        },
                        interrupt: {},
                        end: { resource.end() },
                        close: { resource.close() }
                    )
                    #else
                    throw LiveTransportError(
                        failure: .init(
                            code: "aws_sdk_unavailable",
                            message: "The AWS SDK is not available on this platform.",
                            retryable: false
                        )
                    )
                    #endif
                case let .webRTC(sdpAnswer):
                    #if canImport(WebRTC) && (os(iOS) || os(macOS))
                    guard let prepared,
                          let resource = prepared.webRTCResource
                    else {
                        throw LiveTransportError(
                            failure: .init(
                                code: "webrtc_unavailable",
                                message: "The WebRTC transport is not available on this device.",
                                retryable: true
                            )
                        )
                    }
                    try await prepared.connect(sdpAnswer)
                    let sendData: @Sendable (Data) throws -> Void = {
                        [resource] data in
                        guard let dataChannel = resource.dataChannel,
                              dataChannel.readyState == .open
                        else {
                            throw LiveTransportError(
                                failure: .init(
                                    code: "webrtc_data_channel_closed",
                                    message: "The WebRTC data channel is not open.",
                                    retryable: true
                                )
                            )
                        }
                        let buffer = RTCDataBuffer(
                            data: data,
                            isBinary: false
                        )
                        guard dataChannel.sendData(buffer) else {
                            throw LiveTransportError(
                                failure: .init(
                                    code: "webrtc_send_failed",
                                    message: "WebRTC could not send the data-channel event.",
                                    retryable: true
                                )
                            )
                        }
                    }
                    return Machine.ConnectionResource(
                        nextFrame: { [resource] in
                            try await resource.delegate.nextFrame()
                        },
                        sendAudio: { _ in },
                        sendText: { text in
                            let createItem = try JSONSerialization.data(
                                withJSONObject: [
                                    "type": "conversation.item.create",
                                    "item": [
                                        "type": "message",
                                        "role": "user",
                                        "content": [
                                            [
                                                "type": "input_text",
                                                "text": text,
                                            ],
                                        ],
                                    ],
                                ]
                            )
                            let createResponse = try JSONSerialization.data(
                                withJSONObject: ["type": "response.create"]
                            )
                            try sendData(createItem)
                            try sendData(createResponse)
                        },
                        sendToolResponse: { response in
                            let output = try JSONSerialization.data(
                                withJSONObject: [
                                    "type": "conversation.item.create",
                                    "item": [
                                        "type": "function_call_output",
                                        "call_id": response.callId,
                                        "output": response.responseJSON,
                                    ],
                                ]
                            )
                            let createResponse = try JSONSerialization.data(
                                withJSONObject: ["type": "response.create"]
                            )
                            try sendData(output)
                            try sendData(createResponse)
                        },
                        interrupt: {
                            let cancel = try JSONSerialization.data(
                                withJSONObject: ["type": "response.cancel"]
                            )
                            try sendData(cancel)
                        },
                        end: { [resource] in
                            if let end = try? JSONSerialization.data(
                                withJSONObject: ["type": "session.end"]
                            ) {
                                try? sendData(end)
                            }
                            resource.peerConnection.close()
                            resource.dataChannel?.close()
                            resource.delegate.finish()
                        },
                        close: { [resource] in
                            resource.peerConnection.close()
                            resource.dataChannel?.close()
                            resource.delegate.finish()
                        }
                    )
                    #else
                    throw LiveTransportError(
                        failure: .init(
                            code: "webrtc_unavailable",
                            message: "The WebRTC transport is not available on this device.",
                            retryable: true
                        )
                    )
                    #endif
                }
            },
            nextFrame: { connection in
                try await connection.nextFrame()
            },
            startAudio: { session, audio in
                if case .webRTC = session.transport {
                    return AsyncStream { continuation in
                        continuation.finish()
                    }
                }
                return try await audio.start(
                    captureSampleRate:
                        session.provider == .amazonNovaSonic
                        ? 16_000
                        : 24_000
                )
            },
            sendAudio: { connection, audio in
                try? await connection.sendAudio(audio)
            },
            sendText: { connection, text in
                try? await connection.sendText(text)
            },
            sendToolResponse: { connection, response in
                try? await connection.sendToolResponse(response)
            },
            sendVideo: { connection, data, mimeType in
                try? await connection.sendVideo(data, mimeType)
            },
            playAudio: { audio, data in
                await audio.play(data)
            },
            flushAudio: { audio in
                await audio.flush()
            },
            stopAudio: { audio in
                await audio.stop()
            },
            interrupt: { connection in
                try? await connection.interrupt()
            },
            end: { connection, audio in
                await audio?.stop()
                await connection?.end()
            },
            closeConnection: { connection in
                await connection.close()
            },
            saveConversation: { conversation in
                try await conversationStore.save(conversation)
            }
        )
    }
}
public nonisolated struct SavedConversation: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let userID: String
    public let title: String
    public let provider: LiveConversationMachine.Provider
    public let createdAt: Date
    public let updatedAt: Date
    public let messages: [LiveConversationMachine.Transcript]

    public var messageCount: Int {
        messages.count
    }

    public var contextText: String {
        let text = messages.filter { $0.role != .tool }.suffix(20).compactMap { message -> String? in
            let speaker: String
            switch message.role {
            case .user:
                speaker = "You"
            case .assistant:
                speaker = "Agent P"
            case .system:
                speaker = "System"
            case .tool:
                return nil
            }
            return "\(speaker): \(message.text)"
        }
        .joined(separator: "\n")
        let context = """
            Continue from this earlier conversation. Do not acknowledge or repeat this context unless the user asks; wait for the user's next message.

            \(text)
            """
        return String(context.suffix(12_000))
    }

    public init(
        id: String,
        userID: String,
        provider: LiveConversationMachine.Provider,
        createdAt: Date,
        updatedAt: Date,
        messages: [LiveConversationMachine.Transcript]
    ) {
        self.id = id
        self.userID = userID
        let firstUserMessage = messages.first { $0.role == .user }
        let titleSource = firstUserMessage?.text
            ?? messages.first { $0.role != .tool }?.text
            ?? "Conversation"
        self.title = String(titleSource.prefix(60))
        self.provider = provider
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messages = messages
    }
}

public protocol ConversationStore: Actor {
    func list(userID: String) async throws -> [SavedConversation]
    func load(
        userID: String,
        conversationID: String
    ) async throws -> SavedConversation?
    func save(_ conversation: SavedConversation) async throws
    func delete(
        userID: String,
        conversationID: String
    ) async throws
    func deleteAll(userID: String) async throws
    func exportAll() async throws -> [SavedConversation]
    func replaceAll(_ conversations: [SavedConversation]) async throws
}

public actor ManagedConversationStore: ConversationStore {
    public static let shared = ManagedConversationStore()

    private let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let directory = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            )[0].appendingPathComponent(
                "AgentPlease",
                isDirectory: true
            )
            try? FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            self.fileURL = directory.appendingPathComponent(
                "conversations.json"
            )
        }
    }

    public func list(userID: String) throws -> [SavedConversation] {
        try read()
            .filter { $0.userID == userID }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    public func load(
        userID: String,
        conversationID: String
    ) throws -> SavedConversation? {
        try read().first {
            $0.userID == userID && $0.id == conversationID
        }
    }

    public func save(_ conversation: SavedConversation) throws {
        var conversations = try read()
        if let existing = conversations.first(where: {
            $0.userID == conversation.userID
                && $0.id == conversation.id
        }),
           existing.updatedAt > conversation.updatedAt {
            return
        }
        conversations.removeAll {
            $0.userID == conversation.userID
                && $0.id == conversation.id
        }
        conversations.append(conversation)
        try write(conversations)
    }

    public func delete(
        userID: String,
        conversationID: String
    ) throws {
        let conversations = try read().filter {
            !($0.userID == userID && $0.id == conversationID)
        }
        try write(conversations)
    }

    public func deleteAll(userID: String) throws {
        let conversations = try read().filter {
            $0.userID != userID
        }
        try write(conversations)
    }

    private func read() throws -> [SavedConversation] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(
            [SavedConversation].self,
            from: data
        )
    }

    private func write(_ conversations: [SavedConversation]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(conversations)
        try data.write(to: fileURL, options: .atomic)
    }

    public func exportAll() throws -> [SavedConversation] {
        try read()
    }

    public func replaceAll(
        _ conversations: [SavedConversation]
    ) throws {
        try write(conversations)
    }
}

public actor DirectoryConversationStore: ConversationStore {
    enum ArtifactError: LocalizedError {
        case permissionRequired
        case invalidFilename
        case unsafeDirectory
        case alreadyExists
        case missingArtifact
        case unsafeArtifact

        var errorDescription: String? {
            switch self {
            case .permissionRequired: "Reconnect the working folder to save this artifact."
            case .invalidFilename: "Provide a valid filename, not a path."
            case .unsafeDirectory: "The artifact directory is unsafe or unavailable."
            case .alreadyExists: "An artifact with that filename already exists."
            case .missingArtifact: "No artifact with that filename exists in this conversation."
            case .unsafeArtifact: "The artifact must be a regular file, not a link."
            }
        }
    }

    private let rootURL: URL
    private let requiresSecurityScope: Bool
    private let fileManager = FileManager.default

    public init(rootURL: URL) {
        self.rootURL = rootURL
        requiresSecurityScope = true
    }

    init(appOwnedDirectory: URL) {
        rootURL = appOwnedDirectory
        requiresSecurityScope = false
    }

    nonisolated static func isArtifactFilename(_ filename: String) -> Bool {
        !filename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            filename != "." && filename != ".." &&
            filename.utf8.count <= 255 &&
            !filename.contains("/") && !filename.contains("\\") &&
            filename.rangeOfCharacter(from: .controlCharacters) == nil
    }

    enum ArtifactOperation {
        case create
        case update
    }

    func saveArtifact(
        filename: String, content: String, conversation: SavedConversation, operation: ArtifactOperation = .create
    ) throws -> String {
        guard Self.isArtifactFilename(filename) else { throw ArtifactError.invalidFilename }
        try Task.checkCancellation()
        let accessing = requiresSecurityScope && rootURL.startAccessingSecurityScopedResource()
        guard !requiresSecurityScope || accessing else { throw ArtifactError.permissionRequired }
        defer { if accessing { rootURL.stopAccessingSecurityScopedResource() } }

        let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let rootDescriptor = open(rootURL.path, directoryFlags)
        guard rootDescriptor >= 0 else {
            if errno == EACCES || errno == EPERM || errno == ENOENT {
                throw ArtifactError.permissionRequired
            }
            throw ArtifactError.unsafeDirectory
        }
        defer { close(rootDescriptor) }
        var parentDescriptor = rootDescriptor
        var openedDescriptors: [Int32] = []
        defer { for descriptor in openedDescriptors.reversed() { close(descriptor) } }
        let directory: URL
        if operation == .create {
            directory = try write(conversation, onlyIfMissing: true)
        } else {
            directory = try conversationsDirectory(createIfMissing: false)
        }
        var relativeDirectory = ["AgentPlease", "conversations"]
        for component in relativeDirectory {
            let descriptor = openat(parentDescriptor, component, directoryFlags)
            guard descriptor >= 0 else {
                if operation == .update, errno == ENOENT { throw ArtifactError.missingArtifact }
                throw ArtifactError.unsafeDirectory
            }
            openedDescriptors.append(descriptor)
            parentDescriptor = descriptor
        }
        let candidates = switch operation {
        case .create: [directory.lastPathComponent]
        case .update: try fileManager.contentsOfDirectory(atPath: directory.path).filter { !$0.hasPrefix(".") }
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var matchedDirectory: (name: String, descriptor: Int32)?
        for candidate in candidates {
            let descriptor = openat(parentDescriptor, candidate, directoryFlags)
            guard descriptor >= 0 else { continue }
            let metadataDirectory = openat(descriptor, ".agent-please", directoryFlags)
            guard metadataDirectory >= 0 else { close(descriptor); continue }
            let metadataDescriptor = openat(metadataDirectory, "metadata.json", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            close(metadataDirectory)
            guard metadataDescriptor >= 0 else { close(descriptor); continue }
            let metadataFile = FileHandle(fileDescriptor: metadataDescriptor, closeOnDealloc: true)
            var metadataStatus = stat()
            guard fstat(metadataDescriptor, &metadataStatus) == 0,
                  metadataStatus.st_mode & S_IFMT == S_IFREG,
                  let data = try? metadataFile.read(upToCount: 65_536),
                  let metadata = try? decoder.decode(StoredConversationMetadata.self, from: data),
                  metadata.id == conversation.id, metadata.userID == conversation.userID else {
                close(descriptor)
                continue
            }
            matchedDirectory = (candidate, descriptor)
            break
        }
        guard let matchedDirectory else {
            throw operation == .update ? ArtifactError.missingArtifact : ArtifactError.unsafeDirectory
        }
        openedDescriptors.append(matchedDirectory.descriptor)
        relativeDirectory += [matchedDirectory.name, "artifacts"]
        if operation == .create,
           mkdirat(matchedDirectory.descriptor, "artifacts", 0o755) != 0, errno != EEXIST {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        parentDescriptor = openat(matchedDirectory.descriptor, "artifacts", directoryFlags)
        guard parentDescriptor >= 0 else {
            if operation == .update, errno == ENOENT { throw ArtifactError.missingArtifact }
            throw ArtifactError.unsafeDirectory
        }
        openedDescriptors.append(parentDescriptor)

        try Task.checkCancellation()
        let fileFlags = O_WRONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        let fileDescriptor = switch operation {
        case .create: openat(parentDescriptor, filename, fileFlags | O_CREAT | O_EXCL, 0o644)
        case .update: openat(parentDescriptor, filename, fileFlags)
        }
        guard fileDescriptor >= 0 else {
            if errno == EEXIST { throw ArtifactError.alreadyExists }
            if operation == .update {
                if errno == ENOENT { throw ArtifactError.missingArtifact }
                if errno == ELOOP || errno == EISDIR { throw ArtifactError.unsafeArtifact }
            }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let file = FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: true)
        if operation == .update {
            var fileStatus = stat()
            guard fstat(fileDescriptor, &fileStatus) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard fileStatus.st_mode & S_IFMT == S_IFREG, fileStatus.st_nlink == 1 else {
                throw ArtifactError.unsafeArtifact
            }
        }
        do {
            let replacement = Data(content.utf8)
            try file.write(contentsOf: replacement)
            if operation == .update { try file.truncate(atOffset: UInt64(replacement.count)) }
            try file.close()
        } catch {
            if operation == .create { unlinkat(parentDescriptor, filename, 0) }
            throw error
        }
        return (relativeDirectory + [filename]).joined(separator: "/")
    }

    public func list(userID: String) throws -> [SavedConversation] {
        try exportAll()
            .filter { $0.userID == userID }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    public func load(
        userID: String,
        conversationID: String
    ) throws -> SavedConversation? {
        try exportAll().first {
            $0.userID == userID && $0.id == conversationID
        }
    }

    public func save(_ conversation: SavedConversation) throws {
        var conversations = try exportAll()
        if let existing = conversations.first(where: {
            $0.userID == conversation.userID
                && $0.id == conversation.id
        }),
           existing.updatedAt > conversation.updatedAt {
            return
        }
        conversations.removeAll {
            $0.userID == conversation.userID
                && $0.id == conversation.id
        }
        conversations.append(conversation)
        try replaceAll(conversations)
    }

    public func delete(
        userID: String,
        conversationID: String
    ) throws {
        try replaceAll(
            exportAll().filter {
                !($0.userID == userID && $0.id == conversationID)
            }
        )
    }

    public func deleteAll(userID: String) throws {
        try replaceAll(
            exportAll().filter { $0.userID != userID }
        )
    }

    public func exportAll() throws -> [SavedConversation] {
        let accessing = requiresSecurityScope && rootURL.startAccessingSecurityScopedResource()
        guard !requiresSecurityScope || accessing else {
            throw CocoaError(.fileReadNoPermission)
        }
        defer { if accessing { rootURL.stopAccessingSecurityScopedResource() } }
        let conversationsURL = try conversationsDirectory()
        let contents = try fileManager.contentsOfDirectory(
            at: conversationsURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        var conversations: [SavedConversation] = []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for directory in contents {
            let metadataURL = directory
                .appendingPathComponent(".agent-please")
                .appendingPathComponent("metadata.json")
            guard fileManager.fileExists(atPath: metadataURL.path) else {
                continue
            }
            let metadata = try decoder.decode(
                StoredConversationMetadata.self,
                from: Data(contentsOf: metadataURL)
            )
            let messagesURL = directory
                .appendingPathComponent(".agent-please")
                .appendingPathComponent("conversation.jsonl")
            let log = try String(contentsOf: messagesURL, encoding: .utf8)
            var messages: [LiveConversationMachine.Transcript] = []
            for line in log.split(separator: "\n") {
                let message = try decoder.decode(
                    StoredConversationMessage.self,
                    from: Data(line.utf8)
                )
                messages.append(
                    LiveConversationMachine.Transcript(
                        id: UUID(uuidString: message.id) ?? UUID(),
                        role: LiveConversationMachine.TranscriptRole(rawValue: message.role) ?? .assistant,
                        text: message.text,
                        timestamp: message.timestamp
                    )
                )
            }
            conversations.append(
                SavedConversation(
                    id: metadata.id,
                    userID: metadata.userID,
                    provider: metadata.provider,
                    createdAt: metadata.createdAt,
                    updatedAt: metadata.updatedAt,
                    messages: messages
                )
            )
        }
        return conversations
    }

    public func replaceAll(
        _ conversations: [SavedConversation]
    ) throws {
        let accessing = requiresSecurityScope && rootURL.startAccessingSecurityScopedResource()
        guard !requiresSecurityScope || accessing else {
            throw CocoaError(.fileWriteNoPermission)
        }
        defer { if accessing { rootURL.stopAccessingSecurityScopedResource() } }
        let conversationsURL = try conversationsDirectory()
        let existing = try fileManager.contentsOfDirectory(
            at: conversationsURL,
            includingPropertiesForKeys: nil
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for url in existing {
            let metadataURL = url.appendingPathComponent(".agent-please/metadata.json")
            guard fileManager.fileExists(atPath: metadataURL.path) else { continue }
            let stored = try decoder.decode(
                StoredConversationMetadata.self,
                from: Data(contentsOf: metadataURL)
            )
            if !conversations.contains(where: { $0.id == stored.id && $0.userID == stored.userID }) {
                try fileManager.removeItem(at: url)
            }
        }
        for conversation in conversations {
            _ = try write(conversation)
        }
    }

    private func conversationsDirectory(createIfMissing: Bool = true) throws -> URL {
        var directory = rootURL
        for component in ["AgentPlease", "conversations"] {
            directory.appendPathComponent(component, isDirectory: true)
            if !fileManager.fileExists(atPath: directory.path) {
                guard createIfMissing else { throw ArtifactError.missingArtifact }
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
            }
            let values = try directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard values.isSymbolicLink == false, values.isDirectory == true else {
                throw ArtifactError.unsafeDirectory
            }
        }
        return directory
    }

    private func write(_ conversation: SavedConversation, onlyIfMissing: Bool = false) throws -> URL {
        let baseName = Self.folderName(for: conversation)
        let conversationsURL = try conversationsDirectory()
        var directory = conversationsURL.appendingPathComponent(
            baseName,
            isDirectory: true
        )
        var suffix = 2
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for existing in try fileManager.contentsOfDirectory(
            at: conversationsURL, includingPropertiesForKeys: nil
        ) {
            let metadataDirectory = existing.appendingPathComponent(".agent-please", isDirectory: true)
            let metadataURL = metadataDirectory.appendingPathComponent("metadata.json")
            guard fileManager.fileExists(atPath: metadataURL.path) else { continue }
            guard try [existing, metadataDirectory, metadataURL].allSatisfy({
                try $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false
            }) else { continue }
            let metadata = try decoder.decode(StoredConversationMetadata.self, from: Data(contentsOf: metadataURL))
            if metadata.id == conversation.id && metadata.userID == conversation.userID {
                if onlyIfMissing { return existing }
                directory = existing
                break
            }
        }
        while fileManager.fileExists(atPath: directory.path) {
            let metadataURL = directory
                .appendingPathComponent(".agent-please")
                .appendingPathComponent("metadata.json")
            if let data = try? Data(contentsOf: metadataURL),
               let metadata = try? decoder.decode(
                StoredConversationMetadata.self,
                from: data
               ),
               metadata.id == conversation.id,
               metadata.userID == conversation.userID {
                let values = try directory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
                guard values.isSymbolicLink == false, values.isDirectory == true else {
                    throw ArtifactError.unsafeDirectory
                }
                if onlyIfMissing { return directory }
                break
            }
            directory = conversationsURL.appendingPathComponent(
                "\(baseName)-\(suffix)",
                isDirectory: true
            )
            suffix += 1
        }
        let metadataDirectory = directory.appendingPathComponent(
            ".agent-please",
            isDirectory: true
        )
        if fileManager.fileExists(atPath: metadataDirectory.path) {
            let values = try metadataDirectory.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard values.isSymbolicLink == false, values.isDirectory == true else {
                throw ArtifactError.unsafeDirectory
            }
        }
        try fileManager.createDirectory(
            at: metadataDirectory,
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let metadata = StoredConversationMetadata(
            schemaVersion: 1,
            id: conversation.id,
            userID: conversation.userID,
            title: conversation.title,
            provider: conversation.provider,
            createdAt: conversation.createdAt,
            updatedAt: conversation.updatedAt,
            messageCount: conversation.messages.count
        )
        try encoder.encode(metadata).write(
            to: metadataDirectory.appendingPathComponent("metadata.json"),
            options: .atomic
        )
        let log = try conversation.messages.map { message in
            let messageEncoder = JSONEncoder()
            messageEncoder.dateEncodingStrategy = .iso8601
            let data = try messageEncoder.encode(
                StoredConversationMessage(
                    id: message.id.uuidString,
                    role: message.role.rawValue,
                    text: message.text,
                    timestamp: message.timestamp
                )
            )
            return String(decoding: data, as: UTF8.self)
        }.joined(separator: "\n")
        try (log.isEmpty ? "" : log + "\n").write(
            to: metadataDirectory.appendingPathComponent(
                "conversation.jsonl"
            ),
            atomically: true,
            encoding: .utf8
        )
        return directory
    }

    private static func folderName(
        for conversation: SavedConversation
    ) -> String {
        let date = conversation.createdAt
        let components = Calendar(identifier: .gregorian).dateComponents(
            in: TimeZone(secondsFromGMT: 0)!,
            from: date
        )
        let timestamp = String(
            format: "%04d%02d%02d%02d%02d%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0,
            components.hour ?? 0,
            components.minute ?? 0,
            components.second ?? 0
        )
        let slug = conversation.title
            .folding(
                options: [.diacriticInsensitive, .caseInsensitive],
                locale: .current
            )
            .lowercased()
            .replacingOccurrences(
                of: "[^a-z0-9]+",
                with: "-",
                options: .regularExpression
            )
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let safeSlug = String(slug.prefix(60))
        return "\(timestamp)-\(safeSlug.isEmpty ? "conversation" : safeSlug)"
    }
}

private nonisolated struct StoredConversationMetadata: Codable {
    let schemaVersion: Int
    let id: String
    let userID: String
    let title: String
    let provider: LiveConversationMachine.Provider
    let createdAt: Date
    let updatedAt: Date
    let messageCount: Int
}

private nonisolated struct StoredConversationMessage: Codable {
    let id: String
    let role: String
    let text: String
    let timestamp: Date
}

@MainActor
@Observable
public final class ConversationHistoryMachine {
    public nonisolated enum State: Equatable, Sendable {
        case loading
        case ready([SavedConversation])
        case failed(String)
    }

    public nonisolated enum Event: Sendable {
        case appeared
        case conversationsLoaded([SavedConversation])
        case loadFailed(String)
        case deleteRequested(String)
        case deleteSucceeded(String)
        case deleteFailed(String)
    }

    public nonisolated enum Effect: Equatable, Sendable {
        case load
        case delete(String)
    }

    public nonisolated struct Actors: Sendable {
        public var list: @Sendable () async throws -> [SavedConversation]
        public var delete: @Sendable (
            _ conversationID: String
        ) async throws -> Void

        public init(
            list: @escaping @Sendable () async throws -> [SavedConversation],
            delete: @escaping @Sendable (
                _ conversationID: String
            ) async throws -> Void
        ) {
            self.list = list
            self.delete = delete
        }
    }

    public let userID: String
    public private(set) var state: State = .loading

    private let actors: Actors
    private var loadTask: Task<Void, Never>?
    private var deleteTask: Task<Void, Never>?

    public init(
        userID: String,
        state: State = .loading,
        actors: Actors? = nil
    ) {
        self.userID = userID
        self.state = state
        self.actors = actors ?? .live(userID: userID)
    }

    public func send(_ event: Event) {
        let transition = Self.transition(from: state, on: event)
        state = transition.state
        if let effect = transition.effect {
            run(effect)
        }
    }

    public static func transition(
        from state: State,
        on event: Event
    ) -> (state: State, effect: Effect?) {
        switch (state, event) {
        case (.loading, .appeared),
             (.ready, .appeared),
             (.failed, .appeared):
            (.loading, .load)
        case let (_, .conversationsLoaded(conversations)):
            (.ready(conversations), nil)
        case let (_, .loadFailed(message)):
            (.failed(message), nil)
        case let (.ready(conversations), .deleteRequested(conversationID)):
            (.ready(conversations), .delete(conversationID))
        case let (.ready(conversations), .deleteSucceeded(conversationID)):
            (
                .ready(
                    conversations.filter {
                        $0.id != conversationID
                    }
                ),
                nil
            )
        case let (_, .deleteFailed(message)):
            (.failed(message), nil)
        default:
            (state, nil)
        }
    }

    private func run(_ effect: Effect) {
        switch effect {
        case .load:
            loadTask?.cancel()
            loadTask = Task { [weak self, actors] in
                do {
                    let conversations = try await actors.list()
                    guard !Task.isCancelled else { return }
                    self?.send(
                        .conversationsLoaded(conversations)
                    )
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.send(
                        .loadFailed(error.localizedDescription)
                    )
                }
            }
        case let .delete(conversationID):
            deleteTask?.cancel()
            deleteTask = Task { [weak self, actors] in
                do {
                    try await actors.delete(conversationID)
                    self?.send(
                        .deleteSucceeded(conversationID)
                    )
                } catch {
                    self?.send(
                        .deleteFailed(error.localizedDescription)
                    )
                }
            }
        }
    }
}

extension ConversationHistoryMachine.Actors {
    @MainActor
    public static func live(
        userID: String,
        store: ConversationStore = ManagedConversationStore.shared
    ) -> ConversationHistoryMachine.Actors {
        ConversationHistoryMachine.Actors(
            list: {
                try await store.list(userID: userID)
            },
            delete: { conversationID in
                try await store.delete(
                    userID: userID,
                    conversationID: conversationID
                )
            }
        )
    }
}

@MainActor
@Observable
public final class LiveConversationCoordinator {
    public enum State {
        case idle
        case ongoing(LiveConversationMachine)
        case ended(LiveConversationMachine)
    }

    public enum Event {
        case openRequested(userID: String)
        case continuationRequested(
            userID: String,
            conversation: SavedConversation
        )
        case machineStateChanged(
            machine: LiveConversationMachine,
            state: LiveConversationMachine.State
        )
        case dismissed
        case sessionEnded
    }

    public enum Destination {
        case conversation(userID: String)
        case continuation(userID: String, context: String)
    }

    public struct Presentation {
        public let machine: LiveConversationMachine
        public let destination: Destination
    }

    public enum Effect {
        case end(LiveConversationMachine)
        case observe(LiveConversationMachine)
    }

    public struct Transition {
        public let state: State
        public let effects: [Effect]
        public let presentation: Presentation?
    }

    public private(set) var state: State = .idle

    private let makeMachine: (String, SavedConversation?) -> LiveConversationMachine

    public init(
        makeMachine: @escaping (String, SavedConversation?) -> LiveConversationMachine =
            { userID, conversation in
                LiveConversationMachine(
                    userID: userID,
                    savedConversation: conversation
                )
            }
    ) {
        self.makeMachine = makeMachine
    }

    public var activeMachine: LiveConversationMachine? {
        switch state {
        case .idle:
            nil
        case let .ongoing(machine), let .ended(machine):
            machine
        }
    }

    public var ongoingConversationID: String? {
        guard case let .ongoing(machine) = state else {
            return nil
        }
        return machine.currentConversationID
    }

    @discardableResult
    public func send(_ event: Event) -> Presentation? {
        let transition = transition(from: state, on: event)
        switch (state, transition.state) {
        case (.idle, .idle):
            break
        case let (.ongoing(current), .ongoing(next)) where current === next:
            break
        case let (.ended(current), .ended(next)) where current === next:
            break
        default:
            state = transition.state
        }
        for effect in transition.effects {
            switch effect {
            case let .end(machine):
                machine.send(.endRequested)
            case let .observe(machine):
                observe(machine)
            }
        }
        return transition.presentation
    }

    private func transition(
        from state: State,
        on event: Event
    ) -> Transition {
        switch (state, event) {
        case let (.idle, .openRequested(userID)):
            let machine = makeMachine(userID, nil)
            return Transition(
                state: .ongoing(machine),
                effects: [.observe(machine)],
                presentation: Presentation(
                    machine: machine,
                    destination: .conversation(userID: userID)
                )
            )

        case let (.ongoing(machine), .openRequested(userID)):
            return Transition(
                state: .ongoing(machine),
                effects: [],
                presentation: Presentation(
                    machine: machine,
                    destination: .conversation(userID: userID)
                )
            )

        case let (.ended, .openRequested(userID)):
            let machine = makeMachine(userID, nil)
            return Transition(
                state: .ongoing(machine),
                effects: [.observe(machine)],
                presentation: Presentation(
                    machine: machine,
                    destination: .conversation(userID: userID)
                )
            )

        case let (.idle, .continuationRequested(
            userID,
            conversation
        )):
            let machine = makeMachine(userID, conversation)
            return Transition(
                state: .ongoing(machine),
                effects: [.observe(machine)],
                presentation: Presentation(
                    machine: machine,
                    destination: .continuation(
                        userID: userID,
                        context: conversation.contextText
                    )
                )
            )

        case let (.ongoing(machine), .continuationRequested(
            userID,
            conversation
        )):
            guard machine.currentConversationID != conversation.id else {
                return Transition(
                    state: .ongoing(machine),
                    effects: [],
                    presentation: Presentation(
                        machine: machine,
                        destination: .conversation(userID: userID)
                    )
                )
            }
            let replacement = makeMachine(userID, conversation)
            return Transition(
                state: .ongoing(replacement),
                effects: [.end(machine), .observe(replacement)],
                presentation: Presentation(
                    machine: replacement,
                    destination: .continuation(
                        userID: userID,
                        context: conversation.contextText
                    )
                )
            )

        case let (.ended, .continuationRequested(
            userID,
            conversation
        )):
            let machine = makeMachine(userID, conversation)
            return Transition(
                state: .ongoing(machine),
                effects: [.observe(machine)],
                presentation: Presentation(
                    machine: machine,
                    destination: .continuation(
                        userID: userID,
                        context: conversation.contextText
                    )
                )
            )

        case let (.ongoing(machine), .machineStateChanged(
            changedMachine,
            childState
        )) where changedMachine === machine:
            return Transition(
                state: coordinatorState(
                    for: childState,
                    machine: machine
                ),
                effects: [],
                presentation: nil
            )

        case let (.ended(machine), .machineStateChanged(
            changedMachine,
            childState
        )) where changedMachine === machine:
            return Transition(
                state: coordinatorState(
                    for: childState,
                    machine: machine
                ),
                effects: [],
                presentation: nil
            )

        case (.ended, .dismissed):
            return Transition(
                state: .idle,
                effects: [],
                presentation: nil
            )

        case (.idle, .sessionEnded),
             (.ongoing, .sessionEnded),
             (.ended, .sessionEnded):
            let machine: LiveConversationMachine?
            switch state {
            case .idle:
                machine = nil
            case let .ongoing(activeMachine),
                 let .ended(activeMachine):
                machine = activeMachine
            }
            return Transition(
                state: .idle,
                effects: machine.map { [.end($0)] } ?? [],
                presentation: nil
            )

        default:
            return Transition(
                state: state,
                effects: [],
                presentation: nil
            )
        }
    }

    private func coordinatorState(
        for childState: LiveConversationMachine.State,
        machine: LiveConversationMachine
    ) -> State {
        switch childState {
        case .idle,
             .requestingPermission,
             .creatingSession,
             .connecting,
             .listening,
             .thinking,
             .speaking,
             .reconnecting:
            .ongoing(machine)
        case .failed, .ended:
            .ended(machine)
        }
    }

    private func observe(_ machine: LiveConversationMachine) {
        withObservationTracking {
            _ = machine.state
        } onChange: { [weak self, weak machine] in
            guard let machine else {
                return
            }
            Task { @MainActor [weak self, weak machine] in
                guard let self, let machine else {
                    return
                }
                self.send(
                    .machineStateChanged(
                        machine: machine,
                        state: machine.state
                    )
                )
                self.observe(machine)
            }
        }
    }
}

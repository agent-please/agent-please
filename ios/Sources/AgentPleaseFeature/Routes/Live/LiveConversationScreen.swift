import Foundation
import SwiftUI
#if os(iOS)
import AVFoundation
import UIKit
#endif

public struct LiveConversationScreen: View {
    private let machine: LiveConversationMachine
    private let startOnAppear: Bool
    private let initialContext: String?
    private let onDismiss: @MainActor () -> Void
    private let providedFolderSharing: FolderSharingController?

    @State private var draft = ""
    @State private var screenCaptureMachine = ScreenCaptureMachine()
    @State private var cameraMachine = CameraCaptureMachine()
    @State private var feedbackMachine: FeedbackMachine
    @State private var searchMachine = SearchMachine()
    @State private var folderSharing: FolderSharingController
    @State private var showsFolderPicker = false
    @Environment(\.scenePhase) private var scenePhase

    public init(
        machine: LiveConversationMachine,
        startOnAppear: Bool = false,
        initialContext: String? = nil,
        folderSharing: FolderSharingController? = nil,
        onDismiss: @escaping @MainActor () -> Void = {}
    ) {
        self.machine = machine
        self.startOnAppear = startOnAppear
        self.initialContext = initialContext
        self.providedFolderSharing = folderSharing
        self.onDismiss = onDismiss
        let feedbackMachine = FeedbackMachine(
            userID: machine.userID
        ) { [machine] call, resolution in
            let payload: [String: Any]
            switch resolution {
            case let .submitted(
                issueUrl,
                issueNumber,
                kind,
                supportId
            ):
                payload = [
                    "status": "submitted",
                    "issueUrl": issueUrl,
                    "issueNumber": issueNumber,
                    "kind": kind.rawValue,
                    "supportId": supportId,
                ]
            case .cancelled:
                payload = ["status": "cancelled"]
            case let .failed(message):
                payload = [
                    "status": "failed",
                    "error": message,
                ]
            }
            let responseData =
                (try? JSONSerialization.data(
                    withJSONObject: payload
                )) ?? Data("{}".utf8)
            let responseJSON =
                String(data: responseData, encoding: .utf8) ?? "{}"
            machine.send(
                .toolResponseSubmitted(
                    LiveConversationMachine.ToolResponse(
                        name: call.name,
                        callId: call.callId,
                        contentId: call.contentId,
                        responseJSON: responseJSON
                    )
                )
            )
        }
        _feedbackMachine = State(
            initialValue: feedbackMachine
        )
        let folderSharing = folderSharing ?? FolderSharingController {
            [machine] response in
            Task { @MainActor in
                machine.send(.toolResponseSubmitted(response))
            }
        }
        _folderSharing = State(initialValue: folderSharing)
    }

    public var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                AgentPFace(
                    isSpeaking: isSpeaking,
                    size: 56
                )
                Text(statusText)
                    .font(.headline)
                    .foregroundStyle(BrandTheme.primaryText)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }

            if let initialContext,
               !initialContext.trimmingCharacters(
                   in: .whitespacesAndNewlines
               ).isEmpty {
                Text(
                    "Continuing from your earlier conversation. "
                    + "Agent P can use the recent transcript as context."
                )
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(BrandTheme.secondaryText)
            }

            searchStatusSection
            if let message = folderSharing.errorMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(BrandTheme.errorText)
            }
            statusSection
            visualPreviewSection
            VStack(spacing: 0) {
                transcriptSection
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("live-transcript")
            controls
        }
        .frame(maxWidth: 560)
        .padding(12)
        .frame(
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: .top
        )
        .background { BrandTheme.pageBackground.ignoresSafeArea() }
        .navigationTitle("Live conversation")
        #if os(iOS)
        .toolbar(.hidden, for: .tabBar)
        #endif
        .onAppear {
            let feedback = feedbackMachine
            let search = searchMachine
            search.onToolResponse = { response in
                machine.send(.toolResponseSubmitted(response))
            }
            machine.onToolCall = { call in
                switch call.name {
                case FeedbackMachine.toolName:
                    let arguments = call.arguments
                    let kind =
                        FeedbackKind(
                            rawValue:
                                arguments["kind"] as? String ?? ""
                        ) ?? .feedback
                    let title = arguments["title"] as? String ?? ""
                    let description =
                        arguments["description"] as? String ?? ""
                    feedback.send(
                        .opened(
                            kind: kind,
                            title: title,
                            description: description,
                            toolCall: FeedbackMachine.ToolCall(
                                name: call.name,
                                callId: call.callId,
                                contentId: call.contentId,
                                kind: kind,
                                title: title,
                                description: description
                            )
                        )
                    )
                case SearchMachine.toolName:
                    search.send(.requested(call))
                case "list_files", "read_file", "write_file",
                     "create_directory", "delete_path":
                    folderSharing.send(
                        .toolCallReceived(
                            FolderSharingMachine.ToolCall(
                                name: call.name,
                                callId: call.callId,
                                contentId: call.contentId,
                                shareId:
                                    call.arguments["shareId"] as? String
                                    ?? "",
                                path:
                                    call.arguments["path"] as? String,
                                content:
                                    call.arguments["content"] as? String
                            )
                        )
                    )
                default:
                    let payload: [String: Any] = [
                        "status": "error",
                        "error":
                            "The \(call.name) tool is not available on this device.",
                    ]
                    let data =
                        (try? JSONSerialization.data(
                            withJSONObject: payload
                        )) ?? Data("{}".utf8)
                    machine.send(
                        .toolResponseSubmitted(
                            LiveConversationMachine.ToolResponse(
                                name: call.name,
                                callId: call.callId,
                                contentId: call.contentId,
                                responseJSON:
                                    String(
                                        data: data,
                                        encoding: .utf8
                                    ) ?? "{}"
                            )
                        )
                    )
                }
            }
            if startOnAppear, machine.state == .idle {
                machine.send(.startRequested)
            }
            machine.observeLiveActivity()
            syncLiveActivityVisual()
        }
        .sheet(
            isPresented: Binding(
                get: { feedbackMachine.state != .closed },
                set: { isPresented in
                    if !isPresented {
                        feedbackMachine.send(.dismissed)
                    }
                }
            )
        ) {
            FeedbackSheet(machine: feedbackMachine)
        }
        .task(id: screenCaptureMachine.state) {
            guard case .capturing = screenCaptureMachine.state else {
                return
            }
            for await frame in screenCaptureMachine.frames {
                guard !Task.isCancelled,
                      let session = machine.activeSession,
                      session.provider == .vertexGemini else {
                    continue
                }
                machine.send(
                    .videoFrameCaptured(
                        sessionID: session.id,
                        frame.jpegData,
                        mimeType: "image/jpeg"
                    )
                )
            }
        }
        .task(id: cameraMachine.state) {
            guard case .capturing = cameraMachine.state else {
                return
            }
            for await frame in cameraMachine.frames {
                guard !Task.isCancelled,
                      let session = machine.activeSession,
                      session.provider == .vertexGemini else {
                    continue
                }
                machine.send(
                    .videoFrameCaptured(
                        sessionID: session.id,
                        frame.jpegData,
                        mimeType: "image/jpeg"
                    )
                )
            }
        }
        .onChange(of: machine.state) { _, state in
            switch state {
            case .idle, .ended, .failed:
                screenCaptureMachine.send(.stopRequested)
                cameraMachine.send(.stopRequested)
                folderSharing.send(.conversationEnded)
            default:
                break
            }
            syncLiveActivityVisual()
        }
        .onChange(of: screenCaptureMachine.state) { _, _ in
            syncLiveActivityVisual()
        }
        .onChange(of: cameraMachine.state) { _, _ in
            syncLiveActivityVisual()
        }
        .onChange(of: machine.activeSession?.provider) { _, provider in
            if provider != .vertexGemini {
                screenCaptureMachine.send(.stopRequested)
                cameraMachine.send(.stopRequested)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                cameraMachine.send(.applicationDidEnterBackground)
            }
        }
        .onDisappear {
            screenCaptureMachine.send(.stopRequested)
            cameraMachine.send(.stopRequested)
            folderSharing.send(.conversationEnded)
        }
        .onChange(of: folderSharing.grants) { previous, current in
            for folder in current where !previous.contains(folder) {
                machine.send(.textSubmitted(
                    "I shared a folder for this conversation. Its file-tool shareId is \(folder.id)."
                ))
            }
        }
        .fileImporter(
            isPresented: $showsFolderPicker,
            allowedContentTypes: [.folder]
        ) { result in
            if case let .success(url) = result {
                folderSharing.share(url: url)
            } else if case let .failure(error) = result {
                folderSharing.send(.pickerFailed(error.localizedDescription))
            }
        }
    }

    @ViewBuilder
    private var searchStatusSection: some View {
        switch searchMachine.state {
        case .idle:
            EmptyView()
        case let .searching(query):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Searching the web for “\(query)”…")
                    .font(.caption)
                    .foregroundStyle(BrandTheme.secondaryText)
            }
        case .showingResults:
            EmptyView()
        case let .failed(message, searchURL):
            VStack(alignment: .leading, spacing: 4) {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                if let searchURL {
                    Link("Open search in browser", destination: searchURL)
                        .font(.caption)
                }
            }
        }
    }

    private func syncLiveActivityVisual() {
        let isScreenSharing: Bool
        switch screenCaptureMachine.state {
        case .capturing:
            isScreenSharing = true
        default:
            isScreenSharing = false
        }
        let isCameraSharing: Bool
        switch cameraMachine.state {
        case .capturing:
            isCameraSharing = true
        default:
            isCameraSharing = false
        }
        machine.updateLiveActivityVisual(
            isScreenSharing: isScreenSharing,
            isCameraSharing: isCameraSharing
        )
    }

    @ViewBuilder
    private var statusSection: some View {
        if case let .failed(failure, _) = machine.state {
            Text(failure.message)
                .multilineTextAlignment(.center)
                .foregroundStyle(BrandTheme.errorText)
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(BrandTheme.errorBackground)
                .clipShape(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
        } else if case let .reconnecting(reconnection, _) = machine.state {
            Text(reconnection.reason)
                .multilineTextAlignment(.center)
                .foregroundStyle(BrandTheme.secondaryText)
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(BrandTheme.cardBackground)
                .clipShape(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
        }
    }

    @ViewBuilder
    private var visualPreviewSection: some View {
        #if os(iOS)
        if case .capturing = cameraMachine.state,
           let session = cameraMachine.previewSession
        {
            CameraPreview(
                session: session,
                device: cameraMachine.previewDevice
            )
            .frame(maxWidth: .infinity)
            .aspectRatio(16 / 9, contentMode: .fit)
            .frame(maxHeight: 200)
            .background(.black)
            .clipShape(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .accessibilityIdentifier("live-visual-preview")
        } else if case .capturing = screenCaptureMachine.state {
            screenSharingIndicator
        }
        #else
        if case .capturing = screenCaptureMachine.state {
            screenSharingIndicator
        }
        #endif
    }

    private var screenSharingIndicator: some View {
        Text("Screen sharing continues in the background.")
            .font(.footnote)
            .foregroundStyle(BrandTheme.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("live-visual-preview")
    }

    @ViewBuilder
    private var transcriptSection: some View {
        let transcripts = activeTranscripts
        let searchResults: [SearchResult] = {
            if case let .showingResults(_, results) =
                searchMachine.state {
                return results
            }
            return []
        }()
        let lastAssistantId = transcripts.last {
            $0.role == .assistant
        }?.id
        if transcripts.isEmpty {
            Spacer(minLength: 0)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(transcripts) { transcript in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(roleLabel(transcript.role))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(
                                            BrandTheme.secondaryText
                                        )
                                    Text(transcript.text)
                                        .foregroundStyle(
                                            BrandTheme.primaryText
                                        )
                                        .frame(
                                            maxWidth: .infinity,
                                            alignment: .leading
                                        )
                                    if transcript.id == lastAssistantId
                                        && !searchResults.isEmpty {
                                        Text("Sources")
                                            .font(
                                                .caption.weight(.semibold)
                                            )
                                            .foregroundStyle(
                                                BrandTheme.secondaryText
                                            )
                                            .padding(.top, 4)
                                        ForEach(
                                            searchResults.prefix(3),
                                            id: \.url
                                        ) { result in
                                            if let destination =
                                                URL(string: result.url) {
                                                Link(
                                                    destination: destination
                                                ) {
                                                    VStack(
                                                        alignment: .leading,
                                                        spacing: 2
                                                    ) {
                                                        Text(result.title)
                                                            .font(.caption)
                                                            .lineLimit(1)
                                                        Text(result.url)
                                                            .font(.caption2)
                                                            .foregroundStyle(
                                                                BrandTheme
                                                                    .secondaryText
                                                            )
                                                            .lineLimit(1)
                                                    }
                                                    .frame(
                                                        maxWidth: .infinity,
                                                        alignment: .leading
                                                    )
                                                }
                                            }
                                        }
                                    }
                                }
                                .padding(12)
                                .background(BrandTheme.pageBackground)
                                .clipShape(
                                    RoundedRectangle(
                                        cornerRadius: 12,
                                        style: .continuous
                                    )
                                )
                                .id(transcript.id)
                            }
                        }
                    }
                    .onChange(of: transcripts.last?.id) { _, id in
                        guard let id else {
                            return
                        }
                        proxy.scrollTo(id, anchor: .bottom)
                    }
                    .onChange(of: transcripts.last?.text) { _, _ in
                        guard let id = transcripts.last?.id else {
                            return
                        }
                        proxy.scrollTo(id, anchor: .bottom)
                    }
                }
            }
            .frame(
                maxWidth: .infinity,
                maxHeight: .infinity,
                alignment: .topLeading
            )
            .padding(12)
            .background(BrandTheme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private var actionColumns: [GridItem] {
        [
            GridItem(
                .adaptive(minimum: 104, maximum: 120),
                spacing: 8
            )
        ]
    }

    @ViewBuilder
    private var controls: some View {
        VStack(spacing: 8) {
            switch machine.state {
            case .idle:
                CompactActionButton(
                    "Start",
                    systemImage: "play.fill",
                    accessibilityLabel: "Start conversation",
                    role: .primary
                ) {
                    machine.send(.startRequested)
                }

            case .requestingPermission, .creatingSession, .connecting,
                 .reconnecting:
                ProgressView()
                    .controlSize(.large)

            case .listening, .thinking, .speaking:
                HStack(spacing: 10) {
                    TextField("Message Agent P", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(sendDraft)

                    Button {
                        sendDraft()
                    } label: {
                        Label("Send", systemImage: "paperplane.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(
                        draft.trimmingCharacters(
                            in: .whitespacesAndNewlines
                        ).isEmpty
                    )
                }

                if let message = screenSharingError {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(BrandTheme.errorText)
                        .multilineTextAlignment(.center)
                }
                #if os(iOS)
                if let message = cameraSharingError {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(BrandTheme.errorText)
                        .multilineTextAlignment(.center)
                }
                #endif

                LazyVGrid(columns: actionColumns, spacing: 8) {
                    CompactActionButton(
                        machine.isMicrophoneMuted ? "Unmute" : "Mute",
                        systemImage: machine.isMicrophoneMuted
                            ? "mic.slash.fill"
                            : "mic.fill",
                        accessibilityLabel: machine.isMicrophoneMuted
                            ? "Unmute microphone"
                            : "Mute microphone"
                    ) {
                        machine.send(.microphoneMuteToggled)
                    }

                    if machine.activeSession?.provider == .vertexGemini {
                        switch screenCaptureMachine.state {
                        case .idle:
                            CompactActionButton(
                                "Screen",
                                systemImage: "rectangle.on.rectangle",
                                accessibilityLabel: "Share screen"
                            ) {
                                cameraMachine.send(.stopRequested)
                                screenCaptureMachine.send(
                                    .fullDisplayRequested
                                )
                            }
                        case .failed:
                            CompactActionButton(
                                "Retry",
                                systemImage: "arrow.clockwise",
                                accessibilityLabel: "Retry screen sharing"
                            ) {
                                cameraMachine.send(.stopRequested)
                                screenCaptureMachine.send(
                                    .fullDisplayRequested
                                )
                            }
                        case .presentingPicker, .stopping:
                            ProgressView()
                                .controlSize(.small)
                        case .capturing:
                            CompactActionButton(
                                "Stop",
                                systemImage: "stop.fill",
                                accessibilityLabel: "Stop screen sharing"
                            ) {
                                screenCaptureMachine.send(.stopRequested)
                            }
                        }

                        #if os(iOS)
                        switch cameraMachine.state {
                        case .idle:
                            CompactActionButton(
                                "Camera",
                                systemImage: "video.fill",
                                accessibilityLabel: "Share camera"
                            ) {
                                screenCaptureMachine.send(.stopRequested)
                                cameraMachine.send(.startRequested)
                            }
                        case .failed:
                            CompactActionButton(
                                "Retry",
                                systemImage: "arrow.clockwise",
                                accessibilityLabel: "Retry camera"
                            ) {
                                screenCaptureMachine.send(.stopRequested)
                                cameraMachine.send(.startRequested)
                            }
                        case .requestingPermission, .starting, .stopping:
                            ProgressView()
                                .controlSize(.small)
                        case let .capturing(facing):
                            CompactActionButton(
                                facing == .front ? "Rear" : "Front",
                                systemImage: "arrow.triangle.2.circlepath.camera",
                                accessibilityLabel: facing == .front
                                    ? "Use rear camera"
                                    : "Use front camera"
                            ) {
                                cameraMachine.send(.switchCameraRequested)
                            }
                            CompactActionButton(
                                "Stop",
                                systemImage: "video.slash.fill",
                                accessibilityLabel: "Stop camera"
                            ) {
                                cameraMachine.send(.stopRequested)
                            }
                        }
                        #endif
                    } else if machine.activeSession != nil {
                        Text(
                            "Screen and camera sharing need a Gemini Live session."
                        )
                        .font(.footnote)
                        .foregroundStyle(BrandTheme.secondaryText)
                    }

                    CompactActionButton(
                        "Folder",
                        systemImage: "folder.fill",
                        accessibilityLabel: "Share a folder"
                    ) {
                        showsFolderPicker = true
                    }

                    CompactActionButton(
                        "Feedback",
                        systemImage: "bubble.left.fill",
                        accessibilityLabel: "Send feedback"
                    ) {
                        feedbackMachine.send(
                            .opened(
                                kind: .feedback,
                                title: "",
                                description: "",
                                toolCall: nil
                            )
                        )
                    }

                    CompactActionButton(
                        "End",
                        systemImage: "stop.fill",
                        accessibilityLabel: "End conversation",
                        role: .destructive
                    ) {
                        machine.send(.endRequested)
                    }
                }

            case .failed:
                HStack(spacing: 8) {
                    CompactActionButton(
                        "Retry",
                        systemImage: "arrow.clockwise",
                        accessibilityLabel: "Start again",
                        role: .primary
                    ) {
                        machine.send(.startRequested)
                    }
                    CompactActionButton(
                        "Done",
                        systemImage: "checkmark"
                    ) {
                        machine.send(.dismissed)
                        onDismiss()
                    }
                }

            case .ended:
                HStack(spacing: 8) {
                    CompactActionButton(
                        "Continue",
                        systemImage: "play.fill",
                        accessibilityLabel: "Continue conversation",
                        role: .primary
                    ) {
                        machine.send(.startRequested)
                    }
                    CompactActionButton(
                        "Done",
                        systemImage: "checkmark"
                    ) {
                        onDismiss()
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("live-controls")
    }

    private var screenSharingError: String? {
        if case let .failed(message) = screenCaptureMachine.state {
            return message
        }
        return nil
    }

    #if os(iOS)
    private var cameraSharingError: String? {
        if case let .failed(message, _) = cameraMachine.state {
            return message
        }
        return nil
    }
    #endif

    private var statusText: String {
        switch machine.state {
        case .idle:
            "Ready when you are."
        case .requestingPermission:
            "Waiting for microphone access…"
        case .creatingSession:
            "Starting your conversation…"
        case .connecting:
            "Connecting…"
        case .listening:
            machine.isMicrophoneMuted ? "Microphone muted" : "Listening"
        case .thinking:
            "Agent P is thinking…"
        case .speaking:
            "Agent P is speaking"
        case .reconnecting:
            "Switching to another provider…"
        case .failed:
            "Conversation failed"
        case .ended:
            "Conversation ended"
        }
    }

    private var isSpeaking: Bool {
        if case .speaking = machine.state {
            return true
        }
        return false
    }

    private var activeTranscripts: [LiveConversationMachine.Transcript] {
        switch machine.state {
        case let .connecting(session),
             let .listening(session),
             let .thinking(session),
             let .speaking(session):
            session.transcripts
        case let .reconnecting(_, session):
            session?.transcripts ?? []
        case let .failed(_, session):
            session?.transcripts ?? []
        case let .ended(_, session):
            session?.transcripts ?? []
        default:
            []
        }
    }

    private func roleLabel(
        _ role: LiveConversationMachine.TranscriptRole
    ) -> String {
        switch role {
        case .user:
            "You"
        case .assistant:
            "Agent P"
        case .system:
            "System"
        case .tool:
            "Tool activity"
        }
    }

    private func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return
        }
        machine.send(.textSubmitted(text))
        draft = ""
    }
}

private extension LiveConversationMachine {
    static func preview(
        state: LiveConversationMachine.State
    ) -> LiveConversationMachine {
        LiveConversationMachine(
            userID: "preview-user",
            state: state,
            actors: LiveConversationMachine.Actors()
        )
    }
}

private let previewSession = LiveConversationMachine.Session(
    id: "preview-session",
    provider: .vertexGemini,
    transport: .relayWebSocket(
        URL(string: "wss://preview.invalid/live")!
    ),
    transcripts: [
        LiveConversationMachine.Transcript(
            role: .user,
            text: "How is my day looking?"
        ),
        LiveConversationMachine.Transcript(
            role: .assistant,
            text: "You have a clear afternoon after two."
        ),
        .init(role: .tool, text: "Started searching the web"),
    ]
)

#Preview("Idle") {
    LiveConversationScreen(
        machine: .preview(state: .idle)
    )
}

#Preview("Connecting") {
    LiveConversationScreen(
        machine: .preview(state: .connecting(previewSession))
    )
}

#Preview("Listening") {
    LiveConversationScreen(
        machine: .preview(state: .listening(previewSession))
    )
}

#Preview("Speaking") {
    LiveConversationScreen(
        machine: .preview(
            state: .speaking(
                LiveConversationMachine.Session(
                    id: "preview-session",
                    provider: .amazonNovaSonic,
                    transport: .relayWebSocket(
                        URL(string: "wss://preview.invalid/live")!
                    ),
                    transcripts: previewSession.transcripts,
                    hasAssistantAudioStarted: true
                )
            )
        )
    )
}

#Preview("Reconnecting") {
    LiveConversationScreen(
        machine: .preview(
            state: .reconnecting(
                LiveConversationMachine.Reconnection(
                    request: LiveConversationMachine.SessionRequest(
                        excludedProviders: [.vertexGemini]
                    ),
                    failedProvider: .vertexGemini,
                    reason: "The provider is temporarily unavailable."
                ),
                previewSession
            )
        )
    )
}

#Preview("Failed") {
    LiveConversationScreen(
        machine: .preview(
            state: .failed(
                LiveConversationMachine.TransportFailure(
                    code: "rate_limit_exceeded",
                    message: "The live provider is busy. Please try again.",
                    retryable: true
                ),
                previewSession
            )
        )
    )
}

#Preview("Ended") {
    LiveConversationScreen(
        machine: .preview(
            state: .ended(
                reason: "Ended by you.",
                previewSession
            )
        )
    )
}

public struct ConversationHistoryScreen: View {
    private let machine: ConversationHistoryMachine
    private let showsDismissButton: Bool
    private let ongoingConversationID: String?
    private let onOpenConversation: @MainActor (
        SavedConversation
    ) -> Void
    private let onDismiss: @MainActor () -> Void

    public init(
        machine: ConversationHistoryMachine,
        showsDismissButton: Bool = true,
        ongoingConversationID: String? = nil,
        onOpenConversation: @escaping @MainActor (
            SavedConversation
        ) -> Void = { _ in },
        onDismiss: @escaping @MainActor () -> Void = {}
    ) {
        self.machine = machine
        self.showsDismissButton = showsDismissButton
        self.ongoingConversationID = ongoingConversationID
        self.onOpenConversation = onOpenConversation
        self.onDismiss = onDismiss
    }

    public var body: some View {
        Group {
            switch machine.state {
            case .loading:
                ProgressView("Loading conversations…")
            case let .failed(message):
                VStack(spacing: 16) {
                    Text(message)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(BrandTheme.errorText)
                    Button("Try again") {
                        machine.send(.appeared)
                    }
                    .buttonStyle(BrandPrimaryButton())
                }
                .padding()
            case let .ready(conversations):
                if conversations.isEmpty {
                    ContentUnavailableView(
                        "No conversations yet",
                        systemImage: "bubble.left.and.bubble.right",
                        description: Text(
                            "Start a live conversation and it will "
                            + "appear here."
                        )
                    )
                } else {
                    List(conversations) { conversation in
                        Button {
                            onOpenConversation(conversation)
                        } label: {
                            VStack(
                                alignment: .leading,
                                spacing: 4
                            ) {
                                HStack(spacing: 6) {
                                    Text(conversation.title)
                                        .foregroundStyle(
                                            BrandTheme.primaryText
                                        )
                                    if conversation.id
                                        == ongoingConversationID {
                                        Text("Ongoing")
                                            .font(.caption.bold())
                                            .foregroundStyle(
                                                BrandTheme.accent
                                            )
                                    }
                                }
                                Text(
                                    conversation.updatedAt.formatted(
                                        date: .abbreviated,
                                        time: .shortened
                                    )
                                    + " · \(conversation.messageCount) messages"
                                )
                                .font(.caption)
                                .foregroundStyle(
                                    BrandTheme.secondaryText
                                )
                            }
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) {
                                machine.send(
                                    .deleteRequested(conversation.id)
                                )
                            }
                        }
                    }
                    .listStyle(.plain)
                    .refreshable {
                        machine.send(.appeared)
                    }
                }
            }
        }
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { BrandTheme.pageBackground.ignoresSafeArea() }
        .navigationTitle("History")
        .toolbar {
            if showsDismissButton {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        onDismiss()
                    }
                }
            }
        }
        .task {
            machine.send(.appeared)
        }
    }
}

public struct ConversationDetailScreen: View {
    private let machine: ConversationHistoryMachine
    private let conversation: SavedConversation
    private let onContinue: @MainActor () -> Void
    private let onDismiss: @MainActor () -> Void

    public init(
        machine: ConversationHistoryMachine,
        conversation: SavedConversation,
        onContinue: @escaping @MainActor () -> Void = {},
        onDismiss: @escaping @MainActor () -> Void = {}
    ) {
        self.machine = machine
        self.conversation = conversation
        self.onContinue = onContinue
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(spacing: 16) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(conversation.messages) { message in
                        VStack(
                            alignment: .leading,
                            spacing: 4
                        ) {
                            Text(roleLabel(message.role))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(
                                    BrandTheme.secondaryText
                                )
                            Text(message.text)
                                .foregroundStyle(
                                    BrandTheme.primaryText
                                )
                                .frame(
                                    maxWidth: .infinity,
                                    alignment: .leading
                                )
                        }
                        .padding(12)
                        .background(BrandTheme.cardBackground)
                        .clipShape(
                            RoundedRectangle(
                                cornerRadius: 12,
                                style: .continuous
                            )
                        )
                    }
                }
                .padding()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 12) {
                CompactActionButton(
                    "Continue",
                    systemImage: "play.fill",
                    accessibilityLabel: "Continue with context",
                    role: .primary
                ) {
                    onContinue()
                }
                CompactActionButton(
                    "Delete",
                    systemImage: "trash",
                    accessibilityLabel: "Delete conversation",
                    role: .destructive
                ) {
                    machine.send(
                        .deleteRequested(conversation.id)
                    )
                    onDismiss()
                }
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { BrandTheme.pageBackground.ignoresSafeArea() }
        .navigationTitle(conversation.title)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Back") {
                    onDismiss()
                }
            }
        }
    }

    private func roleLabel(
        _ role: LiveConversationMachine.TranscriptRole
    ) -> String {
        switch role {
        case .user:
            "You"
        case .assistant:
            "Agent P"
        case .system:
            "System"
        case .tool:
            "Tool activity"
        }
    }
}

#if os(iOS)
private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let device: AVCaptureDevice?

    func makeUIView(context: Context) -> CameraPreviewView {
        let view = CameraPreviewView()
        configure(view)
        return view
    }

    func updateUIView(_ uiView: CameraPreviewView, context: Context) {
        configure(uiView)
    }

    private func configure(_ view: CameraPreviewView) {
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.configureRotation(device: device)
    }
}

private final class CameraPreviewView: UIView {
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private var rotationDevice: AVCaptureDevice?

    override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    var previewLayer: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyPreviewRotation()
    }

    func configureRotation(device: AVCaptureDevice?) {
        guard rotationDevice != device else {
            applyPreviewRotation()
            return
        }
        rotationDevice = device
        rotationObservation = nil
        rotationCoordinator = nil
        guard let device else {
            return
        }
        let coordinator = AVCaptureDevice.RotationCoordinator(
            device: device,
            previewLayer: previewLayer
        )
        rotationCoordinator = coordinator
        applyPreviewRotation()
        rotationObservation = coordinator.observe(
            \.videoRotationAngleForHorizonLevelPreview,
            options: [.new]
        ) { [weak self] _, _ in
            Task { @MainActor in
                self?.applyPreviewRotation()
            }
        }
    }

    private func applyPreviewRotation() {
        guard let connection = previewLayer.connection,
              let angle = rotationCoordinator?
                  .videoRotationAngleForHorizonLevelPreview,
              connection.isVideoRotationAngleSupported(angle)
        else {
            return
        }
        connection.videoRotationAngle = angle
    }
}
#endif

private let previewSavedConversation = SavedConversation(
    id: "preview-conversation",
    userID: "preview-user",
    provider: .vertexGemini,
    createdAt: Date(timeIntervalSince1970: 1),
    updatedAt: Date(timeIntervalSince1970: 2),
    messages: [
        LiveConversationMachine.Transcript(
            role: .user,
            text: "Plan my week"
        ),
        LiveConversationMachine.Transcript(
            role: .assistant,
            text: "Here is a plan."
        ),
        .init(role: .tool, text: "Succeeded: saving an artifact"),
    ]
)

#Preview("Conversation history") {
    ConversationHistoryScreen(
        machine: ConversationHistoryMachine(
            userID: "preview-user",
            state: .ready([previewSavedConversation]),
            actors: ConversationHistoryMachine.Actors(
                list: { [previewSavedConversation] },
                delete: { _ in }
            )
        )
    )
}

#Preview("Conversation detail") {
    ConversationDetailScreen(
        machine: ConversationHistoryMachine(
            userID: "preview-user",
            state: .ready([previewSavedConversation]),
            actors: ConversationHistoryMachine.Actors(
                list: { [previewSavedConversation] },
                delete: { _ in }
            )
        ),
        conversation: previewSavedConversation
    )
}
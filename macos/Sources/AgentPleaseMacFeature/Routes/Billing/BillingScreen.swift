import SwiftUI

@MainActor
@Observable
public final class BillingController {
    public private(set) var state: BillingMachine.State = .idle

    private let machine: BillingMachine
    private var task: Task<Void, Never>?

    public init(machine: BillingMachine) {
        self.machine = machine
        task = Task { [weak self] in
            for await state in machine.states {
                self?.state = state
            }
        }
        Task {
            await machine.send(.appeared)
        }
    }

    public func send(_ event: BillingMachine.Event) {
        Task {
            await machine.send(event)
        }
    }
}

public struct BillingScreen: View {
    @Environment(\.openURL) private var openURL
    private let controller: BillingController
    private let webBaseURL: URL

    public init(
        controller: BillingController,
        webBaseURL: URL = DesktopAuthConfiguration.live().webBaseURL
    ) {
        self.controller = controller
        self.webBaseURL = webBaseURL
    }

    public var body: some View {
        Group {
            switch controller.state {
            case .idle, .loading(previous: nil):
                ProgressView("Loading your balance…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(previous: nil, message):
                ContentUnavailableView {
                    Label("Billing unavailable", systemImage: "creditcard")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") {
                        controller.send(.refreshRequested)
                    }
                }
            case let .ready(data):
                billingContent(data)
            case let .loading(previous: .some(data)):
                billingContent(data)
            case let .failed(previous: .some(data), _):
                billingContent(data)
            }
        }
        .navigationTitle("Credits and billing")
        .toolbar {
            Button("Refresh") {
                controller.send(.refreshRequested)
            }
        }
    }

    private func billingContent(_ data: BillingMachine.Data) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if case let .failed(_, message) = controller.state {
                    Text(message)
                        .foregroundStyle(.red)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Available balance")
                        .font(.headline)
                    Text("\(data.wallet.availableCredits) credits")
                        .font(.system(size: 38, weight: .bold))
                    Text(
                        "Starter credit: \(data.wallet.starterCredits) credits. Starting a conversation uses 1 credit; stopping and resuming it uses another credit."
                    )
                    .foregroundStyle(.secondary)
                    Button("Top up on the web") {
                        openURL(webBaseURL.appending(path: "billing"))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))

                VStack(alignment: .leading, spacing: 10) {
                    Text("Purchases")
                        .font(.title2)
                        .bold()
                    if data.purchases.isEmpty {
                        Text("No credit purchases yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(data.purchases) { purchase in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(purchase.productID)
                                    Text(
                                        Date(
                                            timeIntervalSince1970:
                                                Double(purchase.purchasedAt) / 1000
                                        )
                                        .formatted(date: .abbreviated, time: .shortened)
                                    )
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(purchase.credits) credits")
                                Text(purchase.status)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Recent sessions")
                        .font(.title2)
                        .bold()
                    if data.sessions.isEmpty {
                        Text("No metered sessions yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(data.sessions) { session in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(
                                        session.operation == "live"
                                            ? "Conversation"
                                            : session.operation.capitalized
                                    )
                                    Text(
                                        Date(
                                            timeIntervalSince1970:
                                                Double(session.createdAt) / 1000
                                        )
                                        .formatted(date: .abbreviated, time: .shortened)
                                    )
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(session.credits) credits")
                                Text(session.status)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .padding()
        }
    }
}

#Preview("Billing") {
    let machine = BillingMachine(
        actors: BillingMachine.Actors {
            BillingMachine.Data(
                wallet: BillingMachine.Wallet(
                    availableCredits: 12,
                    starterCredits: 10,
                    starterGrantedAt: 1_700_000_000_000,
                    updatedAt: 1_700_000_001_000
                ),
                purchases: [],
                sessions: []
            )
        }
    )
    return BillingScreen(controller: BillingController(machine: machine))
}

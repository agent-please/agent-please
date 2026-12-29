import Testing

@testable import AgentPleaseMacFeature

private func billingData() -> BillingMachine.Data {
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

@Test
func billingAppearsOnceAndRefreshPreservesThePreviousBalance() {
    let started = BillingMachine.transition(from: .idle, on: .appeared)
    #expect(started.state == .loading(previous: nil))
    #expect(started.effects == [.load])

    let refreshed = BillingMachine.transition(
        from: .ready(billingData()),
        on: .refreshRequested
    )
    #expect(refreshed.state == .loading(previous: billingData()))
    #expect(refreshed.effects == [.load])
}

@Test
func billingSuccessAndFailureMapToTheirStates() {
    let loaded = BillingMachine.transition(
        from: .loading(previous: nil),
        on: .loaded(.success(billingData()))
    )
    #expect(loaded.state == .ready(billingData()))

    let failed = BillingMachine.transition(
        from: .loading(previous: billingData()),
        on: .loaded(.failure(DesktopFeatureError("Try again later.")))
    )
    #expect(
        failed.state == .failed(
            previous: billingData(),
            message: "Try again later."
        )
    )
}

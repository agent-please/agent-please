package com.atmzaiinformationtechnologyltd.agentplease.shared.transport

import com.atmzaiinformationtechnologyltd.agentplease.routes.live.FeedbackKind
import com.atmzaiinformationtechnologyltd.agentplease.routes.billing.BillingMachine
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.BillingWallet
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.BillingWalletReadRequest
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.BillingWalletResponse
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.BillingWalletResponsePayload
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.FeedbackSubmittedRequest
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.FeedbackSubmittedRequestPayload
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.FeedbackSubmittedResponse
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.FeedbackSubmittedResponsePayload
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.SessionReadRequest
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.RegistrationCompletedResponsePayload
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.SessionReadResponse
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.PairingClaimedResponse
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.PairingClaimedResponsePayload
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.UserTransitionRequest
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.generated.models.UserTransitionResponse
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class TransitionTransportMachineTest {
    private val user = PasskeyUser(
        id = "user-id",
        name = "user-user-id",
        displayName = "Agent Please user"
    )

    @Test
    fun startBuildsTheUserRequestAndSendsIt() {
        val transition = TransitionTransportMachine.transition(
            TransitionTransportMachine.State.Idle(
                TransitionTransportMachine.Request.User(
                    UserTransition.SessionRead,
                    userId = "anonymous"
                )
            ),
            TransitionTransportMachine.Event.Start
        )

        val expectedRequest = UserTransitionRequest(
            actualInstance = SessionReadRequest(
                type = SessionReadRequest.Type.sessionPeriodRead,
                payload = emptyMap<String, Any>()
            )
        )
        assertEquals(
            TransitionTransportMachine.State.Sending(
                TransitionTransportMachine.HttpRequest.User(
                    userId = "anonymous",
                    request = expectedRequest
                )
            ),
            transition.state
        )
        assertEquals(
            TransitionTransportMachine.Effect.Send(
                TransitionTransportMachine.HttpRequest.User(
                    userId = "anonymous",
                    request = expectedRequest
                )
            ),
            transition.effect
        )
    }

    @Test
    fun feedbackRequestMapsKindAndPayload() {
        val transition = TransitionTransportMachine.transition(
            TransitionTransportMachine.State.Idle(
                TransitionTransportMachine.Request.User(
                    UserTransition.FeedbackSubmitted(
                        kind = FeedbackKind.Feature,
                        title = "Add widgets",
                        description = "Please add home-screen widgets.",
                        platform = "android",
                        appVersion = "9"
                    ),
                    userId = "user-id"
                )
            ),
            TransitionTransportMachine.Event.Start
        )

        val expectedRequest = UserTransitionRequest(
            actualInstance = FeedbackSubmittedRequest(
                type = FeedbackSubmittedRequest
                    .Type
                    .feedbackPeriodSubmitted,
                payload = FeedbackSubmittedRequestPayload(
                    kind = FeedbackSubmittedRequestPayload
                        .Kind.feature,
                    title = "Add widgets",
                    description = "Please add home-screen widgets.",
                    platform = "android",
                    appVersion = "9"
                )
            )
        )
        assertEquals(
            TransitionTransportMachine.State.Sending(
                TransitionTransportMachine.HttpRequest.User(
                    userId = "user-id",
                    request = expectedRequest
                )
            ),
            transition.state
        )
        assertEquals(
            TransitionTransportMachine.Effect.Send(
                TransitionTransportMachine.HttpRequest.User(
                    userId = "user-id",
                    request = expectedRequest
                )
            ),
            transition.effect
        )
    }

    @Test
    fun userResponseMapsToTheDomainResult() {
        val response = UserTransitionResponse(
            actualInstance = SessionReadResponse(
                type = SessionReadResponse.Type.sessionPeriodRead,
                payload = RegistrationCompletedResponsePayload(user = user)
            )
        )

        val transition = TransitionTransportMachine.transition(
            TransitionTransportMachine.State.Sending(
                TransitionTransportMachine.HttpRequest.User(
                    userId = "anonymous",
                    request = UserTransitionRequest(
                        actualInstance = SessionReadRequest(
                            type = SessionReadRequest.Type.sessionPeriodRead,
                            payload = emptyMap<String, Any>()
                        )
                    )
                )
            ),
            TransitionTransportMachine.Event.ResponseReceived(
                TransitionTransportMachine.HttpResponse.UserSuccess(response)
            )
        )

        assertEquals(
            TransitionTransportMachine.State.Succeeded(
                TransitionTransportMachine.Result.User(
                    UserTransitionResult.SessionRead(user)
                )
            ),
            transition.state
        )
    }

    @Test
    fun feedbackResponseMapsKindToTheDomainResult() {
        val response = UserTransitionResponse(
            actualInstance = FeedbackSubmittedResponse(
                type = FeedbackSubmittedResponse
                    .Type
                    .feedbackPeriodSubmitted,
                payload = FeedbackSubmittedResponsePayload(
                    issueNumber = java.math.BigDecimal.valueOf(42),
                    issueUrl = java.net.URI.create(
                        "https://example.test/issues/42"
                    ),
                    kind = FeedbackSubmittedResponsePayload
                        .Kind.feature,
                    supportId = "support-42"
                )
            )
        )

        val transition = TransitionTransportMachine.transition(
            TransitionTransportMachine.State.Sending(
                TransitionTransportMachine.HttpRequest.User(
                    userId = "user-id",
                    request = UserTransitionRequest(
                        actualInstance = FeedbackSubmittedRequest(
                            type = FeedbackSubmittedRequest
                                .Type
                                .feedbackPeriodSubmitted,
                            payload = FeedbackSubmittedRequestPayload(
                                kind = FeedbackSubmittedRequestPayload
                                    .Kind.feature,
                                title = "Add widgets",
                                description = "Please add home-screen widgets.",
                                platform = "android",
                                appVersion = "9"
                            )
                        )
                    )
                )
            ),
            TransitionTransportMachine.Event.ResponseReceived(
                TransitionTransportMachine.HttpResponse.UserSuccess(response)
            )
        )

        assertEquals(
            TransitionTransportMachine.State.Succeeded(
                TransitionTransportMachine.Result.User(
                    UserTransitionResult.FeedbackSubmitted(
                        issueUrl = "https://example.test/issues/42",
                        issueNumber = 42,
                        kind = FeedbackKind.Feature,
                        supportId = "support-42"
                    )
                )
            ),
            transition.state
        )
    }

    @Test
    fun pairingResponseMapsToTheDomainResult() {
        val response = PairingClaimedResponse(
            type = PairingClaimedResponse.Type.pairingPeriodClaimed,
            payload = PairingClaimedResponsePayload(
                userId = "user-id",
                pairingId = "pairing-id",
                claimId = "claim-id",
                claimSecret = "claim-secret",
                expiresAt = java.math.BigDecimal.valueOf(1234)
            )
        )

        val transition = TransitionTransportMachine.transition(
            TransitionTransportMachine.State.Sending(
                TransitionTransportMachine.HttpRequest.Pairing(
                    pairingId = "pairing-id",
                    request = com.atmzaiinformationtechnologyltd
                        .agentplease.shared.transport.generated.models
                        .PairingClaimRequest(
                            type = com.atmzaiinformationtechnologyltd
                                .agentplease.shared.transport.generated.models
                                .PairingClaimRequest.Type.pairingPeriodClaim,
                            payload = com.atmzaiinformationtechnologyltd
                                .agentplease.shared.transport.generated.models
                                .PairingClaimRequestPayload(
                                    code = "alpha bravo"
                                )
                        )
                )
            ),
            TransitionTransportMachine.Event.ResponseReceived(
                TransitionTransportMachine.HttpResponse.PairingSuccess(
                    response
                )
            )
        )

        assertEquals(
            TransitionTransportMachine.State.Succeeded(
                TransitionTransportMachine.Result.Pairing(
                    PairingTransitionResult.Claimed(
                        PairingClaim(
                            userId = "user-id",
                            pairingId = "pairing-id",
                            claimId = "claim-id",
                            claimSecret = "claim-secret",
                            expiresAt = 1234.0
                        )
                    )
                )
            ),
            transition.state
        )
    }

    @Test
    fun httpErrorPreservesStatusAndBody() {
        val body =
            """
            {
              "type": "error",
              "payload": {
                "error": {
                  "code": "invalid_request",
                  "message": "The pairing code is invalid.",
                  "retryable": false
                }
              }
            }
            """.trimIndent()

        val transition = TransitionTransportMachine.transition(
            TransitionTransportMachine.State.Sending(
                TransitionTransportMachine.HttpRequest.User(
                    userId = "anonymous",
                    request = UserTransitionRequest(
                        actualInstance = SessionReadRequest(
                            type = SessionReadRequest.Type.sessionPeriodRead,
                            payload = emptyMap<String, Any>()
                        )
                    )
                )
            ),
            TransitionTransportMachine.Event.ResponseReceived(
                TransitionTransportMachine.HttpResponse.HttpError(
                    statusCode = 400,
                    body = body
                )
            )
        )

        val state = transition.state
        assertTrue(state is TransitionTransportMachine.State.Failed)
        val error = (state as TransitionTransportMachine.State.Failed).error
        assertEquals(400, error.statusCode)
        assertEquals(body, error.body)
        assertEquals("The pairing code is invalid.", error.message)
    }

    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    @Test
    fun startRunsTheActorAndEmitsTheResult() = runTest {
        val results = mutableListOf<TransitionTransportMachine.Result>()
        val machine = TransitionTransportMachine(
            request = TransitionTransportMachine.Request.User(
                UserTransition.SessionRead,
                userId = "anonymous"
            ),
            actors = TransitionTransportMachine.Actors { request ->
                assertEquals(
                    TransitionTransportMachine.HttpRequest.User(
                        userId = "anonymous",
                        request = UserTransitionRequest(
                            actualInstance = SessionReadRequest(
                                type = SessionReadRequest.Type
                                    .sessionPeriodRead,
                                payload = emptyMap<String, Any>()
                            )
                        )
                    ),
                    request
                )
                TransitionTransportMachine.HttpResponse.UserSuccess(
                    UserTransitionResponse(
                        actualInstance = SessionReadResponse(
                            type = SessionReadResponse.Type.sessionPeriodRead,
                            payload = RegistrationCompletedResponsePayload(
                                user = user
                            )
                        )
                    )
                )
            },
            scope = this,
            onResult = { results.add(it) }
        )

        machine.send(TransitionTransportMachine.Event.Start)
        advanceUntilIdle()

        assertEquals(
            listOf(
                TransitionTransportMachine.Result.User(
                    UserTransitionResult.SessionRead(user)
                )
            ),
            results
        )
    }

    @Test
    fun billingWalletRequestUsesTheGeneratedContract() {
        val transition = TransitionTransportMachine.transition(
            TransitionTransportMachine.State.Idle(
                TransitionTransportMachine.Request.User(
                    UserTransition.BillingWalletRead,
                    userId = "user-id"
                )
            ),
            TransitionTransportMachine.Event.Start
        )

        val expectedRequest = UserTransitionRequest(
            actualInstance = BillingWalletReadRequest(
                type = BillingWalletReadRequest
                    .Type
                    .billingPeriodWalletPeriodRead,
                payload = emptyMap<String, Any>()
            )
        )
        assertEquals(
            TransitionTransportMachine.State.Sending(
                TransitionTransportMachine.HttpRequest.User(
                    userId = "user-id",
                    request = expectedRequest
                )
            ),
            transition.state
        )
    }

    @Test
    fun billingWalletResponseMapsToTheDomainResult() {
        val response = UserTransitionResponse(
            actualInstance = BillingWalletResponse(
                type = BillingWalletResponse.Type.billingPeriodWallet,
                payload = BillingWalletResponsePayload(
                    wallet = BillingWallet(
                        availableCredits = 250,
                        starterCredits = 100,
                        starterGrantedAt = 1_000,
                        updatedAt = 2_000
                    )
                )
            )
        )

        val transition = TransitionTransportMachine.transition(
            TransitionTransportMachine.State.Sending(
                TransitionTransportMachine.HttpRequest.User(
                    userId = "user-id",
                    request = UserTransitionRequest(
                        actualInstance = BillingWalletReadRequest(
                            type = BillingWalletReadRequest
                                .Type
                                .billingPeriodWalletPeriodRead,
                            payload = emptyMap<String, Any>()
                        )
                    )
                )
            ),
            TransitionTransportMachine.Event.ResponseReceived(
                TransitionTransportMachine.HttpResponse.UserSuccess(response)
            )
        )

        assertEquals(
            TransitionTransportMachine.State.Succeeded(
                TransitionTransportMachine.Result.User(
                    UserTransitionResult.BillingWallet(
                        BillingMachine.Wallet(
                            availableCredits = 250,
                            starterCredits = 100,
                            starterGrantedAt = 1_000,
                            updatedAt = 2_000
                        )
                    )
                )
            ),
            transition.state
        )
    }
}
package com.atmzaiinformationtechnologyltd.agentplease.routes.billing

import android.app.Activity
import android.content.Context
import com.android.billingclient.api.BillingClient
import com.android.billingclient.api.BillingClientStateListener
import com.android.billingclient.api.BillingFlowParams
import com.android.billingclient.api.BillingResult
import com.android.billingclient.api.PendingPurchasesParams
import com.android.billingclient.api.ProductDetails
import com.android.billingclient.api.Purchase
import com.android.billingclient.api.PurchasesUpdatedListener
import com.android.billingclient.api.QueryProductDetailsParams
import com.android.billingclient.api.QueryPurchasesParams
import com.android.billingclient.api.queryProductDetails
import com.android.billingclient.api.queryPurchasesAsync
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.AgentPleaseApiError
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.BillingPurchaseVerification
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.TransportActors
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.TransitionTransportMachine
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.UserTransition
import com.atmzaiinformationtechnologyltd.agentplease.shared.transport.UserTransitionResult
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import java.security.MessageDigest
import kotlin.coroutines.resume

class BillingMachine(
    initialState: State = State.Idle,
    private val actors: Actors,
    private val scope: CoroutineScope
) {
    data class Wallet(
        val availableCredits: Int,
        val starterCredits: Int,
        val starterGrantedAt: Int,
        val updatedAt: Int
    )

    data class Purchase(
        val id: String,
        val store: String,
        val productId: String,
        val credits: Int,
        val amountCents: Int,
        val currency: String,
        val status: String,
        val purchasedAt: Int,
        val refundedAt: Int?
    )

    data class SessionReceipt(
        val id: String,
        val operation: String,
        val credits: Int,
        val status: String,
        val createdAt: Int,
        val refundedAt: Int?
    )

    data class Product(
        val id: String,
        val credits: Int,
        val displayPrice: String
    )

    data class Failure(
        val code: String,
        val message: String,
        val retryable: Boolean
    )

    sealed interface PurchaseOutcome {
        data class Purchased(
            val purchase: Purchase,
            val wallet: Wallet
        ) : PurchaseOutcome

        data class Pending(val productId: String) : PurchaseOutcome

        data object Cancelled : PurchaseOutcome
    }

    sealed interface State {
        data object Idle : State
        data object Loading : State
        data class Ready(
            val wallet: Wallet,
            val products: List<Product>
        ) : State

        data class Purchasing(
            val wallet: Wallet,
            val products: List<Product>,
            val productId: String
        ) : State

        data class Restoring(
            val wallet: Wallet,
            val products: List<Product>
        ) : State

        data class Pending(
            val wallet: Wallet,
            val products: List<Product>,
            val productId: String
        ) : State

        data class Failed(
            val wallet: Wallet?,
            val products: List<Product>,
            val message: String
        ) : State
    }

    sealed interface Event {
        data object Appeared : Event
        data class LoadCompleted(
            val wallet: Wallet,
            val products: List<Product>
        ) : Event

        data class LoadFailed(val message: String) : Event
        data class PurchaseRequested(val productId: String) : Event
        data class PurchaseCompleted(
            val purchase: Purchase,
            val wallet: Wallet
        ) : Event

        data class PurchasePending(val productId: String) : Event
        data object PurchaseCancelled : Event
        data class PurchaseFailed(val message: String) : Event
        data object RestoreRequested : Event
        data class RestoreCompleted(val wallet: Wallet) : Event
        data class RestoreFailed(val message: String) : Event
        data object Dismissed : Event
    }

    sealed interface Effect {
        data object Load : Effect
        data class Purchase(val productId: String) : Effect
        data object Restore : Effect
    }

    data class Transition(
        val state: State,
        val effect: Effect? = null
    )

    data class Actors(
        val load: suspend () -> Pair<Wallet, List<Product>>,
        val purchase: suspend (String) -> PurchaseOutcome,
        val restore: suspend () -> Wallet,
        val close: () -> Unit = {}
    )

    private val _state = MutableStateFlow(initialState)
    val state: StateFlow<State> = _state.asStateFlow()

    fun send(event: Event) {
        val transition = transition(_state.value, event)
        _state.value = transition.state
        transition.effect?.let(::run)
    }

    fun close() {
        actors.close()
    }

    private fun run(effect: Effect) {
        scope.launch {
            when (effect) {
                Effect.Load -> {
                    try {
                        val (wallet, products) = actors.load()
                        send(Event.LoadCompleted(wallet, products))
                    } catch (error: CancellationException) {
                        throw error
                    } catch (error: Throwable) {
                        send(
                            Event.LoadFailed(
                                (error as? AgentPleaseApiError)?.message
                                    ?: error.message
                                    ?: error.toString()
                            )
                        )
                    }
                }
                is Effect.Purchase -> {
                    try {
                        when (val outcome = actors.purchase(effect.productId)) {
                            is PurchaseOutcome.Purchased ->
                                send(
                                    Event.PurchaseCompleted(
                                        outcome.purchase,
                                        outcome.wallet
                                    )
                                )
                            is PurchaseOutcome.Pending ->
                                send(Event.PurchasePending(outcome.productId))
                            PurchaseOutcome.Cancelled ->
                                send(Event.PurchaseCancelled)
                        }
                    } catch (error: CancellationException) {
                        throw error
                    } catch (error: Throwable) {
                        send(
                            Event.PurchaseFailed(
                                (error as? AgentPleaseApiError)?.message
                                    ?: error.message
                                    ?: error.toString()
                            )
                        )
                    }
                }
                Effect.Restore -> {
                    try {
                        send(Event.RestoreCompleted(actors.restore()))
                    } catch (error: CancellationException) {
                        throw error
                    } catch (error: Throwable) {
                        send(
                            Event.RestoreFailed(
                                (error as? AgentPleaseApiError)?.message
                                    ?: error.message
                                    ?: error.toString()
                            )
                        )
                    }
                }
            }
        }
    }

    companion object {
        val productCredits: Map<String, Int> = mapOf(
            "credits_100" to 100,
            "credits_500" to 500,
            "credits_1000" to 1000,
            "credits_10000" to 10000
        )

        val productIds: List<String> = productCredits.keys.toList()

        fun transition(from: State, on: Event): Transition =
            when (from) {
                State.Idle ->
                    when (on) {
                        Event.Appeared -> Transition(State.Loading, Effect.Load)
                        else -> Transition(from)
                    }
                State.Loading ->
                    when (on) {
                        is Event.LoadCompleted ->
                            Transition(State.Ready(on.wallet, on.products))
                        is Event.LoadFailed ->
                            Transition(State.Failed(null, emptyList(), on.message))
                        else -> Transition(from)
                    }
                is State.Ready ->
                    when (on) {
                        Event.Appeared ->
                            Transition(State.Loading, Effect.Load)
                        is Event.PurchaseRequested ->
                            Transition(
                                State.Purchasing(
                                    from.wallet,
                                    from.products,
                                    on.productId
                                ),
                                Effect.Purchase(on.productId)
                            )
                        Event.RestoreRequested ->
                            Transition(
                                State.Restoring(from.wallet, from.products),
                                Effect.Restore
                            )
                        else -> Transition(from)
                    }
                is State.Purchasing ->
                    when (on) {
                        is Event.PurchaseCompleted ->
                            Transition(State.Ready(on.wallet, from.products))
                        is Event.PurchasePending ->
                            Transition(
                                State.Pending(
                                    from.wallet,
                                    from.products,
                                    on.productId
                                )
                            )
                        Event.PurchaseCancelled ->
                            Transition(State.Ready(from.wallet, from.products))
                        is Event.PurchaseFailed ->
                            Transition(
                                State.Failed(
                                    from.wallet,
                                    from.products,
                                    on.message
                                )
                            )
                        else -> Transition(from)
                    }
                is State.Restoring ->
                    when (on) {
                        is Event.RestoreCompleted ->
                            Transition(State.Ready(on.wallet, from.products))
                        is Event.RestoreFailed ->
                            Transition(
                                State.Failed(
                                    from.wallet,
                                    from.products,
                                    on.message
                                )
                            )
                        else -> Transition(from)
                    }
                is State.Pending ->
                    when (on) {
                        Event.Dismissed, Event.PurchaseCancelled ->
                            Transition(State.Ready(from.wallet, from.products))
                        else -> Transition(from)
                    }
                is State.Failed ->
                    when (on) {
                        Event.Appeared ->
                            Transition(State.Loading, Effect.Load)
                        Event.Dismissed ->
                            Transition(
                                from.wallet?.let {
                                    State.Ready(it, from.products)
                                } ?: State.Idle
                            )
                        else -> Transition(from)
                    }
            }
    }
}

fun liveBillingActors(
    transport: TransportActors,
    userId: String,
    purchase: suspend (String) -> BillingMachine.PurchaseOutcome,
    loadProducts: suspend () -> List<BillingMachine.Product>,
    restorePurchases: suspend () -> Unit,
    close: () -> Unit
): BillingMachine.Actors =
    BillingMachine.Actors(
        load = {
            val result = TransitionTransportMachine.perform(
                TransitionTransportMachine.Request.User(
                    transition = UserTransition.BillingWalletRead,
                    userId = userId
                ),
                transport
            )
            if (result !is UserTransitionResult.BillingWallet) {
                throw AgentPleaseApiError(
                    statusCode = 200,
                    body = result.toString(),
                    message = "Unexpected billing wallet response."
                )
            }
            val products = try {
                loadProducts()
            } catch (error: CancellationException) {
                throw error
            } catch (_: Throwable) {
                emptyList()
            }
            result.wallet to products
        },
        purchase = purchase,
        restore = {
            restorePurchases()
            val result = TransitionTransportMachine.perform(
                TransitionTransportMachine.Request.User(
                    transition = UserTransition.BillingWalletRead,
                    userId = userId
                ),
                transport
            )
            if (result !is UserTransitionResult.BillingWallet) {
                throw AgentPleaseApiError(
                    statusCode = 200,
                    body = result.toString(),
                    message = "Unexpected billing wallet response."
                )
            }
            result.wallet
        },
        close = close
    )

fun playBillingActors(
    context: Context,
    activity: Activity,
    transport: TransportActors,
    userId: String
): BillingMachine.Actors {
    var billingClient: BillingClient? = null
    var purchaseContinuation:
        CompletableDeferred<Pair<BillingResult, List<Purchase>?>>? = null

    val purchasesUpdatedListener =
        PurchasesUpdatedListener { billingResult, purchases ->
            purchaseContinuation?.complete(billingResult to purchases)
            purchaseContinuation = null
        }

    suspend fun connect(): BillingClient {
        val client = billingClient ?: BillingClient.newBuilder(
            context.applicationContext
        )
            .setListener(purchasesUpdatedListener)
            .enablePendingPurchases(
                PendingPurchasesParams.newBuilder()
                    .enableOneTimeProducts()
                    .build()
            )
            .enableAutoServiceReconnection()
            .build()
            .also { billingClient = it }
        if (!client.isReady) {
            val result = suspendCancellableCoroutine { continuation ->
                client.startConnection(object : BillingClientStateListener {
                    override fun onBillingSetupFinished(
                        billingResult: BillingResult
                    ) {
                        continuation.resume(billingResult)
                    }

                    override fun onBillingServiceDisconnected() = Unit
                })
            }
            if (result.responseCode != BillingClient.BillingResponseCode.OK) {
                throw AgentPleaseApiError(
                    statusCode = result.responseCode,
                    body = result.debugMessage,
                    message = "Google Play Billing is unavailable: " +
                        result.debugMessage
                )
            }
        }
        return client
    }

    suspend fun queryProducts(): List<ProductDetails> {
        val client = connect()
        val params = QueryProductDetailsParams.newBuilder()
            .setProductList(
                BillingMachine.productIds.map { productId ->
                    QueryProductDetailsParams.Product.newBuilder()
                        .setProductId(productId)
                        .setProductType(BillingClient.ProductType.INAPP)
                        .build()
                }
            )
            .build()
        val result = client.queryProductDetails(params)
        if (result.billingResult.responseCode !=
            BillingClient.BillingResponseCode.OK
        ) {
            throw AgentPleaseApiError(
                statusCode = result.billingResult.responseCode,
                body = result.billingResult.debugMessage,
                message = "Google Play products are unavailable: " +
                    result.billingResult.debugMessage
            )
        }
        return result.productDetailsList ?: emptyList()
    }

    suspend fun verifyPurchase(
        productId: String,
        purchaseToken: String
    ): BillingMachine.PurchaseOutcome {
        val result = TransitionTransportMachine.perform(
            TransitionTransportMachine.Request.User(
                transition = UserTransition.BillingPurchaseVerify(
                    BillingPurchaseVerification.Google(
                        productId = productId,
                        purchaseToken = purchaseToken
                    )
                ),
                userId = userId
            ),
            transport
        )
        return when (result) {
            is UserTransitionResult.BillingPurchaseCompleted ->
                BillingMachine.PurchaseOutcome.Purchased(
                    result.purchase,
                    result.wallet
                )
            is UserTransitionResult.BillingFailed ->
                throw AgentPleaseApiError(
                    statusCode = 200,
                    body = result.error.code,
                    message = result.error.message
                )
            else ->
                throw AgentPleaseApiError(
                    statusCode = 200,
                    body = result.toString(),
                    message = "Unexpected purchase verification response."
                )
        }
    }

    return liveBillingActors(
        transport = transport,
        userId = userId,
        purchase = { productId ->
            val client = connect()
            val product = queryProducts()
                .firstOrNull { it.productId == productId }
                ?: throw AgentPleaseApiError(
                    statusCode = null,
                    body = null,
                    message = "The selected credit pack is unavailable."
                )
            val offerToken = product.oneTimePurchaseOfferDetailsList
                ?.firstOrNull()
                ?.offerToken
            val productDetailsParams = BillingFlowParams.ProductDetailsParams
                .newBuilder()
                .setProductDetails(product)
                .apply {
                    if (offerToken != null) {
                        setOfferToken(offerToken)
                    }
                }
                .build()
            val flowParams = BillingFlowParams.newBuilder()
                .setProductDetailsParamsList(listOf(productDetailsParams))
                .setObfuscatedAccountId(
                    MessageDigest.getInstance("SHA-256")
                        .digest(userId.toByteArray(Charsets.UTF_8))
                        .joinToString("") { byte ->
                            "%02x".format(byte.toInt() and 0xff)
                        }
                )
                .build()
            val deferred =
                CompletableDeferred<Pair<BillingResult, List<Purchase>?>>()
            purchaseContinuation = deferred
            val launchResult = withContext(Dispatchers.Main) {
                client.launchBillingFlow(activity, flowParams)
            }
            if (launchResult.responseCode !=
                BillingClient.BillingResponseCode.OK
            ) {
                purchaseContinuation = null
                throw AgentPleaseApiError(
                    statusCode = launchResult.responseCode,
                    body = launchResult.debugMessage,
                    message = "Google Play could not start the purchase: " +
                        launchResult.debugMessage
                )
            }
            val (billingResult, purchases) = deferred.await()
            if (billingResult.responseCode ==
                BillingClient.BillingResponseCode.USER_CANCELED
            ) {
                BillingMachine.PurchaseOutcome.Cancelled
            } else {
                if (billingResult.responseCode !=
                    BillingClient.BillingResponseCode.OK
                ) {
                    throw AgentPleaseApiError(
                        statusCode = billingResult.responseCode,
                        body = billingResult.debugMessage,
                        message = "Google Play purchase failed: " +
                            billingResult.debugMessage
                    )
                }
                val purchase = purchases
                    ?.firstOrNull { purchase ->
                        purchase.productsList.any {
                            it.productId == productId
                        }
                    }
                    ?: throw AgentPleaseApiError(
                        statusCode = 200,
                        body = null,
                        message = "Google Play returned no matching purchase."
                    )
                when (purchase.purchaseState) {
                    Purchase.PurchaseState.PENDING ->
                        BillingMachine.PurchaseOutcome.Pending(productId)
                    Purchase.PurchaseState.PURCHASED ->
                        verifyPurchase(productId, purchase.purchaseToken)
                    else ->
                        throw AgentPleaseApiError(
                            statusCode = 200,
                            body = null,
                            message = "Google Play returned an unknown purchase state."
                        )
                }
            }
        },
        loadProducts = {
            queryProducts().mapNotNull { product ->
                BillingMachine.productCredits[product.productId]?.let {
                    BillingMachine.Product(
                        id = product.productId,
                        credits = it,
                        displayPrice = product
                            .oneTimePurchaseOfferDetailsList
                            ?.firstOrNull()
                            ?.formattedPrice
                            ?: ""
                    )
                }
            }.sortedBy { it.credits }
        },
        restorePurchases = {
            val client = connect()
            val purchases = client.queryPurchasesAsync(
                QueryPurchasesParams.newBuilder()
                    .setProductType(BillingClient.ProductType.INAPP)
                    .build()
            ).purchasesList
            val verifiedTokens = mutableSetOf<String>()
            for (purchase in purchases) {
                if (purchase.purchaseState != Purchase.PurchaseState.PURCHASED) {
                    continue
                }
                val productId = purchase.productsList
                    .firstOrNull()
                    ?.productId
                    ?: continue
                if (verifiedTokens.add(purchase.purchaseToken)) {
                    verifyPurchase(productId, purchase.purchaseToken)
                }
            }
        },
        close = {
            billingClient?.endConnection()
            billingClient = null
        }
    )
}
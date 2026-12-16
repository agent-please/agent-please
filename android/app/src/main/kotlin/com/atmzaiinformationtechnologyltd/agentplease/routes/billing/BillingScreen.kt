package com.atmzaiinformationtechnologyltd.agentplease.routes.billing

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.CreditCard
import androidx.compose.material.icons.filled.Diamond
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.WorkspacePremium
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import com.atmzaiinformationtechnologyltd.agentplease.R
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BillingScreen(
    machine: BillingMachine,
    onBack: () -> Unit,
    modifier: Modifier = Modifier
) {
    val state by machine.state.collectAsState()

    LaunchedEffect(Unit) {
        machine.send(BillingMachine.Event.Appeared)
    }
    DisposableEffect(Unit) {
        onDispose { machine.close() }
    }

    Scaffold(
        modifier = modifier,
        topBar = {
            TopAppBar(
                title = { Text("Credits") },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Filled.ArrowBack,
                            contentDescription = "Back"
                        )
                    }
                }
            )
        }
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            when (val current = state) {
                BillingMachine.State.Idle,
                BillingMachine.State.Loading -> {
                    CircularProgressIndicator(
                        modifier = Modifier.align(Alignment.CenterHorizontally)
                    )
                }
                is BillingMachine.State.Ready ->
                    BillingContent(
                        wallet = current.wallet,
                        products = current.products,
                        machine = machine,
                        busy = false
                    )
                is BillingMachine.State.Purchasing ->
                    BillingContent(
                        wallet = current.wallet,
                        products = current.products,
                        machine = machine,
                        busy = true
                    )
                is BillingMachine.State.Restoring ->
                    BillingContent(
                        wallet = current.wallet,
                        products = current.products,
                        machine = machine,
                        busy = true
                    )
                is BillingMachine.State.Pending -> {
                    BillingContent(
                        wallet = current.wallet,
                        products = current.products,
                        machine = machine,
                        busy = false
                    )
                    Text(
                        text = "Purchase ${current.productId} is pending " +
                            "approval. Credits appear after Google Play confirms it.",
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    OutlinedButton(onClick = {
                        machine.send(BillingMachine.Event.Dismissed)
                    }) {
                        Text("Dismiss")
                    }
                }
                is BillingMachine.State.Failed -> {
                    current.wallet?.let { wallet ->
                        WalletCard(wallet)
                    }
                    if (current.products.isNotEmpty()) {
                        ProductGrid(
                            products = current.products,
                            machine = machine,
                            busy = false
                        )
                    }
                    Text(
                        text = current.message,
                        color = MaterialTheme.colorScheme.error
                    )
                    Button(onClick = {
                        machine.send(BillingMachine.Event.Appeared)
                    }) {
                        Text("Try again")
                    }
                }
            }
        }
    }
}

@Composable
private fun BillingContent(
    wallet: BillingMachine.Wallet,
    products: List<BillingMachine.Product>,
    machine: BillingMachine,
    busy: Boolean
) {
    WalletCard(wallet)
    Text(
        text = "Starting a conversation uses 1 credit. Stopping and resuming " +
            "it uses another credit.",
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant
    )
    ProductGrid(products = products, machine = machine, busy = busy)
    OutlinedButton(
        onClick = { machine.send(BillingMachine.Event.RestoreRequested) },
        enabled = !busy,
        modifier = Modifier.fillMaxWidth()
    ) {
        Icon(
            imageVector = Icons.Filled.Refresh,
            contentDescription = null
        )
        Spacer(modifier = Modifier.padding(horizontal = 4.dp))
        Text("Restore purchases")
    }
    if (busy) {
        CircularProgressIndicator(
            modifier = Modifier
                .fillMaxWidth()
                .wrapContentWidth(Alignment.CenterHorizontally)
        )
    }
    Text(
        text = "Purchases are verified by Agent Please before credits are " +
            "added. Consumable credit packs can be restored if a previous " +
            "confirmation was interrupted.",
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant
    )
}

@Composable
private fun WalletCard(wallet: BillingMachine.Wallet) {
    Card(modifier = Modifier.fillMaxWidth()) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(16.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Image(
                painter = painterResource(R.drawable.agent_p_credits),
                contentDescription = null,
                modifier = Modifier.size(96.dp)
            )
            Text(
                text = "${wallet.availableCredits}",
                style = MaterialTheme.typography.displaySmall,
                fontWeight = FontWeight.Bold
            )
            Text(
                text = "credits available",
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
    }
}

@Composable
private fun ProductGrid(
    products: List<BillingMachine.Product>,
    machine: BillingMachine,
    busy: Boolean
) {
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        products.chunked(2).forEach { rowProducts ->
            Row(
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier.fillMaxWidth()
            ) {
                rowProducts.forEach { product ->
                    OutlinedButton(
                        onClick = {
                            machine.send(
                                BillingMachine.Event.PurchaseRequested(
                                    product.id
                                )
                            )
                        },
                        enabled = !busy,
                        modifier = Modifier
                            .weight(1f)
                            .height(112.dp)
                    ) {
                        Column(
                            horizontalAlignment = Alignment.CenterHorizontally
                        ) {
                            Icon(
                                imageVector = when (product.id) {
                                    "credits_100" -> Icons.Filled.AutoAwesome
                                    "credits_500" -> Icons.Filled.Star
                                    "credits_1000" ->
                                        Icons.Filled.WorkspacePremium
                                    "credits_10000" -> Icons.Filled.Diamond
                                    else -> Icons.Filled.CreditCard
                                },
                                contentDescription = null
                            )
                            Text(
                                text = product.displayPrice,
                                fontWeight = FontWeight.SemiBold
                            )
                            Text(
                                text = "${product.credits} credits",
                                style = MaterialTheme.typography.bodySmall
                            )
                        }
                    }
                }
                if (rowProducts.size == 1) {
                    Spacer(modifier = Modifier.weight(1f))
                }
            }
        }
    }
}

private val previewWallet = BillingMachine.Wallet(
    availableCredits = 240,
    starterCredits = 100,
    starterGrantedAt = 1_000,
    updatedAt = 2_000
)

private val previewProducts = listOf(
    BillingMachine.Product("credits_100", 100, "$1.00"),
    BillingMachine.Product("credits_500", 500, "$5.00"),
    BillingMachine.Product("credits_1000", 1000, "$10.00"),
    BillingMachine.Product("credits_10000", 10000, "$100.00")
)

private fun previewMachine(state: BillingMachine.State): BillingMachine =
    BillingMachine(
        initialState = state,
        actors = BillingMachine.Actors(
            load = { previewWallet to previewProducts },
            purchase = { BillingMachine.PurchaseOutcome.Cancelled },
            restore = { previewWallet }
        ),
        scope = kotlinx.coroutines.CoroutineScope(
            kotlinx.coroutines.Dispatchers.Main
        )
    )

@Preview(showBackground = true)
@Composable
private fun BillingScreenPreview() {
    AgentPleaseTheme {
        BillingScreen(
            machine = previewMachine(
                BillingMachine.State.Ready(previewWallet, previewProducts)
            ),
            onBack = {}
        )
    }
}

@Preview(showBackground = true)
@Composable
private fun BillingPendingPreview() {
    AgentPleaseTheme {
        BillingScreen(
            machine = previewMachine(
                BillingMachine.State.Pending(
                    previewWallet,
                    previewProducts,
                    "credits_500"
                )
            ),
            onBack = {}
        )
    }
}
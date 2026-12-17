package com.atmzaiinformationtechnologyltd.agentplease.components.atoms

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ScreenShare
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import com.atmzaiinformationtechnologyltd.agentplease.shared.theme.AgentPleaseTheme

enum class CompactActionButtonStyle {
    Primary,
    Secondary,
    Destructive
}

@Composable
fun CompactActionButton(
    text: String,
    icon: ImageVector,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    accessibilityLabel: String? = null,
    style: CompactActionButtonStyle = CompactActionButtonStyle.Secondary
) {
    val content: @Composable () -> Unit = {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                modifier = Modifier.size(24.dp)
            )
            Text(
                text = text,
                style = MaterialTheme.typography.labelSmall,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
    val buttonModifier = modifier
        .size(84.dp)
        .semantics(mergeDescendants = true) {
            if (accessibilityLabel != null) {
                contentDescription = accessibilityLabel
            }
        }
    when (style) {
        CompactActionButtonStyle.Primary ->
            Button(
                onClick = onClick,
                modifier = buttonModifier,
                enabled = enabled,
                shape = RoundedCornerShape(20.dp),
                contentPadding = PaddingValues(4.dp)
            ) {
                content()
            }
        CompactActionButtonStyle.Secondary ->
            FilledTonalButton(
                onClick = onClick,
                modifier = buttonModifier,
                enabled = enabled,
                shape = RoundedCornerShape(20.dp),
                contentPadding = PaddingValues(4.dp),
                colors = ButtonDefaults.filledTonalButtonColors(
                    containerColor =
                        MaterialTheme.colorScheme.secondaryContainer,
                    contentColor =
                        MaterialTheme.colorScheme.onSecondaryContainer
                )
            ) {
                content()
            }
        CompactActionButtonStyle.Destructive ->
            FilledTonalButton(
                onClick = onClick,
                modifier = buttonModifier,
                enabled = enabled,
                shape = RoundedCornerShape(20.dp),
                contentPadding = PaddingValues(4.dp),
                colors = ButtonDefaults.filledTonalButtonColors(
                    containerColor = MaterialTheme.colorScheme.errorContainer,
                    contentColor = MaterialTheme.colorScheme.onErrorContainer
                )
            ) {
                content()
            }
    }
}

@Preview(showBackground = true)
@Composable
private fun CompactActionButtonPreview() {
    AgentPleaseTheme {
        Row(
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            CompactActionButton(
                text = "Mute",
                icon = Icons.Filled.Mic,
                accessibilityLabel = "Mute microphone",
                onClick = {}
            )
            CompactActionButton(
                text = "Screen",
                icon = Icons.AutoMirrored.Filled.ScreenShare,
                accessibilityLabel = "Share screen",
                onClick = {}
            )
            CompactActionButton(
                text = "End",
                icon = Icons.Filled.Stop,
                accessibilityLabel = "End conversation",
                style = CompactActionButtonStyle.Destructive,
                onClick = {}
            )
        }
    }
}

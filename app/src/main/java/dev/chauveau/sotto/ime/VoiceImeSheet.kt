package dev.chauveau.sotto.ime

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material.icons.automirrored.rounded.Backspace
import androidx.compose.material.icons.automirrored.rounded.KeyboardReturn
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.automirrored.rounded.Undo
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Keyboard
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.chauveau.sotto.storage.CleanupMode
import dev.chauveau.sotto.ui.theme.SottoColors
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlin.math.abs

enum class ImeActionKind {
    ENTER,
    SEND,
    SEARCH,
    GO,
    NEXT,
    DONE,
}

enum class ImePhase {
    IDLE,
    LISTENING_HANDS_FREE,
    LISTENING_HOLD,
    PROCESSING,
    NO_PERMISSION,
    ERROR,
}

data class ImeUiState(
    val phase: ImePhase = ImePhase.IDLE,
    val statusLine: String = "Tap to talk or hold",
    val modelLabel: String = "Moonshine v2",
    val cleanupMode: CleanupMode = CleanupMode.FAST,
    val hasSmartModel: Boolean = false,
    val isPasswordField: Boolean = false,
    val imeAction: ImeActionKind = ImeActionKind.ENTER,
    val hasSelection: Boolean = false,
    val micSilentWarning: Boolean = false,
    val activeInputLabel: String? = null,
    val elapsedSec: Int = 0,
    val canUndo: Boolean = false,
    val lastTimingBadge: String? = null,
)

@Composable
fun VoiceImeSheet(
    state: ImeUiState,
    amplitude: Float,
    onTapMic: () -> Unit,
    onHoldStart: () -> Unit,
    onHoldRelease: () -> Unit,
    onCancel: () -> Unit,
    onToggleCleanupMode: () -> Unit,
    onUndo: () -> Unit,
    onBackspace: () -> Unit,
    onInsertQuickText: (String) -> Unit,
    onImeAction: () -> Unit,
    onSwitchKeyboard: () -> Unit,
    onOpenSettings: () -> Unit,
) {
    val isListening = state.phase == ImePhase.LISTENING_HANDS_FREE || state.phase == ImePhase.LISTENING_HOLD
    val isProcessing = state.phase == ImePhase.PROCESSING

    val barCount = 19
    val barHistory = remember { mutableStateListOf<Float>().apply { repeat(barCount) { add(0.08f) } } }
    LaunchedEffect(amplitude, isListening) {
        if (isListening) {
            barHistory.removeAt(0)
            barHistory.add(amplitude.coerceIn(0.08f, 1f))
        } else {
            for (i in 0 until barCount) barHistory[i] = 0.08f
        }
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(SottoColors.Background)
            .navigationBarsPadding()
            .padding(horizontal = 16.dp, vertical = 12.dp),
    ) {
        // Top status bar
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.weight(1f),
            ) {
                Box(
                    modifier = Modifier
                        .size(8.dp)
                        .clip(CircleShape)
                        .background(
                            when {
                                isListening -> SottoColors.Accent
                                isProcessing -> SottoColors.Indigo
                                state.phase == ImePhase.ERROR || state.phase == ImePhase.NO_PERMISSION -> SottoColors.Danger
                                else -> SottoColors.Success
                            },
                        ),
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    text = if (state.micSilentWarning && isListening) {
                        "Mic silent · check OS mic toggle"
                    } else {
                        state.statusLine
                    },
                    color = if (state.micSilentWarning && isListening) SottoColors.Danger else SottoColors.Foreground,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (isListening) {
                    Spacer(Modifier.width(8.dp))
                    Text(
                        text = formatTimer(state.elapsedSec),
                        color = SottoColors.Accent,
                        fontSize = 12.sp,
                        fontFamily = FontFamily.Monospace,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }

            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (isListening && !state.activeInputLabel.isNullOrBlank()) {
                    StatusChip(text = state.activeInputLabel, accent = true)
                }
                if (state.hasSelection && state.hasSmartModel && !state.isPasswordField) {
                    StatusChip(text = "Rewrite", accent = true)
                }
                if (state.isPasswordField) {
                    StatusChip(text = "Private", accent = false)
                } else {
                    val smartActive = state.cleanupMode == CleanupMode.SMART && state.hasSmartModel
                    Row(
                        modifier = Modifier
                            .clip(RoundedCornerShape(999.dp))
                            .background(if (smartActive) SottoColors.AccentSoft else SottoColors.Surface)
                            .border(
                                1.dp,
                                if (smartActive) SottoColors.Accent else SottoColors.Border,
                                RoundedCornerShape(999.dp),
                            )
                            .clickable(onClick = onToggleCleanupMode)
                            .padding(horizontal = 10.dp, vertical = 5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (smartActive) {
                            Icon(
                                Icons.Rounded.AutoAwesome,
                                contentDescription = null,
                                tint = SottoColors.Accent,
                                modifier = Modifier.size(13.dp),
                            )
                            Spacer(Modifier.width(4.dp))
                        }
                        Text(
                            text = if (smartActive) "Smart" else "Fast",
                            color = if (smartActive) SottoColors.Accent else SottoColors.Muted,
                            fontSize = 11.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                }

                IconButton(onClick = onOpenSettings, modifier = Modifier.size(32.dp)) {
                    Icon(
                        Icons.Rounded.Settings,
                        contentDescription = "Sotto settings",
                        tint = SottoColors.Muted,
                        modifier = Modifier.size(18.dp),
                    )
                }
            }
        }

        Spacer(Modifier.height(10.dp))

        // Live waveform strip
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(34.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterHorizontally),
        ) {
            val mid = barCount / 2f
            for (i in 0 until barCount) {
                val centerWeight = 1f - (abs(i - mid) / mid) * 0.45f
                val targetHeight by animateDpAsState(
                    targetValue = (6f + barHistory[i] * centerWeight * 26f).dp,
                    animationSpec = tween(durationMillis = 70),
                    label = "bar$i",
                )
                Box(
                    modifier = Modifier
                        .width(3.dp)
                        .height(targetHeight)
                        .clip(RoundedCornerShape(99.dp))
                        .background(if (isListening) SottoColors.Accent else SottoColors.Border),
                )
            }
        }

        Spacer(Modifier.height(12.dp))

        // Center microphone control + cancel / undo controls
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceEvenly,
        ) {
            // Left button: Cancel while listening, otherwise Undo last dictation
            if (isListening) {
                SmallActionPill(
                    icon = Icons.Rounded.Close,
                    label = "Cancel",
                    enabled = true,
                    onClick = onCancel,
                )
            } else {
                SmallActionPill(
                    icon = Icons.AutoMirrored.Rounded.Undo,
                    label = "Undo",
                    enabled = state.canUndo && !isProcessing,
                    onClick = onUndo,
                )
            }

            // Primary Mic button with animated pulsing halo while listening
            val micBg by animateColorAsState(
                targetValue = when {
                    isListening -> SottoColors.Accent
                    isProcessing -> SottoColors.SurfaceElevated
                    else -> SottoColors.Foreground
                },
                label = "micBg",
            )
            val pulseTransition = rememberInfiniteTransition(label = "micPulse")
            val basePulse by pulseTransition.animateFloat(
                initialValue = 1.0f,
                targetValue = 1.18f,
                animationSpec = infiniteRepeatable(
                    animation = tween(durationMillis = 950),
                    repeatMode = RepeatMode.Reverse,
                ),
                label = "pulseScale",
            )
            val reactiveHalo by animateFloatAsState(
                targetValue = if (isListening) (basePulse + amplitude * 0.22f) else 1.0f,
                animationSpec = tween(durationMillis = 90),
                label = "reactiveHalo",
            )

            Box(
                modifier = Modifier.size(86.dp),
                contentAlignment = Alignment.Center,
            ) {
                if (isListening) {
                    Box(
                        modifier = Modifier
                            .size(72.dp)
                            .scale(reactiveHalo)
                            .clip(CircleShape)
                            .background(SottoColors.AccentSoft),
                    )
                }
                Box(
                    modifier = Modifier
                        .size(72.dp)
                        .clip(CircleShape)
                        .background(micBg)
                        .border(
                            width = if (isListening) 3.dp else 1.dp,
                            color = if (isListening) SottoColors.AccentSoft else SottoColors.Border,
                            shape = CircleShape,
                        )
                        .pointerInput(state.phase) {
                            detectTapGestures(
                                onTap = { if (!isProcessing) onTapMic() },
                                onLongPress = {
                                    if (state.phase == ImePhase.IDLE) {
                                        onHoldStart()
                                    }
                                },
                                onPress = {
                                    tryAwaitRelease()
                                    if (state.phase == ImePhase.LISTENING_HOLD) {
                                        onHoldRelease()
                                    }
                                },
                            )
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    when {
                        isProcessing -> CircularProgressIndicator(
                            color = SottoColors.Accent,
                            strokeWidth = 3.dp,
                            modifier = Modifier.size(28.dp),
                        )
                        isListening -> Icon(
                            Icons.Rounded.Stop,
                            contentDescription = "Stop dictation",
                            tint = Color(0xFF111111),
                            modifier = Modifier.size(32.dp),
                        )
                        else -> Icon(
                            Icons.Rounded.Mic,
                            contentDescription = "Start dictation",
                            tint = SottoColors.OnForeground,
                            modifier = Modifier.size(32.dp),
                        )
                    }
                }
            }

            // Right button: Hold-to-repeat Backspace
            RepeatingActionPill(
                icon = Icons.AutoMirrored.Rounded.Backspace,
                label = "Delete",
                enabled = !isProcessing,
                onTrigger = onBackspace,
            )
        }

        Spacer(Modifier.height(10.dp))

        // Quick punctuation & Space row
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            QuickKeyPill(",", enabled = !isProcessing, modifier = Modifier.weight(1f)) { onInsertQuickText(",") }
            QuickKeyPill(".", enabled = !isProcessing, modifier = Modifier.weight(1f)) { onInsertQuickText(".") }
            QuickKeyPill("?", enabled = !isProcessing, modifier = Modifier.weight(1f)) { onInsertQuickText("?") }
            QuickKeyPill("!", enabled = !isProcessing, modifier = Modifier.weight(1f)) { onInsertQuickText("!") }
            QuickKeyPill("Space", enabled = !isProcessing, modifier = Modifier.weight(1.8f)) { onInsertQuickText(" ") }
        }

        Spacer(Modifier.height(10.dp))

        // Bottom utility bar
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Row(
                modifier = Modifier
                    .clip(RoundedCornerShape(10.dp))
                    .background(SottoColors.Surface)
                    .clickable(onClick = onSwitchKeyboard)
                    .padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(
                    Icons.Rounded.Keyboard,
                    contentDescription = "Switch keyboard",
                    tint = SottoColors.Foreground,
                    modifier = Modifier.size(18.dp),
                )
                Spacer(Modifier.width(6.dp))
                Text("Keyboard", color = SottoColors.Foreground, fontSize = 12.sp)
            }

            Text(
                text = state.lastTimingBadge ?: state.modelLabel,
                color = SottoColors.Muted,
                fontSize = 11.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(horizontal = 8.dp),
            )

            val (actionIcon, actionLabel, actionHighlighted) = when (state.imeAction) {
                ImeActionKind.SEND -> Triple(Icons.AutoMirrored.Rounded.Send, "Send", true)
                ImeActionKind.SEARCH -> Triple(Icons.Rounded.Search, "Search", true)
                ImeActionKind.GO -> Triple(Icons.AutoMirrored.Rounded.ArrowForward, "Go", true)
                ImeActionKind.NEXT -> Triple(Icons.AutoMirrored.Rounded.ArrowForward, "Next", false)
                ImeActionKind.DONE -> Triple(Icons.Rounded.Check, "Done", true)
                ImeActionKind.ENTER -> Triple(Icons.AutoMirrored.Rounded.KeyboardReturn, null, false)
            }
            Row(
                modifier = Modifier
                    .clip(RoundedCornerShape(10.dp))
                    .background(if (actionHighlighted) SottoColors.Accent else SottoColors.Surface)
                    .clickable(onClick = onImeAction)
                    .padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(
                    actionIcon,
                    contentDescription = actionLabel ?: "Enter",
                    tint = if (actionHighlighted) Color(0xFF111111) else SottoColors.Foreground,
                    modifier = Modifier.size(18.dp),
                )
                if (actionLabel != null) {
                    Spacer(Modifier.width(5.dp))
                    Text(
                        text = actionLabel,
                        color = if (actionHighlighted) Color(0xFF111111) else SottoColors.Foreground,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
        }
    }
}

@Composable
private fun RepeatingActionPill(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    label: String,
    enabled: Boolean,
    onTrigger: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val currentTrigger by rememberUpdatedState(onTrigger)
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .clip(RoundedCornerShape(12.dp))
            .pointerInput(enabled) {
                if (!enabled) return@pointerInput
                awaitEachGesture {
                    awaitFirstDown(requireUnconsumed = false)
                    currentTrigger()
                    val repeatJob = scope.launch {
                        delay(380L)
                        while (isActive) {
                            currentTrigger()
                            delay(55L)
                        }
                    }
                    waitForUpOrCancellation()
                    repeatJob.cancel()
                }
            }
            .padding(horizontal = 14.dp, vertical = 8.dp),
    ) {
        Icon(
            imageVector = icon,
            contentDescription = label,
            tint = if (enabled) SottoColors.Foreground else SottoColors.Border,
            modifier = Modifier.size(22.dp),
        )
        Spacer(Modifier.height(2.dp))
        Text(
            text = label,
            color = if (enabled) SottoColors.Muted else SottoColors.Border,
            fontSize = 11.sp,
        )
    }
}

@Composable
private fun QuickKeyPill(
    label: String,
    enabled: Boolean,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    Box(
        modifier = modifier
            .clip(RoundedCornerShape(9.dp))
            .background(SottoColors.Surface)
            .border(1.dp, SottoColors.Border, RoundedCornerShape(9.dp))
            .clickable(enabled = enabled, onClick = onClick)
            .padding(vertical = 7.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = label,
            color = if (enabled) SottoColors.Foreground else SottoColors.Border,
            fontSize = 13.sp,
            fontWeight = FontWeight.Medium,
        )
    }
}

@Composable
private fun SmallActionPill(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    label: String,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .clip(RoundedCornerShape(12.dp))
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 8.dp),
    ) {
        Icon(
            imageVector = icon,
            contentDescription = label,
            tint = if (enabled) SottoColors.Foreground else SottoColors.Border,
            modifier = Modifier.size(22.dp),
        )
        Spacer(Modifier.height(2.dp))
        Text(
            text = label,
            color = if (enabled) SottoColors.Muted else SottoColors.Border,
            fontSize = 11.sp,
        )
    }
}

@Composable
private fun StatusChip(text: String, accent: Boolean) {
    Text(
        text = text,
        color = if (accent) SottoColors.Accent else SottoColors.Muted,
        fontSize = 11.sp,
        fontWeight = FontWeight.SemiBold,
        modifier = Modifier
            .clip(RoundedCornerShape(999.dp))
            .background(if (accent) SottoColors.AccentSoft else SottoColors.Surface)
            .border(1.dp, if (accent) SottoColors.Accent else SottoColors.Border, RoundedCornerShape(999.dp))
            .padding(horizontal = 10.dp, vertical = 5.dp),
    )
}

private fun formatTimer(elapsedSec: Int): String {
    val mins = elapsedSec / 60
    val secs = elapsedSec % 60
    return "$mins:${secs.toString().padStart(2, '0')}"
}

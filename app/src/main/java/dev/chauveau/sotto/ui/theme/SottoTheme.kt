package dev.chauveau.sotto.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

object SottoColors {
    val Background = Color(0xFF09090B)
    val Surface = Color(0xFF131317)
    val SurfaceElevated = Color(0xFF1C1C22)
    val Border = Color(0xFF282832)
    val Foreground = Color(0xFFF1EDE7)
    val Muted = Color(0xFFA19C95)
    val Accent = Color(0xFFFF8A4C)
    val AccentSoft = Color(0x28FF8A4C)
    val Indigo = Color(0xFF7D95FF)
    val Success = Color(0xFF3DDC84)
    val Danger = Color(0xFFFF5F57)
}

private val SottoDarkScheme = darkColorScheme(
    primary = SottoColors.Accent,
    onPrimary = Color(0xFF111111),
    secondary = SottoColors.Indigo,
    onSecondary = Color(0xFF09090B),
    background = SottoColors.Background,
    onBackground = SottoColors.Foreground,
    surface = SottoColors.Surface,
    onSurface = SottoColors.Foreground,
    surfaceVariant = SottoColors.SurfaceElevated,
    onSurfaceVariant = SottoColors.Muted,
    outline = SottoColors.Border,
    error = SottoColors.Danger,
)

@Composable
fun SottoTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = SottoDarkScheme,
        content = content,
    )
}

package dev.chauveau.sotto.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import dev.chauveau.sotto.storage.ThemePreference

@Immutable
data class SottoPalette(
    val background: Color,
    val surface: Color,
    val surfaceElevated: Color,
    val border: Color,
    val foreground: Color,
    val onForeground: Color,
    val muted: Color,
    val accent: Color,
    val accentSoft: Color,
    val indigo: Color,
    val success: Color,
    val danger: Color,
)

private val DarkPalette = SottoPalette(
    background = Color(0xFF09090B),
    surface = Color(0xFF131317),
    surfaceElevated = Color(0xFF1C1C22),
    border = Color(0xFF282832),
    foreground = Color(0xFFF1EDE7),
    onForeground = Color(0xFF111111),
    muted = Color(0xFFA19C95),
    accent = Color(0xFFFF8A4C),
    accentSoft = Color(0x28FF8A4C),
    indigo = Color(0xFF7D95FF),
    success = Color(0xFF3DDC84),
    danger = Color(0xFFFF5F57),
)

private val LightPalette = SottoPalette(
    background = Color(0xFFF7F5F0),
    surface = Color(0xFFFFFFFF),
    surfaceElevated = Color(0xFFEEEAE2),
    border = Color(0xFFDCD6CB),
    foreground = Color(0xFF151518),
    onForeground = Color(0xFFF7F5F0),
    muted = Color(0xFF66615A),
    accent = Color(0xFFD96426),
    accentSoft = Color(0x22D96426),
    indigo = Color(0xFF4C63D2),
    success = Color(0xFF1A8F52),
    danger = Color(0xFFD93B34),
)

private val LocalSottoPalette = staticCompositionLocalOf { DarkPalette }

object SottoColors {
    val Background: Color @Composable get() = LocalSottoPalette.current.background
    val Surface: Color @Composable get() = LocalSottoPalette.current.surface
    val SurfaceElevated: Color @Composable get() = LocalSottoPalette.current.surfaceElevated
    val Border: Color @Composable get() = LocalSottoPalette.current.border
    val Foreground: Color @Composable get() = LocalSottoPalette.current.foreground
    val OnForeground: Color @Composable get() = LocalSottoPalette.current.onForeground
    val Muted: Color @Composable get() = LocalSottoPalette.current.muted
    val Accent: Color @Composable get() = LocalSottoPalette.current.accent
    val AccentSoft: Color @Composable get() = LocalSottoPalette.current.accentSoft
    val Indigo: Color @Composable get() = LocalSottoPalette.current.indigo
    val Success: Color @Composable get() = LocalSottoPalette.current.success
    val Danger: Color @Composable get() = LocalSottoPalette.current.danger
}

private val SottoDarkScheme = darkColorScheme(
    primary = DarkPalette.accent,
    onPrimary = Color(0xFF111111),
    secondary = DarkPalette.indigo,
    onSecondary = DarkPalette.background,
    background = DarkPalette.background,
    onBackground = DarkPalette.foreground,
    surface = DarkPalette.surface,
    onSurface = DarkPalette.foreground,
    surfaceVariant = DarkPalette.surfaceElevated,
    onSurfaceVariant = DarkPalette.muted,
    outline = DarkPalette.border,
    error = DarkPalette.danger,
)

private val SottoLightScheme = lightColorScheme(
    primary = LightPalette.accent,
    onPrimary = Color(0xFFFFFFFF),
    secondary = LightPalette.indigo,
    onSecondary = Color(0xFFFFFFFF),
    background = LightPalette.background,
    onBackground = LightPalette.foreground,
    surface = LightPalette.surface,
    onSurface = LightPalette.foreground,
    surfaceVariant = LightPalette.surfaceElevated,
    onSurfaceVariant = LightPalette.muted,
    outline = LightPalette.border,
    error = LightPalette.danger,
)

@Composable
fun SottoTheme(
    themePreference: ThemePreference = ThemePreference.DARK,
    content: @Composable () -> Unit,
) {
    val dark = when (themePreference) {
        ThemePreference.DARK -> true
        ThemePreference.LIGHT -> false
        ThemePreference.SYSTEM -> isSystemInDarkTheme()
    }
    val palette = if (dark) DarkPalette else LightPalette
    val scheme = if (dark) SottoDarkScheme else SottoLightScheme

    CompositionLocalProvider(LocalSottoPalette provides palette) {
        MaterialTheme(
            colorScheme = scheme,
            content = content,
        )
    }
}

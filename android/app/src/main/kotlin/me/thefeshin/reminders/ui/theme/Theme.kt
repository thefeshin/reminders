package me.thefeshin.reminders.ui.theme

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import me.thefeshin.reminders.data.AppAppearance

@Immutable
data class WrExtendedColors(
    val canvas: Color,
    val card: Color,
    val raised: Color,
    val ink: Color,
    val muted: Color,
    val hairline: Color,
    val accent: Color,
    val onAccent: Color,
    val overdue: Color,
    val soon: Color,
    val success: Color,
    val isDark: Boolean
)

val LightWrColors = WrExtendedColors(
    canvas = Color(0xFFF4F6FA),
    card = Color(0xFFFFFFFF),
    raised = Color(0xFFEBEEF5),
    ink = Color(0xFF161B2E),
    muted = Color(0xFF5E6781),
    hairline = Color(0xFFDCE1EB),
    accent = Color(0xFF4C55D9),
    onAccent = Color(0xFFFFFFFF),
    overdue = Color(0xFFD93A45),
    soon = Color(0xFF087A70),
    success = Color(0xFF22975A),
    isDark = false
)

val DarkWrColors = WrExtendedColors(
    canvas = Color(0xFF0E1220),
    card = Color(0xFF171C2C),
    raised = Color(0xFF222839),
    ink = Color(0xFFE7EAF4),
    muted = Color(0xFF98A1B9),
    hairline = Color(0xFF2A3044),
    accent = Color(0xFF8D96FF),
    onAccent = Color(0xFF0E1220),
    overdue = Color(0xFFFF6B73),
    soon = Color(0xFF3CCFBE),
    success = Color(0xFF4CC38A),
    isDark = true
)

private val IndigoLightColorScheme = lightColorScheme(
    primary = LightWrColors.accent,
    onPrimary = LightWrColors.onAccent,
    primaryContainer = Color(0xFFE1E3FF),
    onPrimaryContainer = Color(0xFF1A206E),
    secondary = LightWrColors.soon,
    onSecondary = Color(0xFFFFFFFF),
    secondaryContainer = Color(0xFFD0F0EC),
    onSecondaryContainer = Color(0xFF033833),
    tertiary = LightWrColors.success,
    onTertiary = Color(0xFFFFFFFF),
    background = LightWrColors.canvas,
    onBackground = LightWrColors.ink,
    surface = LightWrColors.card,
    onSurface = LightWrColors.ink,
    surfaceVariant = LightWrColors.raised,
    onSurfaceVariant = LightWrColors.muted,
    surfaceContainerLowest = LightWrColors.card,
    surfaceContainerLow = LightWrColors.canvas,
    surfaceContainer = LightWrColors.card,
    surfaceContainerHigh = LightWrColors.raised,
    surfaceContainerHighest = LightWrColors.raised,
    outline = LightWrColors.hairline,
    outlineVariant = LightWrColors.hairline,
    error = LightWrColors.overdue,
    onError = Color(0xFFFFFFFF),
    errorContainer = Color(0xFFFFDAD9),
    onErrorContainer = Color(0xFF5C0C14)
)

private val IndigoDarkColorScheme = darkColorScheme(
    primary = DarkWrColors.accent,
    onPrimary = DarkWrColors.onAccent,
    primaryContainer = Color(0xFF282F6E),
    onPrimaryContainer = Color(0xFFE1E3FF),
    secondary = DarkWrColors.soon,
    onSecondary = DarkWrColors.onAccent,
    secondaryContainer = Color(0xFF113E3A),
    onSecondaryContainer = Color(0xFFAEF3EA),
    tertiary = DarkWrColors.success,
    onTertiary = DarkWrColors.onAccent,
    background = DarkWrColors.canvas,
    onBackground = DarkWrColors.ink,
    surface = DarkWrColors.card,
    onSurface = DarkWrColors.ink,
    surfaceVariant = DarkWrColors.raised,
    onSurfaceVariant = DarkWrColors.muted,
    surfaceContainerLowest = DarkWrColors.canvas,
    surfaceContainerLow = DarkWrColors.card,
    surfaceContainer = DarkWrColors.card,
    surfaceContainerHigh = DarkWrColors.raised,
    surfaceContainerHighest = DarkWrColors.raised,
    outline = DarkWrColors.hairline,
    outlineVariant = DarkWrColors.hairline,
    error = DarkWrColors.overdue,
    onError = DarkWrColors.onAccent,
    errorContainer = Color(0xFF5B171D),
    onErrorContainer = Color(0xFFFFD9DB)
)

private val WrTypography = Typography(
    displaySmall = TextStyle(
        fontFamily = FontFamily.Serif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 34.sp,
        lineHeight = 40.sp,
        letterSpacing = (-0.3).sp
    ),
    headlineSmall = TextStyle(
        fontFamily = FontFamily.Serif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 21.sp,
        lineHeight = 27.sp
    ),
    titleLarge = TextStyle(
        fontWeight = FontWeight.SemiBold,
        fontSize = 20.sp,
        lineHeight = 26.sp
    ),
    titleMedium = TextStyle(
        fontWeight = FontWeight.SemiBold,
        fontSize = 16.sp,
        lineHeight = 22.sp
    ),
    bodyLarge = TextStyle(
        fontWeight = FontWeight.Normal,
        fontSize = 16.sp,
        lineHeight = 22.sp
    ),
    bodyMedium = TextStyle(
        fontWeight = FontWeight.Normal,
        fontSize = 14.sp,
        lineHeight = 20.sp
    ),
    labelMedium = TextStyle(
        fontWeight = FontWeight.SemiBold,
        fontSize = 12.sp,
        lineHeight = 16.sp,
        letterSpacing = 1.4.sp
    )
)

val LocalWrColors = staticCompositionLocalOf { LightWrColors }

object WrTheme {
    val colors: WrExtendedColors
        @Composable
        @ReadOnlyComposable
        get() = LocalWrColors.current
}

val WrCardShape = RoundedCornerShape(22.dp)

@Composable
fun RemindersTheme(
    appearance: AppAppearance = AppAppearance.SYSTEM,
    content: @Composable () -> Unit
) {
    val darkTheme = when (appearance) {
        AppAppearance.SYSTEM -> isSystemInDarkTheme()
        AppAppearance.LIGHT -> false
        AppAppearance.DARK -> true
    }
    val extended = if (darkTheme) DarkWrColors else LightWrColors
    val colorScheme = if (darkTheme) IndigoDarkColorScheme else IndigoLightColorScheme

    CompositionLocalProvider(LocalWrColors provides extended) {
        MaterialTheme(
            colorScheme = colorScheme,
            typography = WrTypography,
            content = content
        )
    }
}

@Composable
fun WrCard(
    modifier: Modifier = Modifier,
    shape: Shape = WrCardShape,
    content: @Composable () -> Unit
) {
    val colors = WrTheme.colors
    Surface(
        modifier = modifier,
        shape = shape,
        color = colors.card,
        tonalElevation = 0.dp,
        shadowElevation = if (colors.isDark) 0.dp else 2.dp,
        border = if (colors.isDark) BorderStroke(0.5.dp, colors.hairline) else null,
        content = content
    )
}

package cn.youzifeile.chirp.ui

import android.app.UiModeManager
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.colorResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.youzifeile.chirp.R

@Immutable
internal data class AvatarSwatch(val fill: Color, val ink: Color)

private val defaultLightAvatarPalette = listOf(
    AvatarSwatch(Color(0xFFE4EBDE), Color(0xFF47603E)),
    AvatarSwatch(Color(0xFFEBE5DD), Color(0xFF77604A)),
    AvatarSwatch(Color(0xFFE5E7ED), Color(0xFF56617B)),
    AvatarSwatch(Color(0xFFECE3E2), Color(0xFF815A55)),
)

internal val LocalChirpAvatarPalette = staticCompositionLocalOf { defaultLightAvatarPalette }

private fun chirpAvatarPalette(dark: Boolean, contrast: Float): List<AvatarSwatch> {
    val emphasis = contrast.coerceIn(0f, 1f)
    val strongestInk = if (dark) Color.White else Color.Black
    fun swatch(lightFill: Long, lightInk: Long, darkFill: Long, darkInk: Long): AvatarSwatch {
        val fill = Color(if (dark) darkFill else lightFill)
        val baseInk = Color(if (dark) darkInk else lightInk)
        return AvatarSwatch(fill, lerp(baseInk, strongestInk, emphasis * .65f))
    }
    return listOf(
        swatch(0xFFE4EBDE, 0xFF47603E, 0xFF334530, 0xFFBDD0B2),
        swatch(0xFFEBE5DD, 0xFF77604A, 0xFF463C31, 0xFFD6C2AA),
        swatch(0xFFE5E7ED, 0xFF56617B, 0xFF363B4B, 0xFFBDC6DE),
        swatch(0xFFECE3E2, 0xFF815A55, 0xFF4A3534, 0xFFDCBDB7),
    )
}

// Material roles for the Chirp Together palette in Client/Branding/design-system/design-tokens.json,
// with optional Material You wallpaper harmonization toward Chirp forest green.
private fun chirpColors(
    dark: Boolean,
    canvas: Color,
    brand: Color,
    contrast: Float,
    dynamic: ColorScheme? = null,
): ColorScheme {
    fun tone(light: Long, night: Long) = Color(if (dark) night else light)
    val emphasis = contrast.coerceIn(0f, 1f)
    val strongestInk = if (dark) Color.White else Color.Black
    val baseInk = tone(0xFF1C3028, 0xFFEDF4EB)
    val baseMuted = tone(0xFF5C6D62, 0xFFAEC2B4)
    val card = tone(0xFFFFFFFF, 0xFF192A23)
    val subtle = tone(0xFFE8F0E7, 0xFF223A2E)
    val hero = tone(0xFFE2EEE2, 0xFF213C2D)
    val leaf = tone(0xFF47603E, 0xFFBDD0B2)
    val olive = tone(0xFFE4EBDE, 0xFF334530)
    val border = tone(0xFFD5DED3, 0xFF365044)

    fun blendAccent(chirpColor: Color, dynamicColor: Color?) =
        if (dynamicColor == null) chirpColor else lerp(dynamicColor, chirpColor, .34f)

    fun blendSurface(chirpColor: Color, dynamicColor: Color?) =
        if (dynamicColor == null) chirpColor else lerp(dynamicColor, chirpColor, .28f)

    val ink = lerp(blendSurface(baseInk, dynamic?.onSurface), strongestInk, emphasis)
    val muted = lerp(blendSurface(baseMuted, dynamic?.onSurfaceVariant), ink, emphasis)
    val accent = lerp(blendAccent(brand, dynamic?.primary), strongestInk, emphasis * .5f)
    val onAccent = dynamic?.onPrimary?.let { lerp(it, tone(0xFFFFFFFF, 0xFF123721), .25f) }
        ?: tone(0xFFFFFFFF, 0xFF123721)
    val resolvedCanvas = blendSurface(canvas, dynamic?.surface)

    return (dynamic ?: if (dark) darkColorScheme() else lightColorScheme()).copy(
        primary = accent,
        onPrimary = onAccent,
        primaryContainer = blendAccent(hero, dynamic?.primaryContainer),
        onPrimaryContainer = ink,
        secondary = muted,
        onSecondary = onAccent,
        secondaryContainer = blendSurface(subtle, dynamic?.secondaryContainer),
        onSecondaryContainer = ink,
        tertiary = blendAccent(leaf, dynamic?.tertiary),
        onTertiary = onAccent,
        tertiaryContainer = blendAccent(olive, dynamic?.tertiaryContainer),
        onTertiaryContainer = ink,
        background = resolvedCanvas,
        onBackground = ink,
        surface = resolvedCanvas,
        onSurface = ink,
        surfaceVariant = blendSurface(subtle, dynamic?.surfaceVariant),
        onSurfaceVariant = muted,
        surfaceTint = accent,
        surfaceContainerLowest = blendSurface(tone(0xFFFFFFFF, 0xFF0B1510), dynamic?.surfaceContainerLowest),
        surfaceContainerLow = blendSurface(card, dynamic?.surfaceContainerLow),
        surfaceContainer = blendSurface(subtle, dynamic?.surfaceContainer),
        surfaceContainerHigh = blendSurface(tone(0xFFE2EBE0, 0xFF294234), dynamic?.surfaceContainerHigh),
        surfaceContainerHighest = blendSurface(tone(0xFFDCE6DA, 0xFF324D3D), dynamic?.surfaceContainerHighest),
        surfaceDim = blendSurface(tone(0xFFD5DED3, 0xFF101B17), dynamic?.surfaceDim),
        surfaceBright = blendSurface(tone(0xFFFFFFFF, 0xFF354B3F), dynamic?.surfaceBright),
        outline = lerp(blendSurface(tone(0xFF728376, 0xFF8CA292), dynamic?.outline), ink, emphasis),
        outlineVariant = lerp(blendSurface(border, dynamic?.outlineVariant), muted, emphasis),
        inverseSurface = blendSurface(tone(0xFF192A23, 0xFFEDF4EB), dynamic?.inverseSurface),
        inverseOnSurface = blendSurface(tone(0xFFEDF4EB, 0xFF1C3028), dynamic?.inverseOnSurface),
        inversePrimary = blendAccent(tone(0xFFA9DAB5, 0xFF246448), dynamic?.inversePrimary),
        error = tone(0xFFAF403D, 0xFFFFB4A8),
        onError = tone(0xFFFFFFFF, 0xFF44211D),
        errorContainer = tone(0xFFFBE1DD, 0xFF42282B),
        onErrorContainer = tone(0xFF802B28, 0xFFFFD0C7),
        primaryFixed = Color(0xFFD2EBD6),
        primaryFixedDim = Color(0xFFA9DAB5),
        onPrimaryFixed = Color(0xFF123721),
        onPrimaryFixedVariant = Color(0xFF246448),
        secondaryFixed = Color(0xFFE2EBE0),
        secondaryFixedDim = Color(0xFFAEC2B4),
        onSecondaryFixed = Color(0xFF192A23),
        onSecondaryFixedVariant = Color(0xFF405549),
        tertiaryFixed = Color(0xFFE4EBDE),
        tertiaryFixedDim = Color(0xFFBDD0B2),
        onTertiaryFixed = Color(0xFF22321E),
        onTertiaryFixedVariant = Color(0xFF47603E),
    )
}

private val chirpShapes = Shapes(
    extraSmall = RoundedCornerShape(6.dp),
    small = RoundedCornerShape(10.dp),
    medium = RoundedCornerShape(14.dp),
    large = RoundedCornerShape(24.dp),
    extraLarge = RoundedCornerShape(32.dp),
)

private val chirpTypography = Typography().let { defaults ->
    defaults.copy(
        displaySmall = defaults.displaySmall.copy(
            fontWeight = FontWeight.SemiBold,
            letterSpacing = (-0.5).sp,
            fontFeatureSettings = "tnum",
        ),
        headlineLarge = defaults.headlineLarge.copy(
            fontWeight = FontWeight.SemiBold,
            letterSpacing = (-0.4).sp,
        ),
        headlineMedium = defaults.headlineMedium.copy(
            fontWeight = FontWeight.SemiBold,
            letterSpacing = (-0.25).sp,
        ),
        headlineSmall = defaults.headlineSmall.copy(
            fontWeight = FontWeight.SemiBold,
        ),
        titleLarge = defaults.titleLarge.copy(
            fontWeight = FontWeight.SemiBold,
        ),
        titleMedium = defaults.titleMedium.copy(
            fontWeight = FontWeight.Medium,
        ),
    )
}

@Composable
internal fun ChirpTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    dynamicColor: Boolean = false,
    content: @Composable () -> Unit,
) {
    val context = LocalContext.current
    val manager = context.getSystemService(UiModeManager::class.java)
    var contrast by remember(manager) { mutableFloatStateOf(manager.contrast) }
    DisposableEffect(context, manager) {
        val listener = UiModeManager.ContrastChangeListener { contrast = it }
        manager.addContrastChangeListener(context.mainExecutor, listener)
        contrast = manager.contrast
        onDispose { manager.removeContrastChangeListener(listener) }
    }
    val canvas = colorResource(if (darkTheme) R.color.chirp_canvas_dark else R.color.chirp_canvas_light)
    val brand = colorResource(if (darkTheme) R.color.chirp_accent_dark else R.color.chirp_accent_light)
    val dynamicScheme = remember(context, darkTheme, dynamicColor) {
        if (!dynamicColor) null
        else if (darkTheme) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
    }
    val colorScheme = remember(darkTheme, canvas, brand, contrast, dynamicScheme) {
        chirpColors(darkTheme, canvas, brand, contrast, dynamicScheme)
    }
    val avatars = remember(darkTheme, contrast) { chirpAvatarPalette(darkTheme, contrast) }
    CompositionLocalProvider(LocalChirpAvatarPalette provides avatars) {
        MaterialTheme(
            colorScheme = colorScheme,
            shapes = chirpShapes,
            typography = chirpTypography,
            content = content,
        )
    }
}

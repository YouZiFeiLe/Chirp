package cn.youzifeile.chirp.ui

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.provider.Settings
import android.view.HapticFeedbackConstants
import android.view.View
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.DrawableRes
import androidx.annotation.StringRes
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.TopAppBarScrollBehavior
import androidx.compose.material3.adaptive.currentWindowAdaptiveInfoV2
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asComposePath
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.core.net.toUri
import androidx.graphics.shapes.CornerRounding
import androidx.graphics.shapes.RoundedPolygon
import androidx.graphics.shapes.star
import androidx.graphics.shapes.toPath
import androidx.lifecycle.withResumed
import androidx.window.core.layout.WindowSizeClass
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.ClientFailure
import cn.youzifeile.chirp.data.LogEvent
import cn.youzifeile.chirp.data.LogOutcome
import cn.youzifeile.chirp.data.Profile

internal fun View.chirpHaptic(confirm: Boolean = false) {
    performHapticFeedback(if (confirm) HapticFeedbackConstants.CONFIRM else HapticFeedbackConstants.CLOCK_TICK)
}

@Composable
internal fun Glyph(@DrawableRes icon: Int, modifier: Modifier = Modifier,
    label: String? = null, tint: Color = LocalContentColor.current) {
    Icon(painterResource(icon), label, modifier.size(24.dp), tint)
}

@Composable
internal fun StatusPill(
    text: String,
    tone: ChirpTone,
    modifier: Modifier = Modifier,
    @DrawableRes icon: Int? = null,
    maxLines: Int = 1,
    emphasize: Boolean = false,
) {
    val swatch = LocalChirpTones.current[tone]
    val highContrast = LocalChirpPalette.current.highContrast
    Surface(
        modifier = modifier,
        shape = if (maxLines == 1) CircleShape else RoundedCornerShape(12.dp),
        color = swatch.container,
        contentColor = swatch.ink,
        border = if (highContrast) BorderStroke(0.75.dp, swatch.border) else null,
    ) {
        Row(
            Modifier.padding(horizontal = 9.dp, vertical = 3.5.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (icon != null) Glyph(icon, Modifier.size(13.dp), tint = swatch.ink)
            Text(
                text,
                style = MaterialTheme.typography.labelMedium.copy(fontFeatureSettings = "tnum"),
                fontWeight = if (emphasize) FontWeight.Bold else FontWeight.Medium,
                maxLines = maxLines,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@DrawableRes
internal fun platformIconRes(platform: String?): Int? = when (platform) {
    "windows" -> R.drawable.ic_platform_windows
    "macos" -> R.drawable.ic_platform_desktop
    "android" -> R.drawable.ic_platform_android
    "ios" -> R.drawable.ic_platform_ios
    else -> null
}

@Composable
internal fun platformLabel(platform: String?): String = when (platform) {
    "android" -> "Android"
    "windows" -> "Windows"
    "macos" -> "macOS"
    "ios" -> "iOS"
    else -> stringResource(R.string.unknown_platform)
}

@Composable
internal fun PlatformBadge(
    platform: String?,
    modifier: Modifier = Modifier,
    showText: Boolean = false,
    subtle: Boolean = false,
) {
    val label = platformLabel(platform)
    val mark = platformIconRes(platform)
    if (subtle && !showText) {
        val tint = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = .72f)
        if (mark != null) {
            Glyph(mark, modifier.size(16.dp), label = label, tint = tint)
        } else {
            Box(modifier.size(16.dp).clearAndSetSemantics { contentDescription = label }, contentAlignment = Alignment.Center) {
                Text("?", style = MaterialTheme.typography.labelSmall, color = tint, fontWeight = FontWeight.SemiBold)
            }
        }
        return
    }
    val swatch = if (showText) LocalChirpTones.current.blue else LocalChirpTones.current.neutral
    Surface(
        modifier = modifier,
        shape = CircleShape,
        color = swatch.container,
        contentColor = swatch.ink,
    ) {
        Row(
            Modifier.padding(horizontal = if (showText) 9.dp else 5.dp, vertical = 3.5.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (mark != null) {
                Glyph(mark, Modifier.size(if (showText) 14.dp else 16.dp), label = if (showText) null else label, tint = swatch.ink)
            } else if (!showText) {
                Box(Modifier.size(16.dp).clearAndSetSemantics { contentDescription = label }, contentAlignment = Alignment.Center) {
                    Text("?", style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.SemiBold)
                }
            }
            if (showText) {
                Text(label, style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.Medium, maxLines = 1)
            }
        }
    }
}

@Composable
internal fun SectionHeading(title: String, trailing: String? = null) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp), horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f).semantics { heading() }, style = MaterialTheme.typography.titleMedium,
            fontWeight = FontWeight.SemiBold)
        if (trailing != null) {
            StatusPill(trailing, ChirpTone.Neutral)
        }
    }
}

@Composable
internal fun Note(@DrawableRes icon: Int, text: String, modifier: Modifier = Modifier,
    color: Color = MaterialTheme.colorScheme.onSurfaceVariant) {
    Row(modifier.semantics(mergeDescendants = true) {}, horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Glyph(icon, Modifier.size(17.dp), tint = color)
        Text(text, style = MaterialTheme.typography.bodyMedium, color = color)
    }
}

@Composable
internal fun Notice(text: String, modifier: Modifier = Modifier, @DrawableRes icon: Int = R.drawable.ic_notice,
    isError: Boolean = false) {
    val scheme = MaterialTheme.colorScheme
    val tones = LocalChirpTones.current
    val highContrast = LocalChirpPalette.current.highContrast
    val border = if (isError) tones.rose.border else tones.amber.border
    Surface(
        modifier.fillMaxWidth(),
        shape = MaterialTheme.shapes.medium,
        color = if (isError) scheme.errorContainer else scheme.tertiaryContainer,
        border = if (highContrast) BorderStroke(1.dp, border) else null,
    ) {
        Note(icon, text, Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
            color = if (isError) scheme.onErrorContainer else scheme.onTertiaryContainer)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun EmptyState(title: String, detail: String, gull: GullPose) {
    val compact = WindowInsets.isImeVisible
    Column(Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = if (compact) 16.dp else 28.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        GullIllustration(gull, size = if (compact) 96.dp else 120.dp)
        Text(title, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleLarge, textAlign = TextAlign.Center)
        Text(detail, Modifier.widthIn(max = 320.dp), style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
    }
}

private fun avatarSwatchIndex(identity: String, count: Int): Int {
    val raw = identity.take(2).toIntOrNull(16) ?: identity.hashCode()
    return Math.floorMod(raw, count.coerceAtLeast(1))
}

@Composable
internal fun Avatar(
    identity: String,
    name: String,
    profile: Profile?,
    load: (suspend (Profile) -> android.graphics.Bitmap?)?,
    size: Dp,
    speaking: Boolean = false,
    padded: Boolean = true,
) {
    val palette = LocalChirpAvatarPalette.current
    val index = remember(identity, palette.size) { avatarSwatchIndex(identity, palette.size) }
    val swatch = palette[index]
    val liveRing = LocalChirpTones.current.mint.ink
    val bitmap = androidx.compose.runtime.key(profile?.id, profile?.avatarRevision) {
        produceState<android.graphics.Bitmap?>(null) {
            if (profile?.avatarRevision != null && load != null) try { value = load(profile) }
            catch (e: kotlinx.coroutines.CancellationException) { throw e }
            catch (_: Exception) { value = null }
        }.value
    }
    val mark = remember(name) {
        if (name.isEmpty()) "?" else String(Character.toChars(name.codePointAt(0))).uppercase()
    }
    val speakingProgress by animateFloatAsState(
        targetValue = if (speaking) 1f else 0f,
        animationSpec = spring(dampingRatio = .68f, stiffness = Spring.StiffnessMediumLow),
        label = "Avatar speaking halo",
    )
    val textStyle = portraitLetterStyle(size)
    val haloModifier = if (!padded) Modifier else Modifier
        .drawWithCache {
            val radius = this.size.minDimension * .5f
            val scallop = RoundedPolygon.star(
                numVerticesPerRadius = 12,
                radius = radius,
                innerRadius = radius * .90f,
                rounding = CornerRounding(radius * .22f),
                centerX = this.size.width * .5f,
                centerY = this.size.height * .5f,
            ).toPath().asComposePath()
            val ringRadius = (radius - 2.dp.toPx()).coerceAtLeast(0f)
            val ringStroke = Stroke(width = 2.25.dp.toPx())
            onDrawBehind {
                if (speakingProgress > .01f) {
                    scale(scale = .88f + .12f * speakingProgress) {
                        drawPath(scallop, liveRing.copy(alpha = .22f * speakingProgress))
                    }
                    drawCircle(liveRing.copy(alpha = speakingProgress), ringRadius, style = ringStroke)
                }
            }
        }
        .padding(5.dp)

    Box(
        haloModifier
            .size(size)
            .clip(CircleShape)
            .background(swatch.fill)
            .border(.75.dp, swatch.ink.copy(alpha = .16f), CircleShape)
            .clearAndSetSemantics {},
        contentAlignment = Alignment.Center,
    ) {
        val portrait = bitmap
        if (portrait != null) Image(portrait.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        else Text(mark, color = swatch.ink, style = textStyle)
    }
}

@Composable
internal fun AvatarStack(
    members: List<Pair<String, String>>,
    profiles: Map<String, Profile>,
    load: (suspend (Profile) -> android.graphics.Bitmap?)?,
    cutoutColor: Color,
) {
    if (members.isEmpty()) return
    val avatarSize = 26.dp
    val visible = members.take(4)
    val overflow = members.size - visible.size
    Row(
        modifier = Modifier.clearAndSetSemantics {},
        horizontalArrangement = Arrangement.spacedBy((-7).dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        visible.forEach { (id, name) ->
            Box(Modifier.background(cutoutColor, CircleShape).padding(1.75.dp)) {
                Avatar(id, name, profiles[id], load, size = avatarSize, padded = false)
            }
        }
        if (overflow > 0) {
            Box(Modifier.background(cutoutColor, CircleShape).padding(1.75.dp)) {
                Surface(
                    shape = CircleShape,
                    color = MaterialTheme.colorScheme.secondaryContainer,
                    contentColor = MaterialTheme.colorScheme.onSecondaryContainer,
                ) {
                    Box(Modifier.heightIn(min = avatarSize).padding(horizontal = 7.dp), contentAlignment = Alignment.Center) {
                        Text("+$overflow", style = MaterialTheme.typography.labelSmall.copy(
                            fontWeight = FontWeight.SemiBold, fontFeatureSettings = "tnum"))
                    }
                }
            }
        }
    }
}

@Composable
internal fun ChirpAppIcon(size: Dp = 36.dp) {
    // Both assets are the full-color gull. The splash vector includes Android's 54 dp safe inset on each side.
    if (size <= 48.dp) {
        Image(painterResource(R.drawable.ic_chirp_avatar), null, Modifier.size(size))
    } else {
        Box(Modifier.size(size), contentAlignment = Alignment.Center) {
            Image(painterResource(R.drawable.ic_chirp_splash), null, Modifier.requiredSize(size * (288f / 180f)))
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ScreenBar(
    title: String,
    onBack: (() -> Unit)? = null,
    brand: Boolean = false,
    scrollBehavior: TopAppBarScrollBehavior? = null,
    containerColor: Color = MaterialTheme.colorScheme.surface,
    subtitle: String? = null,
    backEnabled: Boolean = true,
    largeTitle: Boolean = false,
    actions: @Composable () -> Unit = {},
) {
    if (largeTitle && onBack == null && !brand) {
        Surface(color = containerColor) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .statusBarsPadding()
                    .padding(start = 20.dp, end = 12.dp, top = 14.dp, bottom = 8.dp)
                    // Align title-only tabs with tabs that have a trailing action.
                    .heightIn(min = 48.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        title,
                        Modifier.semantics { heading() },
                        style = MaterialTheme.typography.headlineMedium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (subtitle != null) {
                        Text(
                            subtitle,
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically) { actions() }
            }
        }
        return
    }
    val titleContent: @Composable () -> Unit = {
        if (brand) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            ChirpAppIcon()
            Text(stringResource(R.string.app_name), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
        } else if (title.isNotEmpty()) Column {
            Text(title, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleLarge,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (subtitle != null) Text(subtitle, style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
    val navigation: @Composable () -> Unit = {
        if (onBack != null) IconButton(onBack, enabled = backEnabled) { Glyph(R.drawable.ic_back, label = stringResource(R.string.back)) }
    }
    TopAppBar(titleContent, navigationIcon = navigation, actions = { actions() }, scrollBehavior = scrollBehavior,
        colors = TopAppBarDefaults.topAppBarColors(
            containerColor = containerColor,
            scrolledContainerColor = MaterialTheme.colorScheme.surfaceContainerLow,
        ),
        expandedHeight = if (compactWindowHeight()) 48.dp else TopAppBarDefaults.TopAppBarExpandedHeight)
}

@OptIn(androidx.compose.material3.adaptive.ExperimentalMaterial3AdaptiveApi::class)
@Composable
internal fun compactWindowHeight(): Boolean = !currentWindowAdaptiveInfoV2().windowSizeClass
    .isHeightAtLeastBreakpoint(WindowSizeClass.HEIGHT_DP_MEDIUM_LOWER_BOUND)

/** The thumb, fill and outline follow the same progress, even when toggled mid-animation. */
@Composable
internal fun ChirpSwitch(checked: Boolean, enabled: Boolean) {
    val colors = MaterialTheme.colorScheme
    val palette = LocalChirpPalette.current
    val progress by animateFloatAsState(if (checked) 1f else 0f, tween(180), label = "Switch")
    Box(
        Modifier
            .alpha(if (enabled) 1f else .42f)
            .size(width = 46.dp, height = 28.dp)
            .clip(CircleShape)
            .drawWithCache {
                val inset = 1.dp.toPx()
                val start = Offset(inset, inset)
                val inner = Size(size.width - 2 * inset, size.height - 2 * inset)
                val radius = CornerRadius(inner.height / 2)
                onDrawBehind {
                    val fraction = progress
                    drawRect(lerp(colors.outline, colors.primary, fraction))
                    drawRoundRect(lerp(palette.switchTrackOff, colors.primary, fraction), start, inner, radius)
                }
            },
        contentAlignment = Alignment.CenterStart,
    ) {
        Box(
            Modifier
                .offset { IntOffset((3.dp + 18.dp * progress).roundToPx(), 0) }
                .size(22.dp)
                .shadow(2.dp, CircleShape, ambientColor = palette.shadowColor.copy(alpha = .24f),
                    spotColor = palette.shadowColor.copy(alpha = .32f))
                .drawBehind { drawCircle(lerp(palette.switchThumb, colors.onPrimary, progress)) },
        )
    }
}

/** Refined pill-track slider with a crisp circular thumb and no industrial end stop-dot. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ChirpSlider(
    state: SliderState,
    onValueChange: (Float) -> Unit,
    modifier: Modifier,
    enabled: Boolean = true,
) {
    val colors = MaterialTheme.colorScheme
    val palette = LocalChirpPalette.current
    val activeTrack = if (enabled) colors.primary else colors.onSurface.copy(alpha = .28f)
    val inactiveTrack = colors.surfaceContainerHighest
    val thumbBorder = if (enabled) colors.primary else colors.onSurfaceVariant.copy(alpha = .4f)
    val thumbFill = if (palette.dark) Color(0xFFF3F7FC) else Color.White
    Slider(
        state = state,
        onValueChange = onValueChange,
        modifier = modifier,
        enabled = enabled,
        thumb = {
            Box(
                Modifier
                    .size(22.dp)
                    .shadow(3.dp, CircleShape, ambientColor = palette.shadowColor.copy(alpha = .24f),
                        spotColor = palette.shadowColor.copy(alpha = .35f))
                    .background(thumbFill, CircleShape)
                    .border(2.5.dp, thumbBorder, CircleShape),
            )
        },
        track = { sliderState ->
            val range = (sliderState.trackRange.endInclusive - sliderState.trackRange.start).coerceAtLeast(1e-5f)
            val fraction = ((sliderState.value - sliderState.trackRange.start) / range).coerceIn(0f, 1f)
            androidx.compose.foundation.Canvas(
                Modifier
                    .fillMaxWidth()
                    .height(6.dp),
            ) {
                val radius = CornerRadius(size.height * .5f)
                drawRoundRect(color = inactiveTrack, cornerRadius = radius)
                val fillWidth = (size.width * fraction).coerceAtLeast(if (fraction > 0f) size.height else 0f)
                if (fillWidth > 0f) {
                    drawRoundRect(
                        color = activeTrack,
                        topLeft = Offset.Zero,
                        size = Size(fillWidth, size.height),
                        cornerRadius = radius,
                    )
                }
            }
        },
    )
}

@Composable
internal fun SettingIcon(
    @DrawableRes icon: Int,
    tone: ChirpTone,
    destructive: Boolean = false,
    enabled: Boolean = true,
) {
    val colors = MaterialTheme.colorScheme
    val tones = LocalChirpTones.current
    val swatch = if (destructive) tones.rose else tones[tone]
    Surface(
        modifier = Modifier.size(42.dp),
        shape = RoundedCornerShape(11.dp),
        color = if (enabled) swatch.container else colors.surfaceContainer,
        contentColor = if (enabled) swatch.ink else colors.onSurface.copy(alpha = .38f),
    ) {
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Glyph(icon, Modifier.size(20.dp))
        }
    }
}

@Composable
private fun portraitLetterStyle(size: Dp): TextStyle = with(MaterialTheme.typography) {
    when {
        size < 32.dp -> labelMedium
        size < 40.dp -> titleSmall
        size < 48.dp -> titleMedium
        size < 58.dp -> titleLarge
        size < 74.dp -> headlineSmall
        size < 84.dp -> headlineMedium
        else -> headlineLarge
    }.copy(fontWeight = FontWeight.SemiBold)
}

@Composable
internal fun SavedPortrait(
    identity: String,
    name: String,
    png: ByteArray?,
    size: Dp,
) {
    val palette = LocalChirpAvatarPalette.current
    val index = remember(identity, palette.size) { avatarSwatchIndex(identity, palette.size) }
    val swatch = palette[index]
    val bitmap = produceState<android.graphics.Bitmap?>(null, identity, png) {
        value = if (png == null) null else kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default) {
            cn.youzifeile.chirp.media.PreparedAvatar.decodeStored(png)
        }
    }.value
    val mark = remember(name) {
        if (name.isEmpty()) "?" else String(Character.toChars(name.codePointAt(0))).uppercase()
    }
    val textStyle = portraitLetterStyle(size)
    Box(
        Modifier
            .size(size)
            .clip(CircleShape)
            .background(swatch.fill)
            .clearAndSetSemantics {},
        contentAlignment = Alignment.Center,
    ) {
        if (bitmap != null) Image(bitmap.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        else Text(mark, color = swatch.ink, style = textStyle)
    }
}

@Composable
private fun SettingArtwork(pose: GullPose, enabled: Boolean, tone: ChirpTone) {
    val tint = LocalChirpTones.current[tone].container
    Box(
        Modifier.size(42.dp).background(tint.copy(alpha = if (enabled) .68f else .32f), RoundedCornerShape(13.dp)),
        contentAlignment = Alignment.Center,
    ) {
        GullIllustration(pose, size = 39.dp, modifier = Modifier.alpha(if (enabled) 1f else .52f))
    }
}

@Composable
internal fun SettingSwitchRow(
    title: String,
    checked: Boolean,
    change: (Boolean) -> Unit,
    supporting: String,
    gull: GullPose,
    enabled: Boolean = true,
    tone: ChirpTone = ChirpTone.Blue,
    titleWeight: FontWeight = FontWeight.SemiBold,
) {
    val view = LocalView.current
    val colors = MaterialTheme.colorScheme
    val disabledInk = colors.onSurface.copy(alpha = .38f)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 58.dp)
            .toggleable(checked, enabled = enabled, role = Role.Switch) {
                view.chirpHaptic()
                change(it)
            }
            .padding(horizontal = 16.dp, vertical = LocalSettingRowPadding.current),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        SettingArtwork(gull, enabled, tone)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(
                title,
                style = MaterialTheme.typography.titleMedium,
                fontWeight = titleWeight,
                color = if (enabled) colors.onSurface else disabledInk,
            )
            Text(
                supporting,
                style = MaterialTheme.typography.bodySmall,
                color = if (enabled) colors.onSurfaceVariant else disabledInk,
            )
        }
        ChirpSwitch(checked = checked, enabled = enabled)
    }
}

@Composable
@OptIn(ExperimentalLayoutApi::class)
internal fun SettingRow(
    @DrawableRes icon: Int,
    title: String,
    supporting: String? = null,
    onClick: (() -> Unit)? = null,
    enabled: Boolean = true,
    expanded: Boolean? = null,
    destructive: Boolean = false,
    supportingColor: Color = MaterialTheme.colorScheme.onSurfaceVariant,
    onClickLabel: String? = null,
    supportingSelectable: Boolean = false,
    fullColor: Boolean = false,
    supportingStyle: TextStyle = MaterialTheme.typography.bodySmall,
    tone: ChirpTone = ChirpTone.Blue,
    avatar: (@Composable () -> Unit)? = null,
    gull: GullPose? = null,
    value: String? = null,
    valueColor: Color = supportingColor,
    valueBesideTitle: Boolean = false,
    @DrawableRes navigationIcon: Int = R.drawable.ic_chevron,
    titleWeight: FontWeight? = null,
    action: (@Composable () -> Unit)? = null,
) {
    val colors = MaterialTheme.colorScheme
    val disabledInk = colors.onSurface.copy(alpha = .38f)
    val titleColor = if (destructive) colors.error else colors.onSurface
    // Help text can be the only explanation for a disabled action.
    val detailColor = if (enabled) supportingColor else colors.onSurfaceVariant
    val expansionState = expanded?.let {
        stringResource(if (it) R.string.settings_expanded else R.string.settings_collapsed)
    }
    val base = Modifier.fillMaxWidth().heightIn(min = 58.dp)
    val clickableRow = if (onClick == null) base else base.clickable(
        enabled = enabled, role = Role.Button, onClickLabel = onClickLabel, onClick = onClick,
    )
    Row(
        modifier = (if (expansionState == null) clickableRow else clickableRow.semantics { stateDescription = expansionState })
            .padding(horizontal = 16.dp, vertical = LocalSettingRowPadding.current),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (avatar != null) avatar()
        else if (gull != null) SettingArtwork(gull, enabled, if (destructive) ChirpTone.Rose else tone)
        else if (fullColor) Image(painterResource(icon), null, Modifier.size(42.dp))
        else SettingIcon(icon, tone, destructive, enabled)
        val labels: @Composable ColumnScope.() -> Unit = {
            val ink = if (enabled) titleColor else disabledInk
            if (valueBesideTitle && value != null) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(title, Modifier.weight(1f), style = MaterialTheme.typography.titleMedium,
                        fontWeight = titleWeight, color = ink)
                    Text(value, style = MaterialTheme.typography.labelLarge, color = if (enabled) valueColor else disabledInk,
                        modifier = Modifier.widthIn(max = 148.dp))
                }
            } else Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = titleWeight, color = ink)
            if (supporting != null) {
                val detail: @Composable () -> Unit = {
                    Text(supporting, if (valueBesideTitle) Modifier.fillMaxWidth() else Modifier,
                        style = supportingStyle, color = detailColor)
                }
                if (supportingSelectable) SelectionContainer(content = detail) else detail()
            }
        }
        val spacing = Arrangement.spacedBy(2.dp)
        if (action == null) Column(Modifier.weight(1f), verticalArrangement = spacing, content = labels)
        else FlowRow(Modifier.weight(1f), horizontalArrangement = Arrangement.SpaceBetween,
            verticalArrangement = spacing, itemVerticalAlignment = Alignment.CenterVertically) {
            // Move the action below the labels before either side has to wrap or truncate.
            Column(Modifier.padding(end = 12.dp), verticalArrangement = spacing, content = labels)
            action()
        }
        if (!valueBesideTitle && value != null) {
            Text(value, style = MaterialTheme.typography.bodyMedium, color = if (enabled) valueColor else disabledInk,
                maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.widthIn(max = 148.dp))
        }
        if (onClick != null && enabled && action == null) {
            val chevronTint = colors.onSurfaceVariant.copy(alpha = .72f)
            if (expanded == null) Glyph(navigationIcon, Modifier.size(16.dp), tint = chevronTint)
            else DisclosureArrow(expanded, tint = chevronTint)
        }
    }
}

@Composable
internal fun RadioSetting(
    label: String, selected: Boolean, onSelect: () -> Unit, enabled: Boolean = true, supporting: String? = null,
) {
    val view = LocalView.current
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp))
        .selectable(selected, enabled = enabled, role = Role.RadioButton) {
            view.chirpHaptic()
            onSelect()
        }
        .heightIn(min = 48.dp).padding(horizontal = 16.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
        RadioButton(selected, onClick = null, enabled = enabled)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(label, style = MaterialTheme.typography.bodyLarge,
                color = if (enabled) LocalContentColor.current else MaterialTheme.colorScheme.onSurface.copy(alpha = .38f))
            if (supporting != null) Text(supporting, style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
internal fun ErrorNote(code: String) = ErrorNote(ClientFailure(code))

@Composable
internal fun ErrorNote(failure: ClientFailure) {
    SelectionContainer {
        Notice(errorMessage(failure), Modifier.semantics { liveRegion = LiveRegionMode.Polite }, isError = true)
    }
    if (failure.code == "MICROPHONE_PERMISSION") MicrophoneSettingsButton()
}

private fun android.content.Context.openChirpSettings(): Boolean =
    trySettings(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, "package:$packageName".toUri()))

private fun android.content.Context.trySettings(intent: Intent): Boolean = try {
    startActivity(intent)
    true
} catch (_: android.content.ActivityNotFoundException) {
    false
} catch (_: SecurityException) {
    false
}

@Composable
internal fun microphoneAllowed(): Boolean {
    val context = androidx.compose.ui.platform.LocalContext.current
    fun granted() = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    var allowed by remember(context) { mutableStateOf(granted()) }
    androidx.lifecycle.compose.LifecycleResumeEffect(context) {
        allowed = granted()
        onPauseOrDispose { }
    }
    return allowed
}

@Composable
private fun MicrophoneInputHelp(dismiss: () -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    var unavailable by remember { mutableStateOf(false) }
    val title = stringResource(R.string.microphone_access)
    val help: @Composable ColumnScope.() -> Unit = {
        if (unavailable) Text(stringResource(R.string.privacy_settings_unavailable))
        Text(stringResource(R.string.mic_access_hint))
        Note(R.drawable.ic_headphones, stringResource(R.string.listen_without_microphone))
    }
    if (unavailable) {
        ReadOnlyDialog(title, dismiss, R.drawable.ic_mic_off, body = help)
    } else Decision(title, stringResource(R.string.open_privacy_settings), dismiss, {
        if (context.trySettings(Intent(Settings.ACTION_PRIVACY_SETTINGS))) dismiss() else unavailable = true
    }, icon = R.drawable.ic_mic_off, dismissLabel = stringResource(R.string.close), description = help)
}

@Composable
internal fun MicrophoneSettingsDialog(dismiss: () -> Unit, allowed: Boolean = microphoneAllowed()) {
    if (allowed) {
        MicrophoneInputHelp(dismiss)
        return
    }
    val context = androidx.compose.ui.platform.LocalContext.current
    var unavailable by remember { mutableStateOf(false) }
    if (unavailable) {
        PermissionDialog(ChirpPermission.Microphone, PermissionPrompt.Unavailable, dismiss, confirm = dismiss)
    } else Decision(stringResource(R.string.microphone_access), stringResource(R.string.permission_settings), dismiss, {
        if (context.openChirpSettings()) dismiss() else unavailable = true
    }, icon = R.drawable.ic_mic_off, dismissLabel = stringResource(R.string.close)) {
        Text(stringResource(R.string.permission_mic_settings_detail))
        Note(R.drawable.ic_headphones, stringResource(R.string.listen_without_microphone))
    }
}

@Composable
internal fun MicrophoneSettingsButton() {
    if (microphoneAllowed()) {
        var help by remember { mutableStateOf(false) }
        TextButton({ help = true }) { Text(stringResource(R.string.mic_input_help)) }
        if (help) MicrophoneInputHelp { help = false }
        return
    }
    val context = androidx.compose.ui.platform.LocalContext.current
    var unavailable by remember { mutableStateOf(false) }
    if (unavailable) ManualPermissionSteps(ChirpPermission.Microphone)
    else TextButton({ unavailable = !context.openChirpSettings() }) { Text(stringResource(R.string.permission_settings)) }
}

@Composable
internal fun errorMessage(failure: ClientFailure): String {
    val resources = androidx.compose.ui.platform.LocalResources.current
    val messages = remember(resources, androidx.compose.ui.platform.LocalConfiguration.current) {
        resources.getStringArray(R.array.client_error_messages).associate { it.substringBefore('=') to it.substringAfter('=') }
    }
    val message = messages[failure.code] ?: messages.getValue("CLIENT_UNEXPECTED")
    return failure.leftRoom?.let { message + "\n" + stringResource(R.string.rejoin_manually, it) } ?: message
}

@Composable
internal fun rememberPermission(
    activity: ComponentActivity,
    request: ChirpPermission,
    onRetryableDenial: () -> Unit = {},
    importPhoto: (() -> Unit)? = null,
    onGranted: () -> Unit,
): () -> Unit {
    val operation = when (request) {
        ChirpPermission.Microphone -> LogEvent.permissionMicrophone
        ChirpPermission.Camera -> LogEvent.permissionCamera
        ChirpPermission.LocalNetwork -> LogEvent.permissionNetwork
    }
    val permission = request.value
    var prompt by remember(activity, permission) { mutableStateOf<PermissionPrompt?>(null) }
    // Never transfer a permission result to a new request, entry or restored activity.
    // A grant may arrive while the system prompt still owns the foreground.
    var pending by remember(activity, permission) { mutableStateOf<(() -> Unit)?>(null) }
    var approved by remember(activity, permission) { mutableStateOf<(() -> Unit)?>(null) }
    fun allowed() = ContextCompat.checkSelfPermission(activity, permission) == PackageManager.PERMISSION_GRANTED
    approved?.let { run ->
        LaunchedEffect(run) {
            activity.lifecycle.withResumed {
                approved = null
                if (!activity.isFinishing && allowed()) run()
            }
        }
    }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { allowed ->
        val continuation = pending ?: return@rememberLauncherForActivityResult
        pending = null
        operation.record(if (allowed) LogOutcome.succeeded else LogOutcome.cancelled)
        if (allowed) approved = continuation
        else if (!activity.shouldShowRequestPermissionRationale(permission)) prompt = PermissionPrompt.Settings
        else onRetryableDenial()
    }
    fun launch() {
        val continuation = pending ?: return
        if (allowed()) {
            pending = null
            return continuation()
        }
        operation.record(LogOutcome.started)
        try { launcher.launch(permission) }
        catch (_: Exception) {
            pending = null
            operation.record(LogOutcome.failed)
            prompt = PermissionPrompt.Settings
        }
    }
    val action: () -> Unit = {
        when {
            prompt != null || pending != null || approved != null -> Unit
            allowed() -> onGranted()
            else -> {
                // Capture the original tap even if an explanation precedes the
                // system dialog. Recomposition cannot replace its target.
                pending = onGranted
                if (activity.shouldShowRequestPermissionRationale(permission)) prompt = PermissionPrompt.Rationale
                else launch()
            }
        }
    }
    prompt?.let { current ->
        val close = { pending = null; prompt = null }
        PermissionDialog(request, current, dismiss = close, importPhoto = importPhoto?.let { choose ->
            { close(); choose() }
        }) {
            if (prompt != current) return@PermissionDialog
            prompt = null
            when (current) {
                PermissionPrompt.Rationale -> launch()
                PermissionPrompt.Settings -> if (!activity.openChirpSettings()) prompt = PermissionPrompt.Unavailable
                PermissionPrompt.Unavailable -> Unit
            }
        }
    }
    return action
}

@Composable
private fun ManualPermissionSteps(request: ChirpPermission) {
    val action = when (request) {
        ChirpPermission.Microphone -> R.string.manual_mic
        ChirpPermission.Camera -> R.string.manual_camera
        ChirpPermission.LocalNetwork -> R.string.manual_network
    }
    val colors = MaterialTheme.colorScheme
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        listOf(R.string.permission_manual_path, action).forEachIndexed { step, label ->
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(24.dp).background(colors.primaryContainer, CircleShape), contentAlignment = Alignment.Center) {
                    Text((step + 1).toString(), color = colors.onPrimaryContainer,
                        style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
                }
                Text(stringResource(label), color = colors.onSurface, style = MaterialTheme.typography.bodyMedium)
            }
        }
        if (request != ChirpPermission.Camera) Detail(stringResource(
            if (request == ChirpPermission.Microphone) R.string.manual_mic_return else R.string.manual_network_return))
    }
}

@Composable
internal fun PermissionDialog(
    request: ChirpPermission, prompt: PermissionPrompt, dismiss: () -> Unit,
    importPhoto: (() -> Unit)? = null, confirm: () -> Unit,
) {
    val title = when (prompt) {
        PermissionPrompt.Unavailable -> R.string.settings_unavailable
        PermissionPrompt.Rationale -> request.title
        PermissionPrompt.Settings -> when (request) {
            ChirpPermission.Microphone -> R.string.permission_mic_disabled
            ChirpPermission.Camera -> R.string.permission_camera_disabled
            ChirpPermission.LocalNetwork -> R.string.permission_network_disabled
        }
    }
    val offerImage = request == ChirpPermission.Camera && importPhoto != null
    val imageFirst = offerImage && prompt == PermissionPrompt.Unavailable
    ChirpDialog(
        onDismissRequest = dismiss,
        icon = request.icon,
        title = { Text(stringResource(title)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (prompt == PermissionPrompt.Unavailable) {
                    ManualPermissionSteps(request)
                } else {
                    Text(stringResource(if (prompt == PermissionPrompt.Rationale) request.rationale else request.settingsHelp))
                }
                if (importPhoto != null && offerImage && !imageFirst) {
                    ChirpSoftButton(importPhoto, Modifier.fillMaxWidth()) {
                        Glyph(R.drawable.ic_image, Modifier.size(19.dp))
                        Text(stringResource(R.string.pair_choose_image), Modifier.padding(start = 8.dp))
                    }
                }
            }
        },
        confirmButton = {
            if (imageFirst) {
                Button(onClick = checkNotNull(importPhoto)) {
                    Glyph(R.drawable.ic_image, Modifier.size(18.dp))
                    Text(stringResource(R.string.pair_choose_image), Modifier.padding(start = 8.dp))
                }
            } else Button(onClick = confirm) {
                Text(stringResource(when (prompt) {
                    PermissionPrompt.Unavailable -> R.string.close
                    PermissionPrompt.Settings -> R.string.permission_settings
                    PermissionPrompt.Rationale -> R.string.continue_label
                }))
            }
        },
        dismissButton = {
            if (imageFirst) TextButton(onClick = dismiss) { Text(stringResource(R.string.close)) }
            else if (prompt != PermissionPrompt.Unavailable) TextButton(onClick = dismiss) { Text(stringResource(R.string.cancel)) }
        },
    )
}

internal enum class ChirpPermission(
    val value: String,
    @DrawableRes val icon: Int,
    @StringRes val title: Int,
    @StringRes val rationale: Int,
    @StringRes val settingsHelp: Int,
) {
    Microphone(Manifest.permission.RECORD_AUDIO, R.drawable.ic_mic, R.string.permission_mic_title,
        R.string.permission_mic_help, R.string.permission_mic_settings_detail),
    Camera(Manifest.permission.CAMERA, R.drawable.ic_camera, R.string.permission_camera_title,
        R.string.permission_camera_purpose, R.string.permission_camera_settings_detail),
    LocalNetwork("android.permission.ACCESS_LOCAL_NETWORK", R.drawable.ic_link, R.string.permission_network_title,
        R.string.permission_network_purpose, R.string.permission_network_settings_detail),
}

internal enum class PermissionPrompt { Rationale, Settings, Unavailable }

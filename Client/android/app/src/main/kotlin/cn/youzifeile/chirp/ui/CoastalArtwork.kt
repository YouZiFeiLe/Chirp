package cn.youzifeile.chirp.ui

import android.content.res.AssetManager
import android.graphics.ImageDecoder
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import java.io.IOException
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

internal enum class CoastScene { Beacon, Sail, Moon, Tide }

internal enum class GullSheet(val file: String) {
    Scenes("Gulls.png"), Tools("SettingsGulls.png"), Preferences("ChirpPreferences.png"),
    Sound("ChirpSoundAndSafety.png"), Account("ChirpAccountGulls.png"),
}

// Each Apple atlas contains four transparent cells in reading order.
internal enum class GullPose(val sheet: GullSheet, val cell: Int) {
    Search(GullSheet.Scenes, 0), Mail(GullSheet.Scenes, 1), Friends(GullSheet.Scenes, 2), Music(GullSheet.Scenes, 3),
    Microphone(GullSheet.Tools, 0), Key(GullSheet.Tools, 1), Folder(GullSheet.Tools, 2), Journal(GullSheet.Tools, 3),
    Language(GullSheet.Preferences, 0), Palette(GullSheet.Preferences, 1),
    Laptop(GullSheet.Preferences, 2), Speaker(GullSheet.Preferences, 3),
    Identity(GullSheet.Sound, 0), License(GullSheet.Sound, 1), Mixer(GullSheet.Sound, 2), Chime(GullSheet.Sound, 3),
    Privacy(GullSheet.Account, 0), DeleteAccount(GullSheet.Account, 1),
    SignOut(GullSheet.Account, 2), Backup(GullSheet.Account, 3),
}

/** Deterministic room-to-scene mapping matching Windows Illustrations.SceneFor. */
internal fun coastSceneFor(roomId: String): CoastScene {
    var seed = 0u
    for (ch in roomId) seed = seed * 31u + ch.code.toUInt()
    return CoastScene.entries[((seed + 3u) % 4u).toInt()]
}

/** One decode per painting across pages and dialogs. Only allocate sheets that are visible. */
internal class CoastalArtStore {
    val coast = Painting("Coast.jpg")
    val welcome = Painting("Welcome.png")
    val gulls = GullSheet.entries.associateWith { Painting(it.file, maxSide = 896) }

    val isLoading: Boolean get() = coast.isLoading || welcome.isLoading || gulls.values.any { it.isLoading }

    class Painting(private val file: String, private val maxSide: Int? = null) {
        private val lock = Mutex()
        val isLoading: Boolean get() = lock.isLocked
        var image by mutableStateOf<ImageBitmap?>(null)
            private set

        suspend fun load(assets: AssetManager) = lock.withLock {
            if (image != null) return@withLock
            image = withContext(Dispatchers.IO) {
                try {
                    val source = ImageDecoder.createSource(assets, "artwork/$file")
                    ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                        // Square atlases never need panorama resolution, even in large empty states.
                        if (maxSide != null && info.size.width > maxSide) decoder.setTargetSize(maxSide, maxSide)
                    }.asImageBitmap()
                } catch (_: IOException) {
                    null
                }
            }
        }
    }
}

@Composable
private fun CoastalArtStore.Painting.bitmap(): ImageBitmap? {
    val assets = LocalContext.current.assets
    LaunchedEffect(this, assets) { load(assets) }
    return image
}

internal val LocalCoastalArt = staticCompositionLocalOf { CoastalArtStore() }

/** The square painting fits a tall phone cover. Short covers use the wider, two-theme panorama. */
@Composable
internal fun WelcomeArtwork(modifier: Modifier) {
    if (LocalChirpPalette.current.dark) {
        TideArtwork(TidePlacement.Welcome, modifier)
        return
    }
    val image = LocalCoastalArt.current.welcome.bitmap()
    val sky = LocalTidePainting.current.sky
    Spacer(modifier.clearAndSetSemantics {}.background(sky).drawWithCache {
        // Wing tips span x=210..847 and y=325..723 in the 1254px painting.
        val side = maxOf(size.width * 1.16f, size.height)
        val x = (size.width * .5f - side * .421f).coerceIn(size.width - side, 0f)
        val y = (size.height * .46f - side * .419f).coerceIn(size.height - side, 0f)
        val fade = Brush.verticalGradient(
            0f to sky, .045f to sky.copy(alpha = .94f), .16f to sky.copy(alpha = .60f),
            .30f to sky.copy(alpha = .15f), .43f to sky.copy(alpha = 0f),
        )
        onDrawBehind {
            if (image != null) clipRect {
                drawImage(image, dstOffset = IntOffset(x.roundToInt(), y.roundToInt()),
                    dstSize = IntSize(side.roundToInt(), side.roundToInt()), filterQuality = FilterQuality.Medium)
                drawRect(fade)
            }
        }
    })
}

/** Keep the title on a solid surface and the focal point in the trailing third. */
@Composable
internal fun CoastalHeading(
    scene: CoastScene,
    minHeight: Dp = 100.dp,
    night: CoastScene = CoastScene.Moon,
    content: @Composable ColumnScope.() -> Unit,
) {
    val palette = LocalChirpPalette.current
    val backdrop = palette.heroStart.compositeOver(palette.heroEnd)
    Box(Modifier.fillMaxWidth().clip(MaterialTheme.shapes.large), contentAlignment = Alignment.CenterStart) {
        CoastalPanorama(if (palette.dark) night else scene, Modifier.matchParentSize(), CoastCrop.Heading, backdrop)
        Column(Modifier.fillMaxWidth(.71f).heightIn(min = minHeight)
            .padding(start = 18.dp, end = 8.dp, top = 16.dp, bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterVertically), content = content)
    }
}

internal enum class CoastCrop { Cover, Thumbnail, Portrait, Heading }

@Composable
internal fun CoastalPanorama(
    scene: CoastScene,
    modifier: Modifier,
    crop: CoastCrop = CoastCrop.Cover,
    paper: Color = Color.Unspecified,
) {
    val tide = LocalTidePainting.current
    val bitmap = if (scene == CoastScene.Tide) {
        val assets = LocalContext.current.assets
        LaunchedEffect(tide, assets) { tide.load(assets) }
        tide.image
    } else LocalCoastalArt.current.coast.bitmap()
    val backdrop = when (scene) {
        CoastScene.Beacon -> Color(0xFF17456E)
        CoastScene.Sail -> Color(0xFF3E4B72)
        CoastScene.Moon -> Color(0xFF0B2240)
        CoastScene.Tide -> tide.sea
    }
    Spacer(
        modifier
            .clearAndSetSemantics {}
            .background(if (crop == CoastCrop.Heading) paper else backdrop)
            .drawWithCache {
                val width = size.width
                val height = size.height
                // Move the night gull clear of the login text and the sail clear of the profile photo.
                val minWidth = if (scene == CoastScene.Tide && crop == CoastCrop.Heading) width * 1.23f else width
                val w = maxOf(minWidth, height * 3.06f)
                val h = if (scene == CoastScene.Tide) w / 3f else w
                val focusX = when (scene) {
                    CoastScene.Tide -> .68f
                    CoastScene.Moon -> .84f
                    else -> .79f
                }
                val focusY = when (scene) {
                    CoastScene.Beacon -> .40f
                    CoastScene.Moon -> .35f
                    CoastScene.Sail -> .50f
                    CoastScene.Tide -> .47f
                }
                val band = if (scene == CoastScene.Tide) 0 else scene.ordinal
                val bandHeight = w / 3f
                val minTop = bandHeight * .008f
                val maxTop = (bandHeight * .992f - height).coerceAtLeast(minTop)
                val top = (bandHeight * focusY - height * .5f).coerceIn(minTop, maxTop)
                val anchor = when (crop) {
                    CoastCrop.Thumbnail -> .50f
                    CoastCrop.Portrait, CoastCrop.Heading -> .84f
                    CoastCrop.Cover -> .79f
                }
                val left = (width * anchor - w * focusX).coerceIn(minOf(0f, width - w), 0f)
                val dstOffset = IntOffset(left.roundToInt(), (-bandHeight * band - top).roundToInt())
                val dstSize = IntSize(w.roundToInt().coerceAtLeast(1), h.roundToInt().coerceAtLeast(1))
                val coverShade = when (crop) {
                    CoastCrop.Thumbnail, CoastCrop.Portrait -> null
                    CoastCrop.Heading -> Brush.horizontalGradient(
                        .37f to paper, .64f to paper.copy(alpha = .94f),
                        .78f to paper.copy(alpha = .32f), .91f to Color.Transparent,
                    )
                    CoastCrop.Cover -> Brush.horizontalGradient(
                        0f to Color(0xF0092545), .52f to Color(0xCA092449),
                        .61f to Color(0xAD092449), .78f to Color(0x130B2340), 1f to Color.Transparent,
                    )
                }
                onDrawBehind {
                    bitmap?.let { image ->
                        clipRect {
                            drawImage(
                                image = image,
                                dstOffset = dstOffset,
                                dstSize = dstSize,
                                filterQuality = FilterQuality.Medium,
                            )
                            coverShade?.let { drawRect(it) }
                        }
                    }
                }
            },
    )
}

/** Room cover banner using the room's coastal scene with crisp white foreground on the left shade. */
@Composable
internal fun CoastalRoomBanner(
    scene: CoastScene,
    minHeight: Dp,
    content: @Composable ColumnScope.() -> Unit,
) {
    Box(
        Modifier
            .fillMaxWidth()
            .heightIn(min = minHeight),
        contentAlignment = Alignment.CenterStart,
    ) {
        CoastalPanorama(scene, Modifier.matchParentSize())
        CompositionLocalProvider(LocalContentColor provides Color.White) {
            Column(
                Modifier
                    .fillMaxWidth(.64f)
                    .padding(start = 20.dp, top = 18.dp, bottom = 18.dp, end = 8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
                content = content,
            )
        }
    }
}

/** Rounded coastal thumbnail for room rows, matching Windows LobbyPage aesthetics. */
@Composable
internal fun RoomThumbnail(scene: CoastScene, size: Dp) {
    val shape = RoundedCornerShape(13.dp)
    Box(
        Modifier
            .size(size)
            .clip(shape)
            .border(.5.dp, Color.White.copy(alpha = .24f), shape),
    ) {
        CoastalPanorama(scene, Modifier.matchParentSize(), CoastCrop.Thumbnail)
    }
}

/** Decorative only. The host reserves the same space while a sheet is decoding. */
@Composable
internal fun GullIllustration(
    pose: GullPose,
    size: Dp,
    modifier: Modifier = Modifier,
) {
    val sheet = LocalCoastalArt.current.gulls.getValue(pose.sheet).bitmap()
    AtlasCell(sheet, pose.cell, modifier.size(size))
}

@Composable
private fun AtlasCell(
    sheet: ImageBitmap?,
    index: Int,
    modifier: Modifier,
) {
    Spacer(
        modifier
            .clearAndSetSemantics {}
            .drawWithCache {
                val col = index % 2
                val row = index / 2
                onDrawBehind {
                    val bitmap = sheet ?: return@onDrawBehind
                    val halfW = bitmap.width / 2
                    val halfH = bitmap.height / 2
                    val pad = 2
                    drawImage(
                        image = bitmap,
                        srcOffset = IntOffset(col * halfW + pad, row * halfH + pad),
                        srcSize = IntSize((halfW - pad * 2).coerceAtLeast(1), (halfH - pad * 2).coerceAtLeast(1)),
                        dstOffset = IntOffset.Zero,
                        dstSize = IntSize(size.width.roundToInt().coerceAtLeast(1), size.height.roundToInt().coerceAtLeast(1)),
                        filterQuality = FilterQuality.High,
                    )
                }
            },
    )
}

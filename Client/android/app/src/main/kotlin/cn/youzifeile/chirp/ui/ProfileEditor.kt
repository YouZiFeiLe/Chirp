package cn.youzifeile.chirp.ui

import android.graphics.Bitmap
import android.net.Uri
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first

/** An avatar read can straddle multiple trips through the picker or background. */
internal suspend fun StateFlow<MainState>.awaitAvatarEditor(
    session: Long, owner: DeviceRef, expected: ProfileDraft,
): Boolean {
    fun matches(state: MainState) =
        state.sessionId == session && state.signed?.ref == owner && state.profileDraft == expected
    return matches(first { it.idle || !matches(it) })
}

// Only handle image selection errors here. Session and call failures still belong to the app shell.
internal fun ClientFailure.avatarErrorTitle(): Int? = if (leftRoom != null) null else when (code) {
    "AVATAR_INVALID" -> R.string.avatar_unrecognized
    "AVATAR_FILE_TOO_LARGE" -> R.string.avatar_file_large
    "AVATAR_DIMENSIONS" -> R.string.avatar_dimensions_large
    "AVATAR_TOO_LARGE" -> R.string.avatar_result_large
    "DOCUMENT_UNAVAILABLE" -> R.string.avatar_cannot_open
    else -> null
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun EditProfile(activity: ComponentActivity, state: MainState, model: MainViewModel, back: () -> Unit) {
    val user = state.signed ?: return
    val session = state.sessionId
    val draft = state.profileDraft
    val name = draft.name ?: user.me.name
    val changed = draft.changes(user.me.name)
    val retryAvatar = draft.nameSaved && draft.changesAvatar && state.idle
    var discard by remember { mutableStateOf(false) }
    var reading by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val idle = state.idle && !reading
    LogScreen(LogEvent.profile)

    fun edit(next: ProfileDraft) = model.editProfile(session, next)
    fun exit() {
        edit(ProfileDraft())
        back()
    }
    fun close() {
        if (!state.idle) return
        if (changed || reading) discard = true else exit()
    }
    BackHandler(onBack = ::close)
    val receive: (Uri?) -> Unit = { uri ->
        if (uri != null && !reading) scope.launch {
            reading = true
            try {
                // System pickers may return before the wake probe. Keep this URI scoped to
                // the editor and original session without silently dropping the selection.
                if (!model.state.awaitAvatarEditor(session, user.ref, draft)) return@launch
                val selection = activity.contentResolver.readAvatar(uri)
                ensureActive()
                if (model.state.awaitAvatarEditor(session, user.ref, draft)) edit(draft.stage(selection))
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                ensureActive()
                if (model.state.awaitAvatarEditor(session, user.ref, draft)) {
                    model.report((e as? ChirpException)?.code ?: "AVATAR_INVALID")
                }
            } finally { reading = false }
        }
    }
    val photo = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia(), receive)
    fun choosePhoto() {
        try { photo.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }
        catch (_: Exception) { model.report("DOCUMENT_UNAVAILABLE") }
    }
    val failure = state.failure
    val title = failure?.avatarErrorTitle()
    if (title != null && state.idle) {
        Decision(stringResource(title), stringResource(R.string.choose_again), model::clearFeedback, {
            model.clearFeedback()
            choosePhoto()
        }, enabled = idle, icon = R.drawable.ic_image, dismissLabel = stringResource(R.string.close)) {
            Text(when (failure.code) {
                "DOCUMENT_UNAVAILABLE" -> stringResource(R.string.avatar_cannot_open_detail)
                "AVATAR_INVALID" -> stringResource(R.string.avatar_choose_static)
                "AVATAR_DIMENSIONS" -> stringResource(R.string.avatar_dimension_help)
                "AVATAR_FILE_TOO_LARGE" -> stringResource(R.string.avatar_smaller_photo)
                "AVATAR_TOO_LARGE" -> stringResource(R.string.avatar_simpler_photo)
                else -> errorMessage(failure)
            })
            if (!draft.changesAvatar) {
                Detail(stringResource(R.string.old_avatar_kept))
            }
        }
    }
    SettingsPage(stringResource(R.string.edit_profile), ::close) {
        val typing = WindowInsets.isImeVisible
        val existing = user.me.avatarRevision != null && !draft.removing
        SettingsCard {
            val choose: @Composable () -> Unit = {
                ChirpSoftButton(::choosePhoto, enabled = idle, contentPadding = PaddingValues(horizontal = 12.dp)) {
                    Glyph(R.drawable.ic_image, Modifier.size(18.dp))
                    Spacer(Modifier.width(8.dp))
                    Text(stringResource(if (existing || draft.replacement != null) R.string.change_avatar else R.string.pick_avatar))
                }
            }
            ProfilePreview(user.me, name, draft, state.images, typing, choose)
            if (reading) ActivityTrack()
            if (!typing) Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally)) {
                choose()
                if (existing) TextButton({ edit(draft.stage(remove = true)) }, Modifier.heightIn(min = 48.dp), enabled = idle,
                    colors = ButtonDefaults.textButtonColors(contentColor = LocalChirpTones.current.rose.ink)) {
                    Glyph(R.drawable.ic_delete, Modifier.size(17.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(stringResource(R.string.remove_photo))
                }
            }
            if (draft.changesAvatar) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Note(when {
                        retryAvatar -> R.drawable.ic_notice
                        draft.removing -> R.drawable.ic_account
                        else -> R.drawable.ic_clock
                    }, stringResource(when {
                        retryAvatar -> R.string.avatar_pending
                        draft.removing -> R.string.remove_photo_detail
                        else -> R.string.new_avatar
                    }),
                        Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite },
                        color = if (retryAvatar || draft.removing) LocalChirpTones.current.amber.ink else MaterialTheme.colorScheme.onSurfaceVariant)
                    TextButton({ edit(draft.stage()) }, Modifier.heightIn(min = 48.dp), enabled = idle) {
                        Text(stringResource(R.string.undo_avatar))
                    }
                }
            }
            if (!typing && !draft.changesAvatar) {
                Text(stringResource(R.string.avatar_detail), Modifier.fillMaxWidth(), textAlign = TextAlign.Center,
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        FieldsWithActions(14.dp) {
            SettingsCard {
                NicknameField(name, enabled = idle, requireName = true) { value ->
                    edit(draft.copy(name = value.takeUnless { it == user.me.name }, nameSaved = false))
                }
                if (validName(name.trim())) {
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        if (!draft.nameSaved && name.trim() != user.me.name) {
                            Note(R.drawable.ic_clock, stringResource(R.string.nickname_unsaved),
                                color = MaterialTheme.colorScheme.primary)
                            Detail(stringResource(R.string.name_hint))
                        } else {
                            Detail(stringResource(R.string.profile_edit_hint))
                            if (typing && !changed) Detail(stringResource(R.string.profile_unchanged))
                        }
                    }
                }
            }
            WideButton(stringResource(if (retryAvatar) R.string.retry_avatar else R.string.save),
                if (retryAvatar) R.drawable.ic_refresh else R.drawable.ic_check,
                enabled = idle && changed && validName(name.trim())) { model.saveProfile(session, draft) }
        }
    }
    if (discard) ChirpDialog(
        onDismissRequest = { discard = false },
        title = { Text(stringResource(R.string.discard_profile)) },
        text = { Text(stringResource(R.string.profile_changes_lost), Modifier.fillMaxWidth(), textAlign = TextAlign.Center) },
        icon = R.drawable.ic_edit,
        dismissButton = { TextButton({ discard = false }) { Text(stringResource(R.string.keep_editing)) } },
        confirmButton = { ChirpSoftButton({ discard = false; exit() }, danger = true) { Text(stringResource(R.string.discard_changes)) } },
    )
}

@Composable
private fun ProfilePreview(
    profile: Profile, name: String, draft: ProfileDraft, images: ProfileImages?,
    compact: Boolean, choose: @Composable () -> Unit,
) {
    var bitmap by remember(profile.id, profile.avatarRevision) { mutableStateOf<Bitmap?>(null) }
    var status by remember(profile.id, profile.avatarRevision) { mutableIntStateOf(0) }
    LaunchedEffect(profile.id, profile.avatarRevision, images) {
        if (profile.avatarRevision != null && images != null) {
            status = R.string.loading_avatar
            try {
                bitmap = images.forDisplay(profile) { status = R.string.avatar_retry }
                status = if (bitmap == null) R.string.avatar_invalid else 0
            } catch (e: CancellationException) { throw e }
            catch (_: Exception) { status = R.string.avatar_invalid }
        }
    }
    val shown = if (draft.removing) null else draft.replacement?.preview ?: bitmap
    val valid = name.trim().takeIf(::validName)
    val previewName = valid ?: profile.name
    val displayName = if (valid == null) stringResource(R.string.saved_nickname, profile.name) else previewName
    val portrait: @Composable () -> Unit = {
        val size = if (compact) 50.dp else 110.dp
        // Keep both the placeholder and the photo inside the circular preview.
        val rim = if (!compact && LocalChirpPalette.current.dark)
            MaterialTheme.colorScheme.onSurface.copy(alpha = .76f) else MaterialTheme.colorScheme.surfaceContainerLow
        Box(Modifier.clip(CircleShape).background(rim).padding(if (compact) 1.dp else 3.dp)) {
            if (shown == null) Avatar(profile.id, previewName, null, null, size, padded = false)
            else {
                val description = if (draft.replacement != null) R.string.preview_avatar else R.string.avatar
                Image(shown.asImageBitmap(), stringResource(description),
                    Modifier.size(size).clip(CircleShape).border(.75.dp, MaterialTheme.colorScheme.onSurface.copy(alpha = .12f), CircleShape))
            }
        }
    }
    if (compact) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            portrait()
            Text(displayName, Modifier.weight(1f), style = MaterialTheme.typography.titleMedium,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            choose()
        }
        return
    }
    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.fillMaxWidth().height(160.dp).clip(MaterialTheme.shapes.large), contentAlignment = Alignment.Center) {
            CoastalPanorama(
                if (LocalChirpPalette.current.dark) CoastScene.Moon else CoastScene.Sail,
                Modifier.matchParentSize(), CoastCrop.Portrait,
            )
            portrait()
        }
        Text(displayName, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (profile.avatarRevision != null && !draft.changesAvatar && (status != 0 || shown != null)) {
            Box(Modifier.fillMaxWidth().heightIn(min = 20.dp), contentAlignment = Alignment.Center) {
                if (status != 0) Row(Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    when (status) {
                        R.string.loading_avatar -> CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.5.dp,
                            trackColor = MaterialTheme.colorScheme.primary.copy(alpha = .22f))
                        R.string.avatar_invalid -> Glyph(R.drawable.ic_notice, Modifier.size(18.dp),
                            tint = LocalChirpTones.current.rose.ink)
                        else -> Glyph(R.drawable.ic_refresh, Modifier.size(18.dp), tint = LocalChirpTones.current.amber.ink)
                    }
                    Detail(stringResource(status))
                } else Note(R.drawable.ic_check, stringResource(R.string.avatar_saved), color = LocalChirpTones.current.mint.ink)
            }
        }
    }
}

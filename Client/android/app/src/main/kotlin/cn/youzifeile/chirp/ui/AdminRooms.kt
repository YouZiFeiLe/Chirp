package cn.youzifeile.chirp.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.*
import cn.youzifeile.chirp.data.AdminAction.Room.Operation as RoomOp

private fun extraCharacters(input: String, limit: Int): Int {
    val text = input.replace("\r\n", "\n").trim { it in '\t'..'\r' || it == '\u0085' || Character.isSpaceChar(it) }
    return text.codePointCount(0, text.length) - limit
}

@Composable
private fun SaveRoomField(title: String, enabled: Boolean, secondary: Boolean, save: () -> Unit) {
    if (secondary && enabled) {
        ChirpSoftButton(save, Modifier.fillMaxWidth().heightIn(min = FormActionHeight)) {
            Glyph(R.drawable.ic_check, Modifier.size(20.dp))
            Spacer(Modifier.width(10.dp))
            Text(title)
        }
    } else WideButton(title, R.drawable.ic_check, enabled = enabled, click = save)
}

@Composable
internal fun RoomEditor(
    room: LobbyRoom?, state: MainState, model: MainViewModel, highlightId: Boolean = false,
    expanded: Boolean = room == null, toggle: () -> Unit = {},
) {
    val id = room?.id.orEmpty()
    val draft = state.roomDrafts[id] ?: RoomDraft()
    var editingDescription by remember(id) { mutableStateOf(false) }
    val view = state.signed?.lobby?.rooms?.singleOrNull { it.id == id }
    val fresh = room == null || view?.sameSettings(room) == true
    val enabled = state.canManage && fresh
    val name = draft.name ?: room?.name.orEmpty()
    val nextName = RoomInput.name(name)
    val nameError = nextName == null && (room != null || name.isNotEmpty())
    fun edit(value: RoomDraft) = model.editRoom(state.sessionId, id, value)
    fun prepare(op: RoomOp, value: String = "") = model.prepareAdmin(AdminAction.Room(room, op, value))
    SettingsGroup {
        if (room != null) SettingRow(
            if (room.passwordRequired) R.drawable.ic_lock else R.drawable.ic_waveform,
            room.title(),
            listOfNotNull(if (room.isDefault) stringResource(R.string.default_room_label) else null, room.id).joinToString(" · "),
            onClick = toggle,
            expanded = expanded,
            supportingColor = if (highlightId) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
            supportingStyle = if (highlightId) MaterialTheme.typography.labelLarge else MaterialTheme.typography.bodySmall,
            avatar = { RoomThumbnail(coastSceneFor(room.id), size = 40.dp) },
        )
        DisclosureContent(expanded) {
            var editingPassword by remember(id, room?.name, room?.passwordRequired, fresh) { mutableStateOf(false) }
            var editingName by remember(id) { mutableStateOf(false) }
            Column(Modifier.fillMaxWidth().padding(18.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (!fresh) {
                    Banner(stringResource(R.string.admin_target_changed), stringResource(R.string.refresh_detail),
                        icon = R.drawable.ic_refresh) {
                        Button(model::loadAdmin, Modifier.heightIn(min = 48.dp), enabled = !state.blocking) {
                            Text(stringResource(R.string.refresh))
                        }
                    }
                }
                if (room == null) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Detail(stringResource(R.string.room_create_help), Modifier.weight(1f))
                        GullIllustration(GullPose.Music, size = 58.dp)
                    }
                }
                val op = if (room == null) RoomOp.Create else RoomOp.Rename
                FieldsWithActions(12.dp) {
                    OutlinedTextField(name, { value ->
                        if (value.length <= 512) edit(draft.copy(name = value.takeUnless { it == room?.name.orEmpty() }))
                    }, Modifier.fillMaxWidth().onFocusChanged { editingName = it.isFocused },
                        singleLine = true, isError = nameError, enabled = state.idle,
                        shape = MaterialTheme.shapes.medium, colors = chirpInputColors(),
                        label = { Text(stringResource(if (room == null) R.string.new_room_name else R.string.room_name)) })
                    if (nameError) {
                        val over = extraCharacters(name, 80)
                        Detail(if (over > 0) stringResource(R.string.room_name_excess, over)
                            else stringResource(R.string.room_name_hint), error = true)
                    }
                    val canSave = enabled && nextName != null && room?.name != nextName
                    val saveName: () -> Unit = { nextName?.let { prepare(op, it) } }
                    if (room == null) WideButton(op.title(), R.drawable.ic_plus, enabled = canSave, click = saveName)
                    else SaveRoomField(op.title(), canSave, editingDescription || (editingPassword && !editingName), saveName)
                }
                if (room != null) {
                    val description = draft.description ?: room.description
                    val next = RoomInput.description(description)
                    val restoring = next == "" && room.description.isNotBlank()
                    FieldsWithActions(12.dp) {
                        OutlinedTextField(description, { value ->
                            if (value.length <= 1120) edit(draft.copy(description = value.takeUnless { it == room.description }))
                        }, Modifier.fillMaxWidth().onFocusChanged { editingDescription = it.isFocused },
                            isError = next == null, enabled = state.idle,
                            shape = MaterialTheme.shapes.medium, colors = chirpInputColors(),
                            label = { Text(stringResource(R.string.room_description)) }, minLines = 2, maxLines = 6)
                        if (next == null) {
                            val over = extraCharacters(description, 280)
                            Detail(if (over > 0) stringResource(R.string.room_description_excess, over)
                                else errorMessage(ClientFailure("INVALID_DESCRIPTION")), error = true)
                        } else if (restoring) Detail(stringResource(R.string.empty_description_hint))
                        val descriptionAction = if (restoring) stringResource(R.string.restore_default) else RoomOp.Describe.title()
                        SaveRoomField(descriptionAction, enabled && next != null && next != room.description,
                            secondary = editingName || (editingPassword && !editingDescription)) {
                            next?.let { prepare(RoomOp.Describe, it) }
                        }
                    }
                    HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                    key(room.id, room.name, room.passwordRequired, fresh) {
                        RoomPassword(room, state.passwordChange, enabled, ::prepare, editingPassword) {
                            editingPassword = !editingPassword
                        }
                    }
                    HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                    val people = view?.members.orEmpty()
                    SectionHeading(stringResource(R.string.room_members), trailing = people.size.toString())
                    if (people.isEmpty()) Detail(stringResource(R.string.no_current_members))
                    for (person in people) key(person.entry) {
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            UserAvatar(state, person.account)
                            Column(Modifier.weight(1f)) {
                                Text(person.name, style = MaterialTheme.typography.titleMedium)
                                Detail(person.entry.shortID())
                            }
                            TextButton({ model.prepareAdmin(AdminAction.Kick(room.id, person.entry, person)) },
                                Modifier.heightIn(min = 48.dp),
                                enabled = enabled) { Text(stringResource(R.string.kick), color = MaterialTheme.colorScheme.error) }
                        }
                    }
                    if (!room.isDefault) {
                        HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                        Text(room.title(), style = MaterialTheme.typography.titleMedium)
                    }
                    CopyValue(stringResource(R.string.room_id), room.id, false)
                    if (!room.isDefault) ChirpSoftButton({ prepare(RoomOp.Delete) }, Modifier.fillMaxWidth(),
                        enabled = enabled, danger = true) {
                        Glyph(R.drawable.ic_delete, Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(RoomOp.Delete.title())
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun RoomPassword(
    room: LobbyRoom, changed: RoomPasswordChange?, enabled: Boolean, prepare: (RoomOp, String) -> Unit,
    editing: Boolean, toggle: () -> Unit,
) {
    val password = remember(room.id) { TextFieldState() }
    val form = remember(room.id) { BringIntoViewRequester() }
    val repeat = remember(room.id) { TextFieldState() }
    fun clear() {
        password.edit { replace(0, length, "") }
        repeat.edit { replace(0, length, "") }
    }
    LaunchedEffect(changed) { if (changed?.room == room.id) clear() }
    DisposableEffect(password, repeat) { onDispose { clear() } }
    SettingRow(R.drawable.ic_lock, stringResource(R.string.room_password),
        stringResource(if (room.passwordRequired) R.string.password_present else R.string.no_password),
        onClick = { if (editing) clear(); toggle() }, enabled = enabled || editing, expanded = editing)
    if (!editing) return
    val size = remember { mutableStateOf(IntSize.Zero) }
    val margin = with(LocalDensity.current) { 22.dp.toPx() }
    LaunchedEffect(room.id) {
        withFrameNanos { }
        // Leave room for the section boundary below the password actions.
        val bounds = size.value
        form.bringIntoView(Rect(0f, 0f, bounds.width.toFloat(), bounds.height + margin))
    }
    val valid = RoomInput.password(password.text)
    val match = password.text.contentEquals(repeat.text)
    val keyboardOpen = WindowInsets.isImeVisible
    Column(Modifier.fillMaxWidth().bringIntoViewRequester(form).onSizeChanged { size.value = it }
        .padding(bottom = if (keyboardOpen) 30.dp else 12.dp)) {
        FieldsWithActions(if (keyboardOpen) 8.dp else 12.dp, keyboardGap = 36.dp) {
            Text(stringResource(R.string.new_password_for_room, room.title()),
                Modifier.padding(top = 4.dp), style = MaterialTheme.typography.titleMedium)
            PasswordField(password, R.string.new_room_password, enabled = enabled, isError = password.text.isNotEmpty() && !valid)
            PasswordField(repeat, R.string.repeat_room_password, enabled = enabled, isError = !match && repeat.text.isNotEmpty())
            if (!match && repeat.text.isNotEmpty()) Detail(stringResource(R.string.different_passwords), error = true)
            else if (match && valid) Note(R.drawable.ic_check, stringResource(R.string.matching_room_passwords),
                color = LocalChirpTones.current.mint.ink)
            Detail(stringResource(R.string.room_password_rules), error = password.text.isNotEmpty() && !valid)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f)) {
                    WideButton(RoomOp.Password.title(), R.drawable.ic_lock, enabled = enabled && valid && match) {
                        prepare(RoomOp.Password, password.text.toString())
                    }
                }
                if (room.passwordRequired) TextButton({ prepare(RoomOp.Clear, "") }, Modifier.heightIn(min = 48.dp),
                    colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error), enabled = enabled) {
                    Text(RoomOp.Clear.title())
                }
            }
        }
    }
}

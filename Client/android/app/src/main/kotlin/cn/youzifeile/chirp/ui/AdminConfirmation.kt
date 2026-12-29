package cn.youzifeile.chirp.ui

import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.*
import cn.youzifeile.chirp.media.CallState
import cn.youzifeile.chirp.data.AdminAction.Member.Operation as MemberOp
import cn.youzifeile.chirp.data.AdminAction.Room.Operation as RoomOp

@Composable
internal fun RoomOp.title() = stringResource(when (this) {
    RoomOp.Create -> R.string.create_room
    RoomOp.Rename -> R.string.rename_room
    RoomOp.Describe -> R.string.save_description
    RoomOp.Password -> R.string.set_password
    RoomOp.Clear -> R.string.clear_password
    RoomOp.Delete -> R.string.delete_room
})

@Composable
internal fun MemberOp.title() = stringResource(when (this) {
    MemberOp.Reset -> R.string.reset_name
    MemberOp.Ban -> R.string.ban_account
    MemberOp.BanDevice -> R.string.ban_device
})

@Composable
internal fun AdminConfirmation(ticket: Administration.Intent, state: MainState, call: CallState, model: MainViewModel) {
    val action = ticket.action
    val own = state.signed?.ref
    val title = when (action) {
        is AdminAction.Decision -> if (action.approve) stringResource(R.string.approve) else stringResource(R.string.reject)
        is AdminAction.Registration -> if (action.open) stringResource(R.string.open_registration) else stringResource(R.string.close_registration)
        is AdminAction.Window -> stringResource(when {
            action.minutes == 0 -> R.string.maintenance_end
            state.maintenance.active -> R.string.maintenance_update
            else -> R.string.maintenance_start
        })
        is AdminAction.Room -> if (action.operation == RoomOp.Describe && action.body().text("description").isBlank())
            stringResource(R.string.restore_room_description) else action.operation.title()
        is AdminAction.Member -> when {
            action.operation == MemberOp.Ban && action.row.account == own?.account -> stringResource(R.string.ban_my_account)
            action.operation == MemberOp.BanDevice && action.row.id == own?.id -> stringResource(R.string.ban_local_device)
            else -> action.operation.title()
        }
        is AdminAction.Kick -> stringResource(if (action.waiting == null) R.string.kick else R.string.remove_waiting)
    }
    val destructive = when (action) {
        is AdminAction.Member -> action.operation != MemberOp.Reset
        is AdminAction.Kick -> true
        is AdminAction.Room -> action.operation in setOf(RoomOp.Clear, RoomOp.Delete)
        is AdminAction.Decision -> !action.approve
        is AdminAction.Registration -> !action.open
        is AdminAction.Window -> action.minutes > 0 && !state.maintenance.active
    }
    val symbol = when (action) {
        is AdminAction.Decision -> if (action.approve) R.drawable.ic_fingerprint else R.drawable.ic_close
        is AdminAction.Registration -> if (action.open) R.drawable.ic_person_add else R.drawable.ic_lock
        is AdminAction.Window -> R.drawable.ic_clock
        is AdminAction.Room -> when (action.operation) {
            RoomOp.Password, RoomOp.Clear -> R.drawable.ic_key
            RoomOp.Create -> R.drawable.ic_plus
            RoomOp.Rename -> R.drawable.ic_waveform
            RoomOp.Describe -> R.drawable.ic_file_note
            RoomOp.Delete -> R.drawable.ic_delete
        }
        is AdminAction.Member -> if (action.operation == MemberOp.BanDevice) R.drawable.ic_fingerprint else R.drawable.ic_account
        is AdminAction.Kick -> R.drawable.ic_group
    }
    val remaining = secondsUntil(ticket.deadline)
    val expired = remaining <= 0L
    if (expired || !state.currentTarget(action, call, android.os.SystemClock.elapsedRealtime())) {
        // Drop both the stale references and the user's previous consent. A refreshed request must be checked again.
        val noLongerWaiting = !expired && action is AdminAction.Kick && action.waiting != null &&
            call.admitted && call.entryID == action.waiting.localEntry && call.room?.id == action.room &&
            call.waiting.none { it.id == action.entry }
        ChirpDialog(
            onDismissRequest = model::cancelAdmin,
            title = { Text(stringResource(when {
                expired -> R.string.admin_confirmation_expired
                noLongerWaiting -> R.string.waiting_request_ended
                else -> R.string.admin_check_again
            })) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    val target = when (action) {
                        is AdminAction.Decision -> action.receipt.name
                        is AdminAction.Member -> action.row.name
                        is AdminAction.Kick -> action.target?.name
                        is AdminAction.Room -> action.room?.title()
                        else -> null
                    }
                    val subject = if (action is AdminAction.Decision)
                        stringResource(if (action.receipt.kind == "recover") R.string.recovery_request else R.string.registration_request)
                    else title
                    val summary = if (noLongerWaiting) target else listOfNotNull(subject, target).joinToString(" · ")
                    if (!summary.isNullOrBlank()) Text(summary, style = MaterialTheme.typography.titleMedium)
                    Detail(stringResource(when {
                        expired -> R.string.admin_confirmation_retry
                        noLongerWaiting -> R.string.waiting_person_gone
                        else -> R.string.admin_target_changed
                    }))
                }
            },
            confirmButton = { Button(model::cancelAdmin) { Text(stringResource(R.string.back)) } },
            icon = if (expired) R.drawable.ic_clock else R.drawable.ic_notice,
        )
        return
    }
    var checked by remember(ticket) { mutableStateOf(false) }
    val verifyRequest = action is AdminAction.Decision && action.approve
    val consent: (@Composable () -> Unit)? = if (!verifyRequest) null else {
        {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                SettingsToggle(stringResource(R.string.checked_request), checked, enabled = state.idle) { checked = it }
            }
        }
    }
    val actionLabel = if (action is AdminAction.Room && action.operation == RoomOp.Describe &&
        action.body().text("description").isBlank()) stringResource(R.string.restore_default) else title
    Decision(title, actionLabel, model::cancelAdmin, { model.confirmAdmin(ticket) },
        enabled = state.idle && (!verifyRequest || checked), danger = destructive,
        icon = symbol, status = { ConfirmationDeadline(remaining, confirm = true) }, confirmation = consent) {
        state.site?.let { site ->
            val reference = if (action is AdminAction.Registration) stringResource(R.string.space_at, site.authority) else site.authority
            SensitiveSelection { Note(R.drawable.ic_link, reference) }
        }
        when (action) {
            is AdminAction.Registration -> Text(stringResource(if (action.open) R.string.registration_enable_effect
                else R.string.registration_disable_effect))
            is AdminAction.Decision -> {
                val row = action.receipt
                FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp), itemVerticalAlignment = Alignment.CenterVertically) {
                    SensitiveSelection { Text(row.name, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold) }
                    StatusPill(stringResource(if (row.kind == "recover") R.string.recovery_request else R.string.registration_request),
                        if (row.kind == "recover") ChirpTone.Amber else ChirpTone.Blue)
                }
                if (!verifyRequest) Notice(stringResource(R.string.reject_effect))
                else {
                    if (row.kind == "recover") Notice(stringResource(R.string.approve_recovery))
                    Note(R.drawable.ic_fingerprint, stringResource(R.string.request_check_tips))
                }
                CopyValue(stringResource(R.string.request_id), row.id)
                CopyValue(stringResource(R.string.device_fingerprint), row.fingerprint)
                SettingsDisclosure(R.drawable.ic_account, stringResource(R.string.account_details_expand), null) {
                    CopyValue(stringResource(R.string.account_id), row.account)
                }
            }
            is AdminAction.Member -> {
                RoomValue(stringResource(when (action.operation) {
                    MemberOp.Reset -> R.string.admin_current_name
                    MemberOp.Ban -> R.string.admin_ban_target
                    MemberOp.BanDevice -> R.string.admin_device_owner
                }), action.row.name)
                if (action.operation == MemberOp.Ban) CopyValue(stringResource(R.string.account_id), action.row.account)
                if (action.operation == MemberOp.Reset) Text(stringResource(R.string.reset_name_effect))
                else {
                    val deviceOnly = action.operation == MemberOp.BanDevice
                    Notice(stringResource(when {
                        deviceOnly -> if (action.row.id == own?.id) R.string.ban_this_device else R.string.ban_device_effect
                        action.row.account == own?.account -> R.string.ban_self
                        else -> R.string.ban_effect
                    }), isError = true)
                    if (action.row.account == own?.account) Detail(stringResource(R.string.keep_admin_device))
                    Detail(stringResource(if (deviceOnly) R.string.check_ban_device else R.string.check_ban_account))
                }
                if (action.operation == MemberOp.BanDevice) {
                    CopyValue(stringResource(R.string.device_fingerprint), action.row.fingerprint)
                }
                if (action.operation != MemberOp.Ban) CopyValue(stringResource(R.string.account_id), action.row.account)
                if (action.operation == MemberOp.BanDevice) {
                    CopyValue(stringResource(R.string.device_id), action.row.id)
                }
            }
            is AdminAction.Window -> {
                if (action.minutes == 0) Text(stringResource(R.string.maintenance_end_effect))
                else {
                    Text(pluralStringResource(R.plurals.minutes_value, action.minutes, action.minutes),
                        style = MaterialTheme.typography.titleMedium)
                    Text(stringResource(if (state.maintenance.active) R.string.maintenance_update_effect else R.string.maintenance_effect))
                    Note(R.drawable.ic_notice, stringResource(R.string.maintenance_manual_end),
                        color = LocalChirpTones.current.amber.ink)
                }
            }
            is AdminAction.Kick -> {
                action.target?.let { RoomValue(stringResource(R.string.nickname), it.name) }
                state.signed?.lobby?.rooms?.singleOrNull { it.id == action.room }?.let {
                    RoomValue(stringResource(R.string.room_name), it.title())
                }
                Notice(stringResource(if (action.waiting == null) R.string.kick_effect else R.string.remove_waiting_effect))
                action.target?.let { CopyValue(stringResource(R.string.account_id), it.account) }
                CopyValue(stringResource(R.string.room_id), action.room, false)
                CopyValue(stringResource(R.string.entry_id), action.entry)
                if (action.waiting != null) CopyValue(stringResource(R.string.device_id), action.waiting.device)
            }
            is AdminAction.Room -> {
                action.room?.let {
                    if (action.operation == RoomOp.Rename) RoomValue(stringResource(R.string.current_room_name), it.title())
                    else SensitiveSelection { Text(it.title(), style = MaterialTheme.typography.titleLarge) }
                }
                when (action.operation) {
                    RoomOp.Create, RoomOp.Rename -> {
                        if (action.operation == RoomOp.Create) Text(stringResource(R.string.room_create_help))
                        RoomValue(stringResource(R.string.new_room_name), action.body().text("name"))
                    }
                    RoomOp.Describe -> {
                        val next = action.body().text("description")
                        if (next.isBlank()) Notice(stringResource(R.string.default_description))
                        else RoomValue(stringResource(R.string.new_room_description), next)
                    }
                    RoomOp.Clear -> Notice(stringResource(R.string.clear_password_effect))
                    RoomOp.Password -> Notice(stringResource(R.string.password_effect))
                    RoomOp.Delete -> Unit
                }
                action.room?.let { CopyValue(stringResource(R.string.room_id), it.id, false) }
                if (action.operation == RoomOp.Delete) Notice(stringResource(R.string.delete_effect), isError = true)
            }
        }
    }
}

@Composable
private fun RoomValue(label: String, value: String) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(label, style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
        SensitiveSelection { Text(value, style = MaterialTheme.typography.titleMedium) }
    }
}

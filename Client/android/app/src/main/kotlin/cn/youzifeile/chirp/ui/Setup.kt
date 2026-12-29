@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class, androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package cn.youzifeile.chirp.ui

import android.content.ContentResolver
import android.net.Uri
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.foundation.text.input.clearText
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.*
import kotlinx.coroutines.*

/**
 * Holds the generated 20-character registration password only in transient process memory
 * for the active screen. Never put the password in SavedState, a ViewModel state, logs,
 * clipboard, or filenames. Cleared on dispose, recreation, or as soon as read-back passes.
 */
internal class BackupRecheck {
    private var closed = false
    private var original: SetupState? = null
    private var password: ByteArray? = null

    fun bind(form: SetupState, pass: ByteArray) {
        if (closed) return
        clear()
        if (form.request.registering && !form.checked && isGeneratedPasswordBytes(pass)) {
            original = form
            password = pass.copyOf()
        }
    }

    fun matches(form: SetupState): Boolean {
        val owner = original ?: return false
        return !form.checked && owner.ref == form.ref && owner.request == form.request
    }

    fun canReadBackOnSave(form: SetupState): Boolean {
        val key = form.keyFile?.uri ?: return false
        val pass = form.passwordFile?.uri ?: return false
        return key != pass && !form.needsManualReadBack && matches(form)
    }

    fun copyForPasswordExport(form: SetupState): ByteArray {
        verify(form.request.registering && matches(form), "BACKUP_PASSWORD_LOST")
        return password?.copyOf() ?: invalid("BACKUP_PASSWORD_LOST")
    }

    fun copyForVerify(form: SetupState): ByteArray {
        verify(form.exported && matches(form), "BACKUP_REQUIRED")
        return password?.copyOf() ?: invalid("BACKUP_REQUIRED")
    }

    fun clear() {
        password?.fill(0)
        password = null
        original = null
    }

    fun close() { closed = true; clear() }
}

private const val REGISTRATION_REMINDER_SECONDS = 5

@Composable
internal fun Setup(
    activity: ComponentActivity, registering: Boolean, state: MainState, model: MainViewModel,
    recheck: BackupRecheck = remember(activity, registering, state.site?.key) { BackupRecheck() },
    documents: ContentResolver = activity.contentResolver,
    back: () -> Unit,
) {
    LogScreen(LogEvent.identitySetup)
    val draft = state.setup
    DisposableEffect(recheck) { onDispose { recheck.close() } }
    LaunchedEffect(draft?.request?.id, draft?.checked, state.accountsUnavailable) {
        if (state.accountsUnavailable || draft == null || !recheck.matches(draft)) recheck.clear()
    }
    val backupName = remember(draft?.request?.id) { recoveryFilename(draft?.request?.name.orEmpty()) }
    val passwordName = remember(draft?.request?.id) { recoveryPasswordFilename(draft?.request?.name.orEmpty()) }
    var name by remember { mutableStateOf("") }
    var recoveryFile by remember(draft?.request?.id) { mutableStateOf<Uri?>(null) }
    var manualKeyUri by remember(draft?.request?.id) { mutableStateOf<Uri?>(null) }
    var manualPasswordUri by remember(draft?.request?.id) { mutableStateOf<Uri?>(null) }
    var manualMode by remember(draft?.request?.id) { mutableStateOf(false) }
    var typePasswordMode by remember(draft?.request?.id) { mutableStateOf(false) }
    val password = remember(draft?.ref, draft?.exported, typePasswordMode) { TextFieldState() }
    var warnPasswordExport by remember(draft?.request?.id) { mutableStateOf(false) }
    var submit by remember(draft?.request?.id, draft?.ref) { mutableStateOf(false) }
    var cancel by remember { mutableStateOf(false) }
    // Keep account/device/request identifiers process-local in ViewModel; never write them to savedInstanceState.
    val ui = model.setupUi
    var busyPicker by remember(draft?.request?.id) {
        mutableStateOf(ui.exportingKey != null || ui.exportingPassword != null || ui.pickingKind != null)
    }
    fun syncBusy() {
        busyPicker = ui.exportingKey != null || ui.exportingPassword != null || ui.pickingKind != null
    }
    LaunchedEffect(draft?.ref, draft?.request?.id, state.accounts) {
        if (draft != null) ui.staged = listOf(draft.ref.account, draft.ref.id, draft.ref.fingerprint, draft.request.id)
        else if (ui.staged != null && state.accounts.any { choice ->
            val slot = choice.pending ?: return@any false
            ui.staged == listOf(slot.account, slot.device, slot.fingerprint, slot.application?.id)
        }) {
            ui.staged = null
            back()
        }
    }

    val createKey = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/octet-stream")) { uri ->
        val request = ui.exportingKey
        ui.exportingKey = null
        syncBusy()
        if (uri != null && draft != null && draft.request.id == request && !draft.checked) {
            model.exportKeyBackup(uri, backupName, draft, recheck)
        }
    }
    val createPassword = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("text/plain")) { uri ->
        val request = ui.exportingPassword
        ui.exportingPassword = null
        syncBusy()
        if (uri != null && draft != null && draft.request.id == request && !draft.checked) {
            model.exportPasswordBackup(uri, passwordName, draft, recheck)
        }
    }
    val openDocument = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        val kind = ui.pickingKind
        ui.pickingKind = null
        syncBusy()
        if (uri == null) return@rememberLauncherForActivityResult
        when (kind) {
            "recover" -> if (!registering && draft == null) recoveryFile = uri
            "key" -> if (registering && draft != null && draft.exported && !draft.checked) manualKeyUri = uri
            "password" -> if (registering && draft != null && draft.exported && !draft.checked) manualPasswordUri = uri
        }
    }

    val saveKey = {
        if (draft != null && !draft.checked && state.idle && !busyPicker) {
            ui.exportingKey = draft.request.id
            syncBusy()
            try { createKey.launch(backupName) }
            catch (_: Exception) {
                ui.exportingKey = null
                syncBusy()
                model.report("DOCUMENT_UNAVAILABLE")
            }
        }
    }
    val launchSavePassword = {
        if (draft != null && !draft.checked && state.idle && !busyPicker) {
            if (!recheck.matches(draft)) {
                model.report("BACKUP_PASSWORD_LOST")
            } else {
                ui.exportingPassword = draft.request.id
                syncBusy()
                try { createPassword.launch(passwordName) }
                catch (_: Exception) {
                    ui.exportingPassword = null
                    syncBusy()
                    model.report("DOCUMENT_UNAVAILABLE")
                }
            }
        }
    }
    fun pickFile(kind: String, mime: String = "*/*") {
        if (!state.idle || busyPicker) return
        ui.pickingKind = kind
        syncBusy()
        try { openDocument.launch(arrayOf(mime)) }
        catch (_: Exception) {
            ui.pickingKind = null
            syncBusy()
            model.report("DOCUMENT_UNAVAILABLE")
        }
    }

    val close = {
        if (state.idle) {
            if (draft == null) back() else cancel = true
        }
    }
    BackHandler(onBack = close)
    val bytes = password.text.utf8Length(1024)
    val validRecoveryPassword = bytes in 16..1024

    // Start the reminder after both saved files have been verified.
    var countdown by remember(draft?.request?.id, draft?.checked) {
        mutableIntStateOf(if (registering && draft?.checked == true) REGISTRATION_REMINDER_SECONDS else 0)
    }
    if (registering && draft?.checked == true && countdown > 0) {
        LaunchedEffect(draft.request.id, draft.checked) {
            val start = SystemClock.elapsedRealtime()
            while (true) {
                val elapsedSeconds = ((SystemClock.elapsedRealtime() - start) / 1000L).toInt()
                val next = (REGISTRATION_REMINDER_SECONDS - elapsedSeconds).coerceAtLeast(0)
                countdown = next
                if (next == 0) break
                delay(100)
            }
        }
    }

    val currentStep = when {
        !registering -> 0
        draft == null -> 1
        !draft.exported -> 2
        !draft.checked -> 3
        else -> 4
    }

    SettingsPage(if (registering) stringResource(R.string.register) else stringResource(R.string.recover), close) {
        state.site?.let { site ->
            Row(
                Modifier.padding(horizontal = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Glyph(R.drawable.ic_lock, Modifier.size(14.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(site.authority, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (registering && !state.accountsUnavailable) {
            RegistrationStepBar(currentStep)
        }
        if (state.accountsUnavailable) {
            AccountReadNotice(state, model, if (registering) R.string.paused_registration else R.string.paused_recovery)
            return@SettingsPage
        }
        if (draft == null) {
            if (registering) {
                ItemHeading(stringResource(R.string.pick_nickname), stringResource(R.string.nickname_visibility), GullPose.Identity)
                FieldsWithActions(14.dp) {
                    SettingsCard {
                        NicknameField(name) { name = it }
                        Note(R.drawable.ic_shield, stringResource(R.string.registration_two_file_hint))
                    }
                    WideButton(stringResource(R.string.make_backup), R.drawable.ic_key, enabled = state.idle && validName(name.trim())) {
                        model.register(name, recheck)
                    }
                }
            } else {
                ItemHeading(stringResource(R.string.recover_from_file), stringResource(R.string.recovery_guide),
                    GullPose.Backup.takeUnless { WindowInsets.isImeVisible })
                FieldsWithActions(14.dp) {
                    SettingsCard {
                        BackupChoice(documents, recoveryFile) { pickFile("recover") }
                        HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                        RecoveryPassword(password, bytes)
                    }
                    WideButton(stringResource(R.string.read_recovery), R.drawable.ic_key,
                        enabled = state.idle && validRecoveryPassword && recoveryFile != null) {
                        val value = password.text.toString()
                        recoveryFile?.let { model.recover(it, value) }
                        password.clearText()
                    }
                }
                Detail(stringResource(R.string.recovery_prefer_pairing), Modifier.padding(horizontal = 4.dp))
            }
        } else if (registering && !draft.checked) {
            if (!draft.exported) {
                val lostTempPassword = draft.passwordFile == null && !recheck.matches(draft)
                if (lostTempPassword) {
                    Banner(
                        stringResource(R.string.backup_password_lost_title),
                        stringResource(R.string.backup_password_lost_detail),
                        warning = true,
                    ) {
                        Button({
                            recheck.clear()
                            model.dropDraft()
                        }, enabled = state.idle) {
                            Text(stringResource(R.string.restart_registration))
                        }
                    }
                } else {
                    ItemHeading(stringResource(R.string.save_two_backups_title), stringResource(R.string.save_two_backups_help), GullPose.Backup)
                    val savedCount = (if (draft.keyFile != null) 1 else 0) + (if (draft.passwordFile != null) 1 else 0)
                    StatusPill(stringResource(R.string.backup_files_progress, savedCount, 2), ChirpTone.Blue, icon = R.drawable.ic_file_document)
                    SettingsCard {
                        BackupFileRow(
                            icon = R.drawable.ic_key,
                            title = stringResource(R.string.recovery_key_file_label),
                            filename = draft.keyFile?.name ?: backupName,
                            saved = draft.keyFile != null,
                            tone = ChirpTone.Blue,
                        )
                        if (draft.keyFile == null) {
                            WideButton(stringResource(R.string.save_key_file), R.drawable.ic_key, enabled = state.idle && !busyPicker, click = saveKey)
                        } else {
                            ChirpSoftButton(saveKey, Modifier.fillMaxWidth(), enabled = state.idle && !busyPicker) {
                                Text(stringResource(R.string.save_key_again))
                            }
                        }
                    }
                    SettingsCard {
                        BackupFileRow(
                            icon = R.drawable.ic_shield,
                            title = stringResource(R.string.recovery_password_file_label),
                            filename = draft.passwordFile?.name ?: passwordName,
                            saved = draft.passwordFile != null,
                            tone = ChirpTone.Amber,
                        )
                        Detail(stringResource(R.string.password_file_separate_hint))
                        val openWarning = { warnPasswordExport = true }
                        if (draft.passwordFile == null && draft.keyFile == null) {
                            val available = state.idle && !busyPicker
                            val outline = if (available) Modifier.border(
                                .8.dp, LocalChirpTones.current.blue.border, MaterialTheme.shapes.medium,
                            ) else Modifier
                            ChirpSoftButton(openWarning, Modifier.fillMaxWidth().then(outline), enabled = available) {
                                Glyph(R.drawable.ic_shield, Modifier.size(20.dp))
                                Spacer(Modifier.width(8.dp))
                                Text(stringResource(R.string.save_password_file))
                            }
                        } else if (draft.passwordFile == null) {
                            WideButton(stringResource(R.string.save_password_file), R.drawable.ic_shield, enabled = state.idle && !busyPicker, click = openWarning)
                        } else {
                            ChirpSoftButton(openWarning, Modifier.fillMaxWidth(), enabled = state.idle && !busyPicker) {
                                Text(stringResource(R.string.save_password_again))
                            }
                        }
                    }
                    if (savedCount == 1) Detail(stringResource(R.string.save_both_before_verify))
                }
            } else {
                val needManual = manualMode || draft.needsManualReadBack ||
                    draft.keyFile?.uri == null || draft.passwordFile?.uri == null
                ItemHeading(
                    stringResource(R.string.read_again),
                    when {
                        typePasswordMode -> stringResource(R.string.verify_by_typing)
                        draft.needsManualReadBack -> stringResource(R.string.provider_no_readback_notice)
                        needManual -> stringResource(R.string.verify_manual_detail)
                        else -> stringResource(R.string.verify_saved_file_detail)
                    },
                    GullPose.Folder.takeUnless { typePasswordMode && WindowInsets.isImeVisible },
                )
                val savedFiles: @Composable () -> Unit = {
                    BackupFileRow(R.drawable.ic_key, stringResource(R.string.recovery_key_file_label),
                        draft.keyFile?.name ?: backupName, saved = true, tone = ChirpTone.Blue,
                        saveAgain = saveKey, enabled = state.idle && !busyPicker)
                    HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                    BackupFileRow(R.drawable.ic_shield, stringResource(R.string.recovery_password_file_label),
                        draft.passwordFile?.name ?: passwordName, saved = true, tone = ChirpTone.Amber,
                        saveAgain = if (recheck.matches(draft)) ({ warnPasswordExport = true }) else null,
                        enabled = state.idle && !busyPicker)
                }
                if (!needManual) {
                    SettingsCard { savedFiles() }
                    WideButton(stringResource(R.string.verify_saved_files), R.drawable.ic_check, enabled = state.idle && !busyPicker) {
                        model.verifyBackups(draft, recheck)
                    }
                    TextButton({ manualMode = true }, Modifier.fillMaxWidth(), enabled = state.idle && !busyPicker) {
                        Text(stringResource(R.string.choose_saved_files_manually))
                    }
                } else {
                    FieldsWithActions {
                        SettingsCard {
                            BackupChoice(documents, manualKeyUri, draft.keyFile?.name ?: backupName) { pickFile("key") }
                            HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                            if (!typePasswordMode) {
                                BackupChoice(documents, manualPasswordUri, draft.passwordFile?.name ?: passwordName, plainText = true) {
                                    pickFile("password", "text/*")
                                }
                                TextButton({ typePasswordMode = true }, Modifier.fillMaxWidth(), enabled = state.idle && !busyPicker) {
                                    Text(stringResource(R.string.enter_saved_password_instead))
                                }
                            } else {
                                PasswordField(
                                    password,
                                    R.string.backup_password,
                                    isError = password.text.isNotEmpty() && password.text.length != GENERATED_PASSWORD_LENGTH,
                                    supportingText = {
                                        Text(stringResource(if (password.text.length == GENERATED_PASSWORD_LENGTH)
                                            R.string.generated_password_match else R.string.generated_password_length_hint))
                                    },
                                )
                            }
                        }
                        if (!typePasswordMode) {
                            WideButton(
                                stringResource(R.string.verify_selected_files),
                                R.drawable.ic_check,
                                enabled = state.idle && !busyPicker && manualKeyUri != null && manualPasswordUri != null,
                            ) {
                                model.verifyBackups(draft, recheck, manualKeyUri, manualPasswordUri)
                            }
                        } else {
                            WideButton(
                                stringResource(R.string.check_file),
                                R.drawable.ic_check,
                                enabled = state.idle && !busyPicker && manualKeyUri != null && password.text.length == GENERATED_PASSWORD_LENGTH,
                            ) {
                                val value = password.text.toString()
                                manualKeyUri?.let { model.verifyBackupsWithTypedPassword(it, draft, value, recheck) }
                                password.clearText()
                            }
                            TextButton({ typePasswordMode = false }, Modifier.fillMaxWidth(), enabled = state.idle) {
                                Text(stringResource(R.string.pick_password_file_instead))
                            }
                        }
                    }
                    SettingsGroup {
                        SettingsDisclosure(R.drawable.ic_key, stringResource(R.string.saved_file_details), null) { savedFiles() }
                    }
                }
            }
        } else {
            ItemHeading(
                if (registering) stringResource(R.string.backup_ready_title) else stringResource(R.string.recovery_verified),
                if (registering) stringResource(R.string.backup_ready_verified) else stringResource(R.string.before_submit),
                GullPose.Key,
            )
            if (registering) {
                SettingsCard {
                    draft.request.name?.let { nickname ->
                        Text(stringResource(R.string.nickname) + "  " + nickname,
                            style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                        HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                    }
                    BackupFileRow(R.drawable.ic_key, stringResource(R.string.recovery_key_file_label),
                        draft.keyFile?.name ?: backupName, saved = true, tone = ChirpTone.Blue, checked = true)
                    HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                    BackupFileRow(R.drawable.ic_shield, stringResource(R.string.recovery_password_file_label),
                        draft.passwordFile?.name ?: passwordName, saved = true, tone = ChirpTone.Amber, checked = true)
                }
                Notice(
                    stringResource(R.string.keep_both_files_safe_title) + "\n" +
                        stringResource(R.string.keep_both_files_safe_detail),
                    icon = R.drawable.ic_shield,
                )
            }
            if (!registering) {
                SettingsCard {
                    Note(R.drawable.ic_check, stringResource(R.string.recovery_file_read),
                        color = LocalChirpTones.current.mint.ink)
                    CopyValue(stringResource(R.string.backup_account_id), draft.ref.account)
                }
                key(draft.request.id) {
                    SettingsGroup {
                        SettingsDisclosure(R.drawable.ic_fingerprint, stringResource(R.string.review_identifiers), null) {
                            CopyValue(stringResource(R.string.request_id), draft.request.id)
                            CopyValue(stringResource(R.string.device_fingerprint), draft.ref.fingerprint)
                            CopyValue(stringResource(R.string.device_id), draft.ref.id)
                        }
                    }
                }
                if (draft.replacing != null) Notice(stringResource(R.string.replace_review_hint))
                else if (draft.replacingActive != null) Notice(stringResource(R.string.active_identity_notice))
            }
            val submitLabel = if (registering) {
                if (countdown > 0) stringResource(R.string.submit_registration_countdown, countdown)
                else stringResource(R.string.submit_registration)
            } else {
                stringResource(if (draft.replacing != null || draft.replacingActive != null) R.string.confirm_replacement
                    else R.string.submit_review)
            }
            val waiting = registering && countdown > 0
            val review = draft.replacing != null || draft.replacingActive != null
            val icon = when {
                waiting -> R.drawable.ic_clock
                review -> R.drawable.ic_forward
                else -> R.drawable.ic_send
            }
            WideButton(submitLabel, icon, enabled = state.idle && !waiting) {
                if (review) submit = true
                else model.submit(draft)
            }
        }
    }

    if (warnPasswordExport && draft != null) Decision(
        title = stringResource(R.string.password_export_warning_title),
        action = stringResource(R.string.choose_separate_location),
        dismiss = { warnPasswordExport = false },
        confirm = {
            warnPasswordExport = false
            launchSavePassword()
        },
        enabled = state.idle && !busyPicker,
        icon = R.drawable.ic_shield, gull = GullPose.Privacy,
    ) {
        Notice(stringResource(R.string.password_export_warning_detail))
        Detail(stringResource(R.string.password_export_no_overwrite_hint))
    }

    if (cancel) Decision(stringResource(R.string.drop_setup), stringResource(R.string.abandon_setup), { cancel = false }, {
        cancel = false
        recheck.clear()
        model.dropDraft()
        back()
    }, enabled = state.idle, danger = true,
        dismissLabel = stringResource(if (registering) R.string.stay_in_registration else R.string.stay_in_recovery)) {
        Text(stringResource(when {
            !registering -> R.string.discard_recovery
            draft?.anySaved == true -> R.string.registration_exported_exit
            else -> R.string.discard_registration
        }))
    }

    if (submit && draft != null && !state.accountsUnavailable) Decision(
        stringResource(when {
            draft.replacing != null -> R.string.replace_draft_title
            registering -> R.string.submit_registration
            else -> R.string.submit_review
        }),
        stringResource(if (draft.replacing == null) R.string.submit else R.string.replace_and_submit),
        { submit = false },
        {
            submit = false
            model.submit(draft)
        },
        enabled = state.idle && (!registering || countdown == 0),
        danger = draft.replacing != null,
        icon = if (draft.replacing == null) R.drawable.ic_send else R.drawable.ic_notice,
        compactHeader = true,
    ) {
        if (draft.replacing != null) {
            Text(stringResource(R.string.replace_local))
            SettingsDisclosure(R.drawable.ic_account, stringResource(R.string.review_recovery_account), null) {
                CopyValue(stringResource(R.string.backup_account_id), draft.ref.account)
            }
        }
        draft.replacingActive?.let {
            Text(stringResource(R.string.active_identity_notice))
            CopyValue(stringResource(R.string.current_device_fingerprint), it.fingerprint)
        }
        draft.replacing?.let {
            CopyValue(stringResource(R.string.old_fingerprint), it.fingerprint)
        }
        CopyValue(stringResource(R.string.new_fingerprint), draft.ref.fingerprint)
        Detail(stringResource(R.string.stage_first))
    }
}

@Composable
private fun RegistrationStepBar(step: Int) {
    val tones = LocalChirpTones.current
    val colors = MaterialTheme.colorScheme
    val labels = listOf(R.string.register_step_name, R.string.register_step_save,
        R.string.register_step_check, R.string.register_step_send)
    Row(
        Modifier.fillMaxWidth().semantics(mergeDescendants = true) {},
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        for (i in 1..4) {
            val active = i == step
            val completed = i < step
            val ink = when {
                completed -> tones.mint.ink
                active -> colors.primary
                else -> colors.onSurfaceVariant
            }
            Column(Modifier.weight(1f).semantics { selected = active },
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Spacer(Modifier.fillMaxWidth().height(4.dp).clip(CircleShape)
                    .background(if (completed || active) ink else colors.surfaceContainerHighest))
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                    if (completed) Glyph(R.drawable.ic_check, Modifier.size(14.dp), tint = ink)
                    Text(stringResource(labels[i - 1]), color = ink, textAlign = TextAlign.Center,
                        style = MaterialTheme.typography.labelMedium, fontWeight = if (active) FontWeight.Bold else FontWeight.Medium)
                }
            }
        }
    }
}

@Composable
private fun BackupFileRow(
    icon: Int,
    title: String,
    filename: String,
    saved: Boolean,
    tone: ChirpTone,
    checked: Boolean = false,
    saveAgain: (() -> Unit)? = null,
    enabled: Boolean = true,
) {
    Row(
        Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        SettingIcon(if (checked) R.drawable.ic_check else icon, tone = if (checked) ChirpTone.Mint else tone)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            Text(filename, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (saveAgain != null) {
            TextButton(saveAgain, enabled = enabled, contentPadding = PaddingValues(horizontal = 6.dp)) {
                Text(stringResource(if (icon == R.drawable.ic_key) R.string.save_key_again else R.string.save_password_again),
                    style = MaterialTheme.typography.titleSmall)
            }
        } else if (saved) {
            StatusPill(stringResource(if (checked) R.string.file_checked_badge else R.string.file_saved_badge),
                if (checked) ChirpTone.Mint else ChirpTone.Blue)
        }
    }
}

@Composable
internal fun NicknameField(
    name: String, enabled: Boolean = true, requireName: Boolean = false,
    label: Int = R.string.nickname, unchanged: Boolean = false, change: (String) -> Unit,
) {
    val cleaned = name.trim()
    val invalid = (requireName || name.isNotEmpty()) && !validName(cleaned)
    val excess = cleaned.codePointCount(0, cleaned.length) - 80
    var focused by remember { mutableStateOf(false) }
    OutlinedTextField(name, { if (it.length <= 320) change(it) }, Modifier.fillMaxWidth().onFocusChanged { focused = it.isFocused },
        enabled = enabled, singleLine = true, shape = MaterialTheme.shapes.medium,
        colors = chirpInputColors(),
        keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, imeAction = ImeAction.Done),
        label = { Text(stringResource(label)) }, isError = invalid,
        placeholder = { Text(stringResource(R.string.nickname_example)) },
        supportingText = if (invalid || unchanged || focused) ({
            Text(when {
                excess > 0 -> stringResource(R.string.nickname_over_limit, excess)
                invalid -> stringResource(R.string.nickname_invalid)
                unchanged -> stringResource(R.string.nickname_change_required)
                excess >= -10 -> stringResource(R.string.nickname_remaining, -excess)
                else -> stringResource(R.string.nickname_limit)
            }, modifier = Modifier.fillMaxWidth(), textAlign = if (invalid || unchanged) TextAlign.Start else TextAlign.End)
        }) else null)
}

@Composable
private fun RecoveryPassword(value: TextFieldState, bytes: Int) {
    PasswordField(value, R.string.backup_password, isError = value.text.isNotEmpty() && bytes !in 16..1024,
        imeAction = ImeAction.Done,
        supportingText = {
            Text(stringResource(when {
                bytes < 0 -> R.string.password_long
                bytes in 1..15 -> R.string.password_short
                bytes > 0 -> R.string.password_match_file
                else -> R.string.password_limit
            }))
        })
}

@Composable
private fun BackupChoice(
    resolver: ContentResolver, file: Uri?, expected: String? = null, plainText: Boolean = false, select: () -> Unit,
) {
    // Show the provider's display name, never a raw URI or the suggested name of some other file.
    var pickedName by remember(file) { mutableStateOf("") }
    LaunchedEffect(file, resolver) {
        if (file != null) pickedName = resolver.documentDisplayName(file, "")
    }
    val filename = if (file == null) expected else pickedName.takeIf { it.isNotBlank() }
    val title = when {
        plainText -> R.string.recovery_password_file_label
        file == null && expected == null -> R.string.select_backup
        else -> R.string.recovery_key_file_label
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        if (plainText) SettingIcon(R.drawable.ic_key, tone = ChirpTone.Amber)
        else Image(painterResource(R.drawable.ic_file_chirpkey), null, Modifier.size(44.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(stringResource(title), style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            if (filename != null) Text(filename, style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        if (file != null) StatusPill(stringResource(R.string.file_picked_badge), ChirpTone.Mint)
        else if (expected != null) StatusPill(stringResource(R.string.file_to_pick), ChirpTone.Neutral)
    }
    val blue = LocalChirpTones.current.blue
    FilledTonalButton(
        onClick = select,
        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
        colors = ButtonDefaults.filledTonalButtonColors(
            containerColor = if (file == null) blue.container else MaterialTheme.colorScheme.surfaceContainer,
            contentColor = blue.ink,
        ),
        shape = MaterialTheme.shapes.medium,
    ) {
        Glyph(R.drawable.ic_file_document, Modifier.size(18.dp))
        Spacer(Modifier.width(8.dp))
        Text(stringResource(when {
            file != null -> R.string.choose_again
            plainText -> R.string.choose_password_file
            else -> R.string.choose_recovery_file
        }))
    }
}

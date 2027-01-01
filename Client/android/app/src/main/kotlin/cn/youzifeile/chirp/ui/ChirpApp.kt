@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class, androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package cn.youzifeile.chirp.ui

import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.tween
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorProducer
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.*
import cn.youzifeile.chirp.media.*
import kotlinx.coroutines.*

private enum class Home(val label: Int, val outline: Int, val filled: Int) {
    Rooms(R.string.rooms_tab, R.drawable.ic_waveform, R.drawable.ic_waveform_filled),
    Friends(R.string.friends_tab, R.drawable.ic_group_outlined, R.drawable.ic_group),
    Account(R.string.my_tab, R.drawable.ic_account, R.drawable.ic_account_filled),
    Admin(R.string.admin_tab, R.drawable.ic_tune, R.drawable.ic_tune),
}

internal enum class Page { Home, Register, Recover, Pair, LocalSettings, Profile, Audio, Logs, Storage, Licenses, Devices, Call, Chat }

private val Page.isRoom get() = this == Page.Call || this == Page.Chat
private val Page.requiresSite get() = this == Page.Register || this == Page.Recover || this == Page.Pair

private fun pageDepth(page: Page): Int = when (page) {
    Page.Home -> 0
    Page.Logs, Page.Storage, Page.Licenses -> 2
    else -> 1
}

@Composable
internal fun ChirpApp(activity: ComponentActivity, state: MainState, call: CallState, model: MainViewModel) {
    val signed = state.signed
    val controller = model.calls
    // The scenes sheet is shared by Friends, empty rooms, chat and the administration tabs.
    if (signed != null) {
        val scenes = LocalCoastalArt.current.gulls.getValue(GullSheet.Scenes)
        LaunchedEffect(scenes) { scenes.load(activity.assets) }
    }
    // A restored login has no old call, selection or administration action to resume.
    var selected by rememberSaveable(state.sessionId) { mutableStateOf(Home.Rooms) }
    val section = if (selected == Home.Admin && signed?.admin != true) Home.Rooms else selected
    var administration by rememberSaveable(state.sessionId) { mutableStateOf(AdminPage.Requests) }
    fun manage(tab: AdminPage) {
        if (signed?.admin != true) return
        administration = tab
        selected = Home.Admin
    }
    val roomSelection = remember(state.sessionId) { mutableStateOf<String?>(null) }
    val host = remember { SnackbarHostState() }
    val scope = rememberCoroutineScope()
    val muted = stringResource(R.string.microphone_denied_muted)
    call.permission?.let { ticket ->
        key(ticket) {
            CallPermission(activity, ticket, { controller.mayAsk(ticket) }) { result ->
                if (controller.state.value.permission === ticket) {
                    controller.permissionResult(ticket, result)
                    if (result == MicrophoneAccess.Denied || ticket.automatic && result == MicrophoneAccess.Settings)
                        scope.launch { host.showSnackbar(muted) }
                }
            }
        }
    }
    val exit = call.departure
    val left = stringResource(R.string.exit_confirmed)
    LaunchedEffect(exit, state.sessionId, call.phase) {
        if (exit?.status == ExitStatus.Confirmed && exit.reason == null && call.phase == CallPhase.Idle &&
            state.idle && signed != null && call.failure == null) {
            host.showSnackbar(left, withDismissAction = true, duration = SnackbarDuration.Short)
            controller.dismissDeparture(exit)
        }
    }
    val message = state.notice?.let { successLabel(it) }
    LaunchedEffect(message) {
        if (message != null) {
            host.showSnackbar(message, withDismissAction = true, duration = SnackbarDuration.Short)
            if (model.state.value.notice == state.notice) model.clearNotice()
        }
    }

    Surface(Modifier.fillMaxSize()) {
        Box(Modifier.fillMaxSize()) {
            key(state.sessionId, signed != null) {
                var page by rememberSaveable { mutableStateOf(Page.Home) }
                var previous by rememberSaveable { mutableStateOf(Page.Home) }
                var previousAudio by rememberSaveable { mutableStateOf(Page.Home) }
                // Keep call admission identifiers process-local; never write them to savedInstanceState.
                var audioEntry by remember(state.sessionId) { mutableStateOf(model.audioPageEntry) }
                val releasing = call.phase == CallPhase.Leaving
                val expiredAudio = page == Page.Audio && (audioEntry != call.entryID || releasing)
                val changingPreset = if (page == Page.Audio && !expiredAudio) {
                    val audio = controller.audio.state.collectAsStateWithLifecycle()
                    remember(audio) { derivedStateOf { audio.value.changingPreset } }.value
                } else false
                fun navigate(next: Page) {
                    if (page == next || changingPreset || next == Page.Audio && releasing) return
                    if (next.isRoom) roomSelection.value = null
                    if (next == Page.Audio) {
                        previousAudio = page
                        audioEntry = call.entryID
                        model.audioPageEntry = call.entryID
                    }
                    if (next == Page.Logs || next == Page.Storage || next == Page.Licenses) previous = page
                    page = next
                }
                fun back() {
                    if (changingPreset) return
                    page = when (page) {
                        Page.Chat -> if (call.chatVisible) Page.Call else { selected = Home.Rooms; Page.Home }
                        Page.Logs, Page.Storage, Page.Licenses -> previous
                        Page.Audio -> {
                            audioEntry = null
                            model.audioPageEntry = null
                            previousAudio
                        }
                        Page.Call, Page.Home -> { selected = Home.Rooms; Page.Home }
                        else -> Page.Home
                    }
                }
                val selectedRoom = roomSelection.value.takeIf { page == Page.Home && section == Home.Rooms }
                LaunchedEffect(state.sessionId, selectedRoom) { model.roomSelection(state.sessionId, selectedRoom) }
                BackHandler(page != Page.Home || section != Home.Rooms, ::back)
                LaunchedEffect(state.openedEntry, call.entryID, call.phase, changingPreset, expiredAudio) {
                    // A tap on the ongoing-call notification can arrive while
                    // the selected capture preset is still being applied.
                    if (changingPreset) return@LaunchedEffect
                    if (state.openedEntry != null && state.openedEntry == call.entryID && signed != null && !releasing) {
                        selected = Home.Rooms
                        roomSelection.value = null
                        page = Page.Call
                        model.entryShown()
                    } else if (expiredAudio && releasing && audioEntry != null && audioEntry == call.entryID &&
                        previousAudio.isRoom) {
                        // Keep the withdrawal page until the receipt selects the
                        // directory or the unfinished applicant's room preview.
                        page = Page.Call
                    } else if (expiredAudio || call.entryID == null && page.isRoom) {
                        val source = if (expiredAudio) previousAudio else page
                        if (source.isRoom) {
                            selected = Home.Rooms
                            roomSelection.value = call.leftRoom?.takeIf { id ->
                                signed?.lobby?.rooms?.any { it.id == id } == true
                            }
                        }
                        page = Page.Home
                    }
                }
                LaunchedEffect(page, state.siteReady, state.accountsUnavailable, state.setup == null) {
                    if (page.requiresSite && (!state.siteReady || state.accountsUnavailable && state.setup == null)) page = Page.Home
                }
                LaunchedEffect(state.receiptNotice, state.notice) {
                    if (signed == null && (state.receiptNotice != null || state.notice == Success.Paired)) page = Page.Home
                }
                // A link can arrive while diagnostics are being exported or a settings
                // dialog is open. Offer a way back without dropping that work or connecting.
                // Opening preferences from an existing preview must not announce that
                // same link again. Save only the prompt flag, never the invitation.
                val pendingSite = state.proposed?.takeIf { signed == null && !state.connected }
                var offerReview by rememberSaveable(pendingSite != null) {
                    mutableStateOf(pendingSite != null && page != Page.Home)
                }
                if (pendingSite != null && offerReview) {
                    val incomingText = stringResource(R.string.review_incoming_site)
                    val review = stringResource(R.string.check_site)
                    LaunchedEffect(pendingSite, page == Page.Home) {
                        if (page != Page.Home) {
                            val result = host.showSnackbar(incomingText, actionLabel = review, withDismissAction = true,
                                duration = SnackbarDuration.Long)
                            if (result == SnackbarResult.ActionPerformed) navigate(Page.Home)
                        }
                        offerReview = false
                    }
                }
                // Friend comparisons and invitations live exclusively on Call and Chat.
                val comparison = state.comparison?.takeUnless { it.kind == ComparisonKind.Friend }
                var minimized by remember(comparison?.id) { mutableStateOf(false) }
                BoxWithConstraints(Modifier.fillMaxSize()) {
                    val wide = maxWidth >= 680.dp || maxWidth >= 540.dp && maxHeight < 440.dp
                    // Don't animate a surface whose contents have already been invalidated.
                    fun unavailable(route: Page) = route.isRoom && call.room == null ||
                        route.requiresSite && !state.siteReady
                    val destination = when {
                        unavailable(page) -> Page.Home
                        // RoomScreen animates its own panes. Keep its header and document owner.
                        page == Page.Chat -> Page.Call
                        else -> page
                    }
                    DetailContent(
                        targetState = destination, label = "Chirp page",
                        depth = ::pageDepth, vertical = { it.isRoom },
                    ) { activePage ->
                        if (unavailable(activePage)) return@DetailContent
                        // Keep each page's navigation and insets in place until it leaves the screen.
                        val main = activePage == Page.Home && signed != null
                        val rail = main && wide
                        val showCall = call.room != null && signed != null && !activePage.isRoom
                        Row(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surface)) {
                            if (rail) HomeNavigation(section, signed, rail = true) { selected = it }
                            val navigation = main && !rail && !WindowInsets.isImeVisible
                            val strip = comparison?.takeIf { minimized }
                            val hasOverlay = strip != null || showCall || navigation
                            val density = LocalDensity.current
                            var overlayHeightPx by remember { mutableIntStateOf(0) }
                            var noticeHeightPx by remember { mutableIntStateOf(0) }
                            val noticeRoom = if (signed == null && page == activePage && host.currentSnackbarData != null) {
                                with(density) { noticeHeightPx.toDp() }
                            } else 0.dp
                            val overlay = BottomOverlay(
                                height = if (hasOverlay) with(density) { overlayHeightPx.toDp() } else 0.dp,
                                hasNavigation = navigation,
                            )
                            // The room already consumes the IME and system insets. A minimized device
                            // check is a separate row above them, never on top of the composer or call deck.
                            val roomStrip = if (activePage.isRoom && strip != null) overlay.height else 0.dp
                            Box(Modifier.weight(1f).fillMaxHeight()) {
                                Box(Modifier.fillMaxSize().padding(bottom = noticeRoom + roomStrip)) {
                                    CompositionLocalProvider(LocalBottomOverlay provides overlay) {
                                        when (activePage) {
                                            Page.Home -> if (signed == null) Welcome(activity, state, model, ::navigate) else {
                                                TabContent(
                                                    targetState = section,
                                                    modifier = Modifier.fillMaxSize(),
                                                    label = "Home tab",
                                                ) { activeTab ->
                                                    when (activeTab) {
                                                        Home.Rooms -> Rooms(state, call, model, roomSelection, { manage(AdminPage.Rooms) }) { navigate(Page.Call) }
                                                        Home.Friends -> Friends(state, model, inCall = call.room != null) { selected = Home.Rooms }
                                                        Home.Account -> Account(activity, state, model, ::navigate, inCall = call.room != null,
                                                            closingAudio = if (releasing) call.status() else null)
                                                        Home.Admin -> AdministrationScreen(state, model, administration, ::manage)
                                                    }
                                                }
                                            }
                                            Page.Register, Page.Recover, Page.Pair -> key(state.site?.key) {
                                                if (activePage == Page.Pair) NewDevice(state, model, ::back)
                                                else Setup(activity, activePage == Page.Register, state, model, back = ::back)
                                            }
                                            Page.LocalSettings -> LocalPreferences(activity, state, model, ::navigate, ::back)
                                            Page.Profile -> EditProfile(activity, state, model, ::back)
                                            Page.Devices -> Devices(activity, state, model, ::back)
                                            Page.Logs -> LogSettings(activity, back = ::back)
                                            Page.Storage -> StorageSettings(model, ::back)
                                            Page.Licenses -> LicensesScreen(::back)
                                            Page.Audio -> if (!expiredAudio) AudioSettings(activity, call, model, ::back)
                                            Page.Call, Page.Chat -> if (signed != null) key(call.entryID) {
                                                RoomScreen(activity, state, call, model, page == Page.Chat, ::navigate, ::back,
                                                    comparing = comparison != null && !minimized,
                                                    snackbars = host)
                                            }
                                        }
                                    }
                                }
                                // Keep the list scrollable under the dock. Fade the text just above
                                // the topmost control, including a return-to-call or verification bar.
                                Column(
                                    Modifier
                                        .align(Alignment.BottomCenter)
                                        .fillMaxWidth()
                                        .then(if (showCall || strip != null || !navigation) Modifier.imePadding() else Modifier)
                                        .then(if (activePage.isRoom && strip != null) Modifier.navigationBarsPadding() else Modifier),
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                ) {
                                    if (activePage == page && !activePage.isRoom) {
                                        SnackbarHost(
                                            hostState = host,
                                            modifier = if (hasOverlay) Modifier.padding(bottom = 4.dp)
                                                else Modifier.navigationBarsPadding().padding(bottom = 8.dp),
                                        ) { data ->
                                            Snackbar(data, modifier = Modifier.onSizeChanged { noticeHeightPx = it.height },
                                                actionOnNewLine = data.visuals.actionLabel == stringResource(R.string.open_download_page),
                                                shape = RoundedCornerShape(16.dp))
                                        }
                                    }
                                    if (hasOverlay) {
                                        val paper = MaterialTheme.colorScheme.surface
                                        Column(
                                            Modifier
                                                .fillMaxWidth()
                                                .onSizeChanged { overlayHeightPx = it.height }
                                                .drawBehind {
                                                    if (!activePage.isRoom) {
                                                        val fade = 12.dp.toPx()
                                                        drawRect(Brush.verticalGradient(0f to paper.copy(alpha = 0f),
                                                            1f to paper, startY = -fade, endY = 0f),
                                                            topLeft = Offset(0f, -fade), size = Size(size.width, fade))
                                                        drawRect(paper)
                                                    }
                                                },
                                        ) {
                                            if (strip != null) {
                                                VerificationStrip(strip, bottom = !showCall && !navigation && !activePage.isRoom,
                                                    cancel = { model.cancelComparison(strip.id) }) { minimized = false }
                                            }
                                            if (showCall) {
                                                ReturnToCall(call, bottom = !navigation,
                                                    navigationEnabled = !changingPreset) { navigate(Page.Call) }
                                            }
                                            if (navigation) HomeNavigation(section, signed, rail = false) { selected = it }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                val showsRefresh = page == Page.Devices || page == Page.Home && signed != null && section == Home.Admin
                val refreshingOutsideDirectory = state.busy == Operation.RefreshingRooms &&
                    (page != Page.Home || section != Home.Rooms || selectedRoom != null)
                if (!state.checkingOnWake && (refreshingOutsideDirectory || state.busy == Operation.Loading && !showsRefresh))
                    LinearProgressIndicator(Modifier.align(Alignment.TopCenter).statusBarsPadding().fillMaxWidth())
                state.reviewTarget?.takeIf { state.idle }?.let { target ->
                    val site = checkNotNull(state.site)
                    val application = checkNotNull(target.application)
                    val localOnly = state.failure?.code == "STAGED_NOT_SELECTED"
                    val title = if (localOnly) R.string.application_saved else R.string.pending_registration
                    Decision(stringResource(title), stringResource(R.string.show_registration),
                        model::clearFeedback, {
                            model.reviewApplication(site, target)
                            navigate(Page.Home)
                        }, enabled = !state.blocking, icon = R.drawable.ic_account) {
                        if (localOnly) StatusPill(stringResource(R.string.application_unsent), ChirpTone.Amber, icon = R.drawable.ic_clock)
                        Note(R.drawable.ic_link, site.authority)
                        Text(if (localOnly) stringResource(R.string.unsent_steps) else errorMessage(checkNotNull(state.failure)))
                        application.name?.let { name -> SensitiveSelection { Text(name, style = MaterialTheme.typography.titleMedium) } }
                        CopyValue(stringResource(R.string.account_id), target.account)
                        CopyValue(stringResource(R.string.request_id), application.id)
                        Detail(stringResource(R.string.review_only_no_login))
                    }
                }
                if (state.switching != null) SwitchPrompt(state.switching, state, call, model)
                if (state.intent != null) AdminConfirmation(state.intent, state, call, model)
                if (comparison != null && !minimized) key(comparison.id) {
                    CompareDevices(state, model, if (signed != null) ({ minimized = true }) else null)
                }
                // A failed switch in the room opens the picker with a retry message.
                // Only one surface should ask the user to deal with the route.
                val retryInPicker = page.isRoom && signed != null && call.room != null &&
                    call.entryID != null && call.chatVisible && call.phase != CallPhase.Leaving
                val inlineError = (page == Page.Home && section == Home.Rooms &&
                    state.entryDenialFor(roomSelection.value, call) != null) ||
                    (page == Page.Profile && state.failure?.avatarErrorTitle() != null)
                val failure = if (inlineError) null else state.failure ?:
                    call.failure?.takeUnless { retryInPicker && it.code == "AUDIO_ROUTE_UNAVAILABLE" }
                UpdateFeedback(activity, model, host,
                    inSettings = if (signed == null) page == Page.LocalSettings else page == Page.Home && section == Home.Account,
                    ready = !page.isRoom && state.idle && failure == null && state.deletionNotice == null &&
                        state.intent == null && state.switching == null && (comparison == null || minimized))
                if (state.deletionNotice != null && state.idle) {
                    AccountDeletionFeedback(state.deletionNotice, model::dismissDeletionNotice)
                } else if (failure != null && state.idle && state.reviewTarget == null) {
                    val dismiss = { if (state.failure != null) model.clearFeedback() else controller.clearError() }
                    val saved = state.savedSignInTarget
                    if (saved != null) {
                        LoginConfirmDialog(saved.site, saved.slot, state, model, dismiss)
                    } else if (failure.code == "MICROPHONE_PERMISSION") {
                        MicrophoneSettingsDialog(dismiss)
                    } else if (failure.code == "CLOCK_OFFSET" || failure.code == "CLOCK_UNAVAILABLE") {
                        ClockFeedback(state.clock, model::retryClock, dismiss)
                    } else if (failure.code == "AUDIO_ROUTE_UNAVAILABLE" && state.failure == null &&
                        page == Page.Home && signed != null && !state.blocking && call.chatVisible &&
                        call.room != null && call.canChangeOutput) {
                        // Keep the route error until the room picker opens. Never guess a replacement device.
                        Decision(stringResource(R.string.audio_route_failed), stringResource(R.string.audio_choose_again),
                            dismiss, { navigate(Page.Call) }, icon = R.drawable.ic_waveform, compactHeader = true,
                            dismissLabel = stringResource(R.string.close)) {
                            Text(stringResource(R.string.audio_retry_help))
                        }
                    } else if (failure.code in setOf("ADMIN_UNKNOWN", "RESTORED_CHANGE_UNKNOWN") &&
                        signed?.admin == true && page == Page.Home && !state.blocking) {
                        val inAdmin = section == Home.Admin
                        Decision(stringResource(R.string.admin_result_pending),
                            stringResource(if (inAdmin) R.string.admin_refresh_data else R.string.review_in_admin),
                            dismiss, {
                                dismiss()
                                if (inAdmin) model.loadAdmin() else manage(administration)
                            }, icon = R.drawable.ic_refresh, compactHeader = true,
                            dismissLabel = stringResource(R.string.close)) {
                            Text(errorMessage(failure))
                        }
                    } else ReadOnlyDialog(stringResource(when (failure.code) {
                        "ROOM_RELEASE_UNKNOWN" -> R.string.release_not_confirmed
                        "LEAVE_FAILED" -> R.string.switch_stopped
                        "RESERVATION_RELEASE_UNKNOWN" -> R.string.reservation_not_confirmed
                        CAPTURE_SILENCED -> R.string.mic_paused_title
                        "CLIENT_ADMIN_BAN_DENIED" -> R.string.admin_ban_failed
                        "RESTORED_CHANGE_UNKNOWN", "ADMIN_UNKNOWN" -> R.string.admin_result_pending
                        "AUDIO_ROUTE_UNAVAILABLE" -> R.string.audio_route_failed
                        else -> R.string.attention
                    }), dismiss, icon = if (failure.code == CAPTURE_SILENCED) R.drawable.ic_mic_off else R.drawable.ic_notice,
                        compactHeader = true,
                        dismissLabel = stringResource(if (failure.code == CAPTURE_SILENCED) R.string.ok else R.string.close)) {
                        SelectionContainer {
                            val status = exit?.takeIf { state.failure == null && it.reason?.code == failure.code }
                            val text = errorMessage(failure) + if (status == null) "" else "\n" + stringResource(status.status.label)
                            Text(text, Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                        }
                    }
                }
            }

            val restoring = state.busy == Operation.Recovering || state.busy == Operation.OpeningSavedSite
            state.busy?.takeUnless {
                state.checkingOnWake || restoring || it == Operation.Loading || it == Operation.RefreshingRooms
            }?.let { action ->
                if (action == Operation.Confirming && state.comparison != null) LinearProgressIndicator(Modifier.align(Alignment.TopCenter)
                    .statusBarsPadding().fillMaxWidth())
                else key(state.ticket) {
                    Progress(action, state.cancellingJoin, state.ticket) { model.cancelOperation(state.ticket) }
                }
            }
            if (state.checkingOnWake || restoring)
                ResumeScreen(activity, state.busy == null || restoring, { model.signInManually(state.ticket) },
                    openingSite = state.busy == Operation.OpeningSavedSite, recovering = state.busy == Operation.Recovering)
        }
    }
}

@Composable
private fun UpdateFeedback(
    activity: ComponentActivity, model: MainViewModel, host: SnackbarHostState, inSettings: Boolean, ready: Boolean,
) {
    val result = model.updates.status.collectAsStateWithLifecycle().value ?: return
    // Drop a manual result when its settings page closes, even if the request is still running.
    if (!inSettings && !(result is UpdateStatus.Available && result.automatic)) {
        LaunchedEffect(result) { model.updates.dismiss(result) }
        return
    }
    if (!ready) return
    val message = when (result) {
        UpdateStatus.Checking -> return
        UpdateStatus.Current -> stringResource(R.string.up_to_date)
        UpdateStatus.Failed -> stringResource(R.string.update_check_failed)
        is UpdateStatus.Available -> stringResource(R.string.update_available, result.version.display)
    }
    val action = if (result is UpdateStatus.Available) stringResource(R.string.open_download_page) else null
    LaunchedEffect(result, message) {
        val response = host.showSnackbar(message, actionLabel = action, withDismissAction = true,
            duration = if (action == null) SnackbarDuration.Short else SnackbarDuration.Long)
        model.updates.dismiss(result)
        if (response == SnackbarResult.ActionPerformed) activity.openProjectPage(DOWNLOAD_PAGE, model)
    }
}

@Composable
private fun Progress(action: Operation, cancelling: Boolean, ticket: OperationTicket, cancel: () -> Unit) {
    val switching = action == Operation.CheckingRoom || action == Operation.Switching
    val label = stringResource(if (cancelling) {
        if (switching) R.string.cancelling_switch else R.string.cancelling_join
    } else when (action) {
        Operation.Loading -> R.string.loading
        Operation.Connecting, Operation.OpeningSavedSite -> R.string.connecting_site
        Operation.Unlocking -> R.string.unlocking
        Operation.Recovering -> R.string.restoring_login
        Operation.Backup -> R.string.preparing_backup
        Operation.Reading -> R.string.checking_file
        Operation.Saving -> R.string.saving
        Operation.SavingProfile -> R.string.saving_profile
        Operation.Submitting -> R.string.submitting
        Operation.Checking -> R.string.checking_original
        Operation.RefreshingRooms -> R.string.refreshing_rooms
        Operation.CheckingExit -> R.string.checking_exit
        Operation.Joining -> R.string.requesting_place
        Operation.CheckingRoom -> R.string.check_destination
        Operation.Switching -> R.string.switching_rooms
        Operation.SigningOut -> R.string.signing_out
        Operation.DeletingAccount -> R.string.deleting_account
        Operation.PreparingPairing -> R.string.preparing
        Operation.CollectingDevice -> R.string.collecting_device
        Operation.PreparingAdmin -> R.string.preparing_admin
        Operation.ApplyingAdmin -> R.string.applying_admin
        Operation.PreparingVerification -> R.string.preparing_verification
        Operation.Confirming -> R.string.confirming
        Operation.Clearing -> R.string.clearing
        Operation.ClearingFiles -> R.string.cache_clearing
    })
    val cancellable = !cancelling && (action.joining || action == Operation.Unlocking || action == Operation.Connecting)
    ChirpDialog(
        onDismissRequest = { if (cancellable && !action.joining) cancel() },
        title = { Text(label, modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }) },
        text = {
            if (action.joining && ticket.roomName != null) {
                val room = if (ticket.defaultTitle) stringResource(R.string.default_room) else ticket.roomName
                Text(room, Modifier.fillMaxWidth().padding(bottom = 12.dp), textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                    style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            ActivityTrack()
        },
        confirmButton = {
            if (cancellable) TextButton(cancel) {
                Text(stringResource(when {
                    switching -> R.string.cancel_switch
                    action == Operation.Joining -> R.string.cancel_request
                    else -> R.string.cancel
                }))
            }
        },
        icon = if (cancelling) R.drawable.ic_stop else when (action) {
            Operation.Connecting, Operation.OpeningSavedSite -> R.drawable.ic_link
            Operation.Unlocking, Operation.Recovering, Operation.Confirming -> R.drawable.ic_lock
            Operation.Backup, Operation.Reading -> R.drawable.ic_key
            Operation.ClearingFiles -> R.drawable.ic_attach
            Operation.RefreshingRooms, Operation.Checking, Operation.CheckingExit -> R.drawable.ic_refresh
            Operation.Submitting -> R.drawable.ic_send
            Operation.SigningOut -> R.drawable.ic_logout
            Operation.Clearing -> R.drawable.ic_account
            Operation.DeletingAccount -> R.drawable.ic_delete
            Operation.Joining, Operation.CheckingRoom, Operation.Switching -> R.drawable.ic_waveform
            Operation.Loading, Operation.Saving -> R.drawable.ic_clock
            Operation.SavingProfile -> R.drawable.ic_account
            Operation.PreparingPairing, Operation.CollectingDevice -> R.drawable.ic_qr
            Operation.PreparingVerification -> R.drawable.ic_group_outlined
            Operation.PreparingAdmin, Operation.ApplyingAdmin -> R.drawable.ic_shield
        },
    )
}

/** Keep a visible segment even on the first frame and with animations disabled. */
@Composable
internal fun ActivityTrack() {
    val progress = rememberInfiniteTransition(label = "activity").animateFloat(
        initialValue = 0f, targetValue = 1f,
        animationSpec = infiniteRepeatable(tween(1100), repeatMode = RepeatMode.Reverse),
        label = "travel",
    )
    val blue = MaterialTheme.colorScheme.primary
    Spacer(Modifier.fillMaxWidth().height(6.dp).progressSemantics().drawBehind {
        val radius = CornerRadius(size.height / 2f)
        drawRoundRect(blue.copy(alpha = .18f), cornerRadius = radius)
        val length = size.width * .32f
        drawRoundRect(blue, Offset((size.width - length) * progress.value, 0f), Size(length, size.height), radius)
    })
}

@Composable
private fun HomeIcon(
    item: Home, selected: Boolean, renewal: Boolean,
    modifier: Modifier = Modifier, tint: ColorProducer? = null,
) {
    BadgedBox(badge = {
        if (item == Home.Admin && renewal) {
            Badge(Modifier.offset(x = 7.dp, y = (-3).dp)
                .border(1.dp, MaterialTheme.colorScheme.surfaceContainerLow, CircleShape).size(9.dp))
        }
    }) {
        val icon = if (selected) item.filled else item.outline
        if (tint == null) Glyph(icon, modifier.size(24.dp))
        else Icon(painterResource(icon), tint = tint, contentDescription = null, modifier = modifier)
    }
}

@Composable
private fun HomeNavigation(section: Home, user: SignedIn, rail: Boolean, choose: (Home) -> Unit) {
    val items = Home.entries.filter { it != Home.Admin || user.admin }
    val renewal = certificateReminder(user) != null
    val scheme = MaterialTheme.colorScheme
    val chirpPalette = LocalChirpPalette.current
    val view = LocalView.current
    // A labeled Material destination can clear the icon's semantics. Announce the
    // status on the selectable item so it is also read when a keyboard focuses it.
    val certificate = stringResource(R.string.cert_renew)
    fun badgeState(item: Home) = Modifier.semantics {
        if (item == Home.Admin && renewal) stateDescription = certificate
    }
    fun select(item: Home) {
        if (item != section) view.chirpHaptic()
        choose(item)
    }
    if (!rail) {
        val selectedIndex = items.indexOf(section).coerceAtLeast(0)
        val dockInset = if (items.size >= 4) 16.dp else 22.dp
        val activeFill = if (chirpPalette.dark) {
            scheme.primary.copy(alpha = .18f)
        } else {
            scheme.primary.copy(alpha = .10f)
        }
        val activeBorder = when {
            chirpPalette.highContrast -> BorderStroke(1.dp, scheme.primary.copy(alpha = .55f))
            chirpPalette.dark -> BorderStroke(0.5.dp, Color(0x24FFFFFF))
            else -> null
        }
        val capsuleBorder = when {
            chirpPalette.highContrast -> BorderStroke(1.dp, scheme.outlineVariant)
            chirpPalette.dark -> BorderStroke(0.75.dp, Color(0x32A9D0FF))
            else -> BorderStroke(0.75.dp, Color(0x2219385C))
        }
        Box(
            Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))
                .padding(start = dockInset, end = dockInset, top = 4.dp, bottom = 10.dp),
            contentAlignment = Alignment.Center,
        ) {
            Surface(
                modifier = Modifier
                    .widthIn(max = 420.dp)
                    .fillMaxWidth()
                    .chirpShadow(CircleShape, elevation = 7.dp),
                shape = CircleShape,
                color = scheme.surfaceContainerLow,
                border = capsuleBorder,
            ) {
                SlidingTabRow(
                    selectedIndex = selectedIndex,
                    tabCount = items.size,
                    modifier = Modifier.padding(5.dp),
                    indicator = Modifier.background(activeFill, CircleShape)
                        .then(if (activeBorder != null) Modifier.border(activeBorder, CircleShape) else Modifier),
                ) {
                    for (item in items) {
                        val isSelected = section == item
                        val tint by animateColorAsState(
                            targetValue = if (isSelected) scheme.primary else scheme.onSurfaceVariant,
                            animationSpec = tween(180),
                            label = "Home nav tint",
                        )
                        val iconScale by animateFloatAsState(
                            targetValue = if (isSelected) 1.05f else 1f,
                            animationSpec = tween(180),
                            label = "Home nav scale",
                        )
                        Column(
                            modifier = Modifier
                                .weight(1f)
                                .height(54.dp)
                                .clip(CircleShape)
                                .selectable(
                                    selected = isSelected,
                                    interactionSource = null,
                                    indication = ripple(),
                                    role = Role.Tab,
                                    onClick = { select(item) },
                                )
                                .then(badgeState(item))
                                .padding(horizontal = 4.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterVertically),
                        ) {
                            HomeIcon(item, isSelected, renewal, Modifier.size(23.dp).graphicsLayer {
                                scaleX = iconScale
                                scaleY = iconScale
                            }, tint = { tint })
                            Text(
                                stringResource(item.label),
                                color = { tint },
                                style = MaterialTheme.typography.labelSmall,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            }
        }
        return
    }
    val container = scheme.surfaceContainerLow
    val colors = NavigationRailItemDefaults.colors(
        indicatorColor = scheme.primary.copy(alpha = if (chirpPalette.dark) .18f else .10f),
        selectedIconColor = scheme.primary,
        selectedTextColor = scheme.primary,
        unselectedIconColor = scheme.onSurfaceVariant,
        unselectedTextColor = scheme.onSurfaceVariant,
    )
    Row {
        NavigationRail(containerColor = container) {
            Column(Modifier.verticalScroll(rememberScrollState()), horizontalAlignment = Alignment.CenterHorizontally) {
                if (!compactWindowHeight()) {
                    Spacer(Modifier.height(20.dp))
                    ChirpAppIcon()
                    Spacer(Modifier.height(36.dp))
                }
                for (item in items) NavigationRailItem(
                    selected = section == item,
                    onClick = { select(item) },
                    icon = { HomeIcon(item, section == item, renewal) },
                    modifier = badgeState(item),
                    label = {
                        Text(
                            stringResource(item.label),
                            fontWeight = FontWeight.SemiBold,
                        )
                    },
                    colors = colors,
                )
            }
        }
        VerticalDivider(thickness = 0.5.dp, color = chirpPalette.hairline)
    }
}

@Composable
internal fun ReturnToCall(call: CallState, bottom: Boolean, navigationEnabled: Boolean = true, open: () -> Unit) {
    val room = call.room ?: return
    val tones = LocalChirpTones.current
    val palette = LocalChirpPalette.current
    val highlight = call.highlightReturn
    val bg = if (highlight) roomCaution().first else tones.mint.container
    val fg = if (highlight) roomCaution().second else tones.mint.ink
    val border = if (highlight) tones.amber.border else tones.mint.border
    val pillShape = CircleShape
    val actionLabel = stringResource(if (call.chatVisible) R.string.back_to_room else call.returnLabel)
    val actionColor = if (navigationEnabled) fg else MaterialTheme.colorScheme.onSurface.copy(alpha = .38f)
    val status = when {
        call.held && call.resumingAudio -> stringResource(R.string.resuming_audio)
        call.held -> stringResource(R.string.return_to_resume)
        call.live -> call.microphoneStatus()
        call.switchingKeys && !call.wantsMic -> call.status() + " · " + stringResource(R.string.short_mic_off)
        else -> call.status()
    }
    val subtitle = if (highlight && call.live) stringResource(R.string.return_unchecked, status) else status
    Box(
        Modifier
            .fillMaxWidth()
            .then(if (bottom) Modifier.navigationBarsPadding() else Modifier)
            .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))
            .padding(horizontal = 18.dp, vertical = 5.dp),
        contentAlignment = Alignment.Center,
    ) {
        Surface(
            onClick = open,
            enabled = navigationEnabled,
            modifier = Modifier
                .widthIn(max = 420.dp)
                .fillMaxWidth()
                .heightIn(min = 48.dp)
                .chirpShadow(pillShape, elevation = if (palette.dark) 0.dp else 4.dp),
            shape = pillShape,
            color = bg,
            contentColor = fg,
            border = BorderStroke(if (palette.highContrast) 1.dp else .6.dp, border),
        ) {
            Row(
                Modifier.padding(horizontal = 15.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Box(Modifier.size(34.dp).background(fg.copy(alpha = .10f), CircleShape), contentAlignment = Alignment.Center) {
                    if (call.live && call.micRequested && !call.micOn && !call.systemMuted)
                        CircularProgressIndicator(Modifier.size(19.dp), strokeWidth = 2.dp, color = fg,
                            trackColor = fg.copy(alpha = .22f))
                    else Glyph(when {
                        call.held -> R.drawable.ic_speaker_off
                        !call.live && call.chatVisible && !call.wantsMic -> R.drawable.ic_mic_off
                        !call.live -> R.drawable.ic_waveform
                        call.micOn && !call.systemMuted -> R.drawable.ic_mic
                        else -> R.drawable.ic_mic_off
                    }, Modifier.size(20.dp), tint = fg)
                }
                Column(Modifier.weight(1f)) {
                    Text(room.title(), style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (subtitle != actionLabel) Text(subtitle, style = MaterialTheme.typography.labelMedium,
                        maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
                Text(
                    actionLabel,
                    color = actionColor,
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.Bold,
                )
                Glyph(R.drawable.ic_chevron, Modifier.size(16.dp), tint = actionColor)
            }
        }
    }
}

@Composable
private fun successLabel(result: Success) = stringResource(when (result) {
    Success.Issued -> R.string.device_issued
    Success.Paired -> R.string.device_saved
    Success.VerifiedLocally -> R.string.verified_locally
    Success.Forgotten -> R.string.forgotten_devices
    Success.Updated -> R.string.updated
    Success.Revoked -> R.string.revoked_done
    Success.Cleared -> R.string.local_cleared
    Success.FilesCleared -> R.string.cache_cleared
    Success.SignedOut -> R.string.signed_out
    Success.LoginRestored -> R.string.login_restored
    Success.Exported -> R.string.file_exported
    Success.Submitted -> R.string.admin_done
})

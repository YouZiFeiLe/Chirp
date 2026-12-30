@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class, androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package cn.youzifeile.chirp.ui

import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedContentTransitionScope.SlideDirection
import androidx.compose.animation.ContentTransform
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.core.tween
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.constrainHeight
import androidx.compose.ui.unit.dp
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.*

private enum class WelcomeStep { Saved, Connect, Accounts }

@Composable
internal fun Welcome(activity: ComponentActivity, state: MainState, model: MainViewModel, open: (Page) -> Unit) {
    LogScreen(LogEvent.login)
    val site = state.site
    val available = state.siteReady
    val showSavedCard = !available && state.proposed == null && !state.choosingSite && state.lastLogin != null
    val showTide = state.proposed == null && !available
    // Show the clock action in the foreground dialog only. Dismissing it restores
    // the inline notice if the clock still needs attention.
    val clockDialog = state.idle && (
        state.failure?.code == "CLOCK_OFFSET" || state.failure?.code == "CLOCK_UNAVAILABLE" ||
            (site != null && state.receiptNotice?.site == site && state.receiptNotice.receipt.state == "approved"))
    val sky = if (showTide) LocalTidePainting.current.sky else MaterialTheme.colorScheme.surface
    val paper = if (showTide && (showSavedCard || (state.sites.isEmpty() && state.site == null))) {
        MaterialTheme.colorScheme.surfaceContainerLow
    } else MaterialTheme.colorScheme.surface
    var confirmLogin by remember(site?.key, state.accounts) { mutableStateOf<IdentitySlot?>(null) }

    if (available) {
        BackHandler(state.idle && confirmLogin == null && state.receiptNotice == null &&
            state.discardReview == null && state.missingResubmit == null) {
            model.disconnect()
        }
    }

    val step = when {
        available && site != null -> WelcomeStep.Accounts
        showSavedCard -> WelcomeStep.Saved
        else -> WelcomeStep.Connect
    }

    FormPane {
        Scaffold(containerColor = paper, topBar = {
            ScreenBar("", brand = true, containerColor = sky, actions = {
                if (step == WelcomeStep.Accounts) {
                    TextButton(model::disconnect, enabled = state.idle) { Text(stringResource(R.string.other_site)) }
                    Spacer(Modifier.width(6.dp))
                }
                FilledTonalIconButton({ model.editSite(); open(Page.LocalSettings) }, enabled = state.idle,
                    colors = IconButtonDefaults.filledTonalIconButtonColors(
                        containerColor = MaterialTheme.colorScheme.surfaceContainerLow.copy(alpha = .82f),
                        contentColor = MaterialTheme.colorScheme.onSurface)) {
                    Glyph(R.drawable.ic_settings, Modifier.size(22.dp), label = stringResource(R.string.settings))
                }
                Spacer(Modifier.width(8.dp))
            })
        }) { padding ->
            // The connection dialog handles its own keyboard. Keep the artwork behind it still.
            val content = Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding)
            BoxWithConstraints(if (step == WelcomeStep.Connect) content else content.imePadding()) {
                val wide = maxWidth >= 840.dp && maxHeight >= 360.dp
                val cover = when {
                    wide || maxHeight < 460.dp || !showTide -> 0.dp
                    showSavedCard -> minOf(336.dp, maxHeight * .43f)
                    else -> minOf(448.dp, maxWidth * 1.08f, maxHeight * .54f)
                }
                val viewport = maxHeight
                val codeBackdrop = cover > 0.dp && step == WelcomeStep.Connect && state.siteInput != null
                Row(Modifier.fillMaxSize(), horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
                    if (wide) {
                        TideArtwork(TidePlacement.Welcome, Modifier.weight(1f).widthIn(max = 560.dp)
                            .fillMaxHeight().padding(24.dp).clip(MaterialTheme.shapes.extraLarge))
                    }
                    // Keep every form and picker at the same composition position while the
                    // keyboard appears, the last site changes or a connection is reviewed.
                    Layout(modifier = Modifier.then(if (wide) Modifier.weight(1.2f) else Modifier).widthIn(max = 560.dp)
                        .fillMaxHeight().verticalScroll(rememberScrollState()), content = {
                        if (cover > 0.dp) BoxWithConstraints {
                            if (maxHeight >= maxWidth * .78f) WelcomeArtwork(Modifier.fillMaxSize())
                            else TideArtwork(TidePlacement.Welcome, Modifier.fillMaxSize())
                        }
                        Column(Modifier.fillMaxWidth()
                            .background(paper, RoundedCornerShape(topStart = 30.dp, topEnd = 30.dp))
                            .padding(horizontal = if (cover > 0.dp) 22.dp else 16.dp,
                                vertical = if (cover > 0.dp) 22.dp else 10.dp),
                            verticalArrangement = Arrangement.spacedBy(16.dp)) {
                            if (!clockDialog && state.comparison?.minimized != false) ClockNotice(state.clock, model::retryClock)
                            AnimatedContent(
                                targetState = step,
                                transitionSpec = {
                                    val direction = if (targetState > initialState) SlideDirection.Start else SlideDirection.End
                                    ContentTransform(
                                        slideIntoContainer(direction, tween(220)),
                                        slideOutOfContainer(direction, tween(220)),
                                        sizeTransform = SizeTransform { _, _ -> tween(220) },
                                    )
                                },
                                label = "Welcome step",
                            ) { current ->
                                Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                                    when (current) {
                                        WelcomeStep.Accounts -> if (site != null) {
                                            ConnectedAccountPicker(site, state, model, open) { slot ->
                                                confirmLogin = slot
                                            }
                                        }
                                        WelcomeStep.Saved -> state.lastLogin?.let { saved ->
                                            SavedLoginView(activity, saved, state, model)
                                        }
                                        WelcomeStep.Connect -> Connect(activity, state, model)
                                    }
                                }
                            }
                        }
                    }) { children, constraints ->
                        // Measure the form once. Clock warnings and a saved site use
                        // the extra sky first, keeping all connection options in view.
                        val form = children.last().measure(constraints.copy(minHeight = 0))
                        val height = (viewport.roundToPx() - form.height)
                            .coerceIn(minOf(cover, 120.dp).roundToPx(), cover.roundToPx())
                        val pageHeight = constraints.constrainHeight(height + form.height)
                        // The separate code dialog owns focus. Keep the welcome form
                        // mounted, but cover it with the coast so a keyboard cannot
                        // leave fragments of the underlying heading peeking through.
                        val artHeight = if (codeBackdrop) pageHeight else height + 30.dp.roundToPx()
                        val artwork = if (cover > 0.dp) children.first().measure(
                            Constraints.fixed(form.width, artHeight)) else null
                        layout(form.width, pageHeight) {
                            artwork?.placeRelative(0, 0, zIndex = if (codeBackdrop) 1f else 0f)
                            form.placeRelative(0, height)
                        }
                    }
                }
            }
        }
    }

    if (site != null) {
        confirmLogin?.let { target ->
            LoginConfirmDialog(site, target, state, model) { confirmLogin = null }
        }
        state.receiptNotice?.takeIf { it.site == site && state.idle }?.let { notice ->
            val approved = state.approvedSignInTarget
            if (approved != null) LoginConfirmDialog(site, approved, state, model, model::dismissReceiptNotice)
            else ReceiptNoticeDialog(notice, state.clock, model::retryClock, model::dismissReceiptNotice)
        }
        state.missingResubmit?.takeIf { state.idle }?.let { missing ->
            MissingResubmitDialog(missing, state, model)
        }
        state.discardReview?.takeIf { it.site == site && state.idle }?.let { review ->
            DiscardReviewDialog(review, state, model)
        }
    }
}

@Composable
private fun SavedLoginView(activity: ComponentActivity, saved: SavedLogin, state: MainState, model: MainViewModel) {
    val lan = rememberLocalNetwork(activity) { model.continueSaved(saved, automatic = false) }
    Column(
        Modifier.fillMaxWidth().padding(vertical = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Box(
            Modifier
                .clip(CircleShape)
                .background(MaterialTheme.colorScheme.primary.copy(alpha = .10f))
                .padding(2.dp),
        ) {
            SavedPortrait(saved.slot.account, saved.slot.displayName, saved.avatarPng, size = 86.dp)
        }
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(
                saved.slot.displayName,
                style = MaterialTheme.typography.headlineMedium,
                fontWeight = FontWeight.SemiBold,
                textAlign = TextAlign.Center,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                Glyph(R.drawable.ic_lock, Modifier.size(14.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(
                    saved.site.authority,
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        if (lan.denied) Notice(stringResource(R.string.lan_login_denied), icon = R.drawable.ic_link)
        Spacer(Modifier.height(4.dp))
        WideButton(
            stringResource(R.string.continue_saved_login),
            R.drawable.ic_forward,
            enabled = state.idle && state.clock.ready,
        ) {
            if (saved.site.needsLocalAccess && !activity.hasLocalAccess()) lan.ask()
            else model.continueSaved(saved, automatic = false)
        }
        TextButton({ model.showSiteChooser(true) }, enabled = state.idle) {
            Text(stringResource(R.string.switch_site_or_account))
        }
    }
}

@Composable
private fun ConnectedAccountPicker(
    site: Site,
    state: MainState,
    model: MainViewModel,
    open: (Page) -> Unit,
    onRequestLogin: (IdentitySlot) -> Unit,
) {
    val firstAccount = !state.accountsUnavailable && state.accounts.isEmpty() && state.attempt == null && state.pickup == null
    SiteRow(site, firstAccount, state.accountsUnavailable)
    if (state.accountsUnavailable) {
        AccountReadNotice(state, model)
    } else {
        val registration: @Composable () -> Unit = {
            SettingRow(R.drawable.ic_person_add, stringResource(R.string.register_new_account), stringResource(R.string.register_hint),
                onClick = { open(Page.Register) }, enabled = state.idle, tone = ChirpTone.Blue, gull = GullPose.Identity)
        }
        if (firstAccount) {
            SettingsGroup { registration() }
        } else {
            SignIn(site, state, model, onRequestLogin)
        }
        val alternatives: @Composable ColumnScope.() -> Unit = {
            if (!firstAccount) {
                registration()
                SettingsDivider()
            }
            if (state.pickup == null && state.attempt == null) {
                SettingRow(R.drawable.ic_qr, stringResource(R.string.pair_this), stringResource(R.string.pair_hint),
                    onClick = { open(Page.Pair) }, enabled = state.idle, tone = ChirpTone.Mint, gull = GullPose.Laptop)
                SettingsDivider()
            }
            SettingRow(R.drawable.ic_key, stringResource(R.string.recover), stringResource(R.string.recover_hint),
                onClick = { open(Page.Recover) }, enabled = state.idle, tone = ChirpTone.Amber, gull = GullPose.Backup)
        }
        if (state.accounts.size > 1) {
            var expanded by remember(site) { mutableStateOf(false) }
            SettingsGroup {
                SettingRow(R.drawable.ic_person_add, stringResource(R.string.account_actions),
                    if (expanded) null else stringResource(if (state.pickup == null && state.attempt == null)
                        R.string.other_login_options else R.string.other_login_options_limited),
                    onClick = { expanded = !expanded }, expanded = expanded)
                DisclosureContent(expanded) {
                    Column {
                        SettingsDivider()
                        alternatives()
                    }
                }
            }
        } else if (!WindowInsets.isImeVisible) {
            // The only inline editor here is nickname correction. Keep both
            // decisions in focus until the keyboard closes.
            SettingsGroup(stringResource(if (firstAccount) R.string.already_have_account else R.string.account_actions), alternatives)
        }
    }
}

@Composable
private fun SiteRow(site: Site, firstAccount: Boolean, unavailable: Boolean) {
    val title = stringResource(when {
        unavailable -> R.string.local_accounts
        firstAccount -> R.string.add_account_title
        else -> R.string.choose_account_title
    })
    var details by remember(site) { mutableStateOf(false) }
    Surface(
        onClick = { details = true },
        modifier = Modifier.fillMaxWidth(),
        shape = MaterialTheme.shapes.large,
        border = LocalChirpPalette.current.cardBorder,
    ) {
        CoastalHeading(CoastScene.Beacon, minHeight = if (firstAccount) 174.dp else 114.dp) {
            Text(title, style = if (firstAccount) MaterialTheme.typography.headlineMedium else MaterialTheme.typography.headlineSmall,
                modifier = Modifier.semantics { heading() })
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(site.authority, Modifier.weight(1f, fill = false),
                    style = MaterialTheme.typography.titleSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Glyph(R.drawable.ic_info, Modifier.size(16.dp), label = stringResource(R.string.server_details),
                    tint = MaterialTheme.colorScheme.primary)
            }
            StatusPill(stringResource(R.string.verified_site), ChirpTone.Mint, icon = R.drawable.ic_shield)
        }
    }
    if (details) ChirpDialog({ details = false }, { Text(stringResource(R.string.server_details)) }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            StatusPill(stringResource(R.string.verified_site), ChirpTone.Mint, icon = R.drawable.ic_shield)
            SiteDetails(site)
        }
    }, confirmButton = { TextButton({ details = false }) { Text(stringResource(R.string.close)) } },
        icon = R.drawable.ic_link)
}

@Composable
internal fun AccountReadNotice(state: MainState, model: MainViewModel, paused: Int? = null) {
    val site = state.site ?: return
    SettingsCard {
        if (paused != null) {
            ItemHeading(stringResource(paused), stringResource(R.string.accounts_unavailable), GullPose.Privacy)
        } else {
            Text(stringResource(R.string.accounts_unavailable), style = MaterialTheme.typography.titleLarge,
                modifier = Modifier.semantics { heading() })
        }
        Note(R.drawable.ic_lock, stringResource(R.string.accounts_unavailable_detail))
        WideButton(stringResource(R.string.reread_accounts), R.drawable.ic_refresh, enabled = !state.blocking) {
            model.retryAccounts(site)
        }
    }
}

@Composable
private fun SignIn(site: Site, state: MainState, model: MainViewModel, onRequestLogin: (IdentitySlot) -> Unit) {
    if (state.accountsUnavailable) return AccountReadNotice(state, model)
    val interrupted = state.choice?.active?.takeIf { state.interrupted }
    if (state.interrupted && interrupted == null) {
        Banner(stringResource(R.string.resume_title), stringResource(R.string.resume_help), R.drawable.ic_lock) {
            WideButton(stringResource(R.string.resume_unlock), R.drawable.ic_unlock,
                enabled = state.clock.ready && state.idle, click = model::resumeLogin)
        }
    }
    state.pickup?.let { pickup ->
        PickupNotice(pickup, state, model)
    }
    state.attempt?.let { attempt ->
        AttemptNotice(attempt, state, model, allowDiscard = true)
    }
    // Prioritize the last signed-in identity and any pending tasks at the top.
    val ordered = state.accounts.sortedWith(
        compareByDescending<AccountChoice> { row ->
            val saved = state.lastLogin
            saved != null && row.active != null && saved.matches(site, row.active)
        }.thenByDescending { it.id == state.selected }
            .thenByDescending { it.pending != null },
    ).let { rows -> if (interrupted == null) rows else rows.sortedByDescending { it.active == interrupted } }
    // The pairing card already offers a checked sign-in and full details for this exact slot.
    val paired = state.attempt?.savedIn(state.accounts)?.takeIf { state.pickup == null && state.comparison == null }
    for ((index, row) in ordered.withIndex()) {
        row.pending?.takeUnless { it == paired }?.let { pending ->
            key("pending-${pending.account}-${pending.device}") {
                PendingIdentity(pending, state, model, onRequestLogin)
            }
        }
        row.active?.takeUnless { it == paired && it != interrupted }?.let { active ->
            key("active-${active.account}-${active.device}") {
                val preferred = ordered.size == 1 || state.lastLogin?.matches(site, active) == true
                ActiveIdentityCard(site, active, hasPending = row.pending != null,
                    primary = index == 0 && preferred && !state.interrupted, state, onRequestLogin,
                    resume = if (interrupted == active) model::resumeLogin else null)
            }
        }
    }
}

@Composable
private fun ActiveIdentityCard(
    site: Site,
    slot: IdentitySlot,
    hasPending: Boolean,
    primary: Boolean,
    state: MainState,
    onRequestLogin: (IdentitySlot) -> Unit,
    resume: (() -> Unit)? = null,
) {
    var details by remember(slot) { mutableStateOf(false) }
    val isLastLogin = state.lastLogin?.matches(site, slot) == true
    SettingsCard {
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            SavedPortrait(slot.account, slot.displayName, state.savedAvatarFor(slot), size = 48.dp)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(slot.displayName, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (resume != null) {
                    StatusPill(stringResource(R.string.resume_title), ChirpTone.Amber)
                } else if (hasPending) {
                    StatusPill(stringResource(R.string.existing_identity), ChirpTone.Blue)
                } else if (isLastLogin) {
                    StatusPill(stringResource(R.string.last_sign_in_badge), ChirpTone.Mint)
                }
            }
            IconButton({ details = true }) {
                Glyph(R.drawable.ic_info, Modifier.size(20.dp), label = stringResource(R.string.login_identity_details),
                    tint = MaterialTheme.colorScheme.primary)
            }
        }
        if (state.promoted?.sameIdentity(slot) == true) {
            Note(R.drawable.ic_check, stringResource(R.string.sign_in_saved_identity, slot.displayName),
                color = LocalChirpTones.current.mint.ink)
        }
        val label = stringResource(if (hasPending) R.string.use_active else R.string.unlock_sign_in)
        if (resume != null) {
            Detail(stringResource(R.string.resume_help))
            WideButton(stringResource(R.string.resume_unlock), R.drawable.ic_unlock,
                enabled = state.clock.ready && state.idle, click = resume)
            TextButton({ onRequestLogin(slot) }, Modifier.fillMaxWidth(), enabled = state.clock.ready && state.idle) {
                Text(stringResource(R.string.sign_in_again))
            }
        } else if (primary && !hasPending) {
            WideButton(label, R.drawable.ic_unlock, enabled = state.clock.ready && state.idle) { onRequestLogin(slot) }
        } else {
            val enabled = state.clock.ready && state.idle
            val colors = MaterialTheme.colorScheme
            OutlinedButton({ onRequestLogin(slot) }, Modifier.fillMaxWidth().heightIn(min = 48.dp), enabled = enabled,
                shape = MaterialTheme.shapes.medium,
                colors = ButtonDefaults.outlinedButtonColors(containerColor = colors.primary.copy(
                    alpha = if (LocalChirpPalette.current.dark) .13f else .07f),
                    contentColor = colors.primary),
                border = BorderStroke(1.dp, colors.primary.copy(alpha = if (enabled) .68f else .15f))) {
                Glyph(R.drawable.ic_unlock, Modifier.size(18.dp))
                Spacer(Modifier.width(8.dp))
                Text(label)
            }
        }
    }
    if (details) ReadOnlyDialog(stringResource(R.string.login_identity_details), { details = false }, R.drawable.ic_info, gull = GullPose.Identity) {
        Text(slot.displayName, style = MaterialTheme.typography.titleMedium)
        CopyValue(stringResource(R.string.account_id), slot.account)
        CopyValue(stringResource(R.string.device_id), slot.device)
        CopyValue(stringResource(R.string.device_fingerprint), slot.fingerprint)
    }
}

@Composable
internal fun LoginConfirmDialog(
    site: Site,
    slot: IdentitySlot,
    state: MainState,
    model: MainViewModel,
    onDismiss: () -> Unit,
) {
    val form = slot.application?.takeIf { slot.pending }
    val registering = form?.registering == true
    val approval = state.receiptFor(slot)?.takeIf { form != null && it.state == "approved" && it.matches(form, slot) }
    val name = approval?.name?.takeIf(::validName) ?: slot.displayName
    var autoSignIn by remember(site.key, slot, state.lastLogin) {
        mutableStateOf(LaunchLoginGate.defaultFor(site, slot, state.lastLogin))
    }
    val replacing = state.replacedIdentity(slot)
    val actionLabel = stringResource(when {
        replacing != null -> R.string.replace_and_login
        registering -> R.string.activate
        else -> R.string.sign_in
    })
    Decision(
        title = stringResource(if (approval != null) R.string.request_approved else R.string.confirm_sign_in_title),
        action = actionLabel,
        dismiss = onDismiss,
        confirm = {
            onDismiss()
            model.login(slot, autoSignIn)
        },
        enabled = state.idle && state.clock.ready,
        dismissLabel = stringResource(if (approval != null) R.string.sign_in_later else R.string.cancel),
        icon = if (approval != null) R.drawable.ic_check else R.drawable.ic_unlock,
        compactHeader = true,
    ) {
        LoginIdentity(site, slot, state, name)
        if (state.savedSignInTarget != null) Text(errorMessage(checkNotNull(state.failure)))
        if (approval != null) Text(stringResource(R.string.approved_instructions))
        if (form != null && approval == null) {
            Text(stringResource(if (form.registering) R.string.check_activation_effect else R.string.check_recovery_effect))
        }
        replacing?.let { ReplacementWarning(it) }
        if (!registering) Note(R.drawable.ic_info, stringResource(R.string.sign_in_effect))
        LoginReferences(slot, form, share = approval != null)
        SettingsToggle(stringResource(R.string.auto_sign_in_next_time), autoSignIn, enabled = state.idle) {
            autoSignIn = it
        }
    }
}

@Composable
internal fun LoginIdentity(site: Site, slot: IdentitySlot, state: MainState, name: String = slot.displayName) {
    val unnamed = slot.name.isNullOrBlank() && slot.application?.name.isNullOrBlank() && name == slot.displayName
    val kind = when {
        slot.pending && slot.application == null -> R.string.paired_device
        slot.pending && slot.application?.registering == false -> R.string.recovered_identity
        !slot.pending && state.accounts.any { it.pending != null && it.active?.sameIdentity(slot) == true } ->
            R.string.existing_identity
        else -> null
    }
    CoastalHeading(CoastScene.Sail, night = CoastScene.Tide) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (unnamed) {
                GullIllustration(GullPose.Key, size = 46.dp)
                Column(Modifier.weight(1f)) {
                    Text(stringResource(kind ?: R.string.local_identity),
                        style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Text(stringResource(R.string.login_short_account, name), style = MaterialTheme.typography.labelMedium,
                        maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                }
            } else {
                SavedPortrait(slot.account, name, state.savedAvatarFor(slot), size = 46.dp)
                Column(Modifier.weight(1f)) {
                    Text(name, style = MaterialTheme.typography.titleLarge, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    if (kind != null) Text(stringResource(kind), style = MaterialTheme.typography.labelLarge)
                }
            }
        }
        Note(R.drawable.ic_lock, site.authority)
    }
}

@Composable
internal fun LoginReferences(slot: IdentitySlot, form: ApplicationRecord? = null, share: Boolean = false, paired: Boolean = false) {
    val title = stringResource(when {
        paired || form?.registering == false -> R.string.check_paired_identity
        form != null -> R.string.check_request_reference
        else -> R.string.login_identity_details
    })
    ReferenceDetails(title, slot) {
        if (form != null) CopyValue(stringResource(R.string.request_id), form.id, share = share)
        if (paired || form?.registering == false) {
            CopyValue(stringResource(R.string.device_id), slot.device)
            CopyValue(stringResource(R.string.new_fingerprint), slot.fingerprint, share = share)
        } else CopyValue(stringResource(R.string.device_fingerprint), slot.fingerprint, share = share)
        if (form?.registering != true) CopyValue(stringResource(R.string.account_id), slot.account)
    }
}

@Composable
internal fun ReferenceDetails(title: String, identity: Any, content: @Composable ColumnScope.() -> Unit) {
    var expanded by remember(identity) { mutableStateOf(false) }
    val detailsState = stringResource(if (expanded) R.string.settings_expanded else R.string.settings_collapsed)
    TextButton(
        onClick = { expanded = !expanded },
        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).semantics { stateDescription = detailsState },
        contentPadding = PaddingValues(horizontal = 4.dp, vertical = 2.dp),
    ) {
        Glyph(R.drawable.ic_device_details, Modifier.size(18.dp))
        Spacer(Modifier.width(8.dp))
        Text(title, Modifier.weight(1f))
        DisclosureArrow(expanded)
    }
    DisclosureContent(expanded) {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp), content = content)
    }
}

@Composable
internal fun PendingIdentity(
    slot: IdentitySlot,
    state: MainState,
    model: MainViewModel,
    onRequestLogin: (IdentitySlot) -> Unit,
) {
    val request = slot.application
    val receipt = state.receiptFor(slot)
    val missing = state.missing?.sameIdentity(slot) == true
    var details by remember(slot) { mutableStateOf(false) }
    var newName by remember(slot) { mutableStateOf(request?.name.orEmpty()) }
    var correction by remember(slot) { mutableStateOf<String?>(null) }
    val correcting = request?.correcting == true
    val kindLabel = when {
        request == null -> stringResource(R.string.paired_pending)
        request.registering -> stringResource(R.string.registration_short)
        else -> stringResource(R.string.recovery_short)
    }
    val statusText = when {
        request == null -> stringResource(R.string.paired_pending)
        correcting -> stringResource(R.string.correct_registration)
        missing -> stringResource(R.string.not_found_request)
        receipt?.state == "pending" -> stringResource(R.string.pending_review)
        receipt?.state == "approved" -> stringResource(R.string.request_approved)
        receipt?.state == "rejected" -> stringResource(R.string.request_rejected)
        state.busy == Operation.Submitting -> stringResource(R.string.application_on_device)
        else -> stringResource(R.string.request_unconfirmed)
    }
    val statusTone = when {
        receipt?.state == "approved" -> ChirpTone.Mint
        receipt?.state == "rejected" || correcting || missing -> ChirpTone.Rose
        else -> ChirpTone.Amber
    }
    val detailsLabel = stringResource(if (request != null) R.string.application_details else R.string.paired_identity_details)
    SettingsCard {
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            GullIllustration(
                if (request == null || receipt?.state == "approved") GullPose.Key else GullPose.Mail,
                size = 50.dp,
            )
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                Text(slot.displayName, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                StatusPill(
                    text = if (request == null) statusText else "$kindLabel · $statusText",
                    tone = statusTone,
                    maxLines = 3,
                    emphasize = correcting || receipt?.state == "rejected",
                    modifier = Modifier.semantics { heading(); liveRegion = LiveRegionMode.Polite },
                )
            }
            TextButton({ details = true }, contentPadding = PaddingValues(horizontal = 6.dp, vertical = 8.dp)) {
                Text(detailsLabel)
                Glyph(R.drawable.ic_chevron, Modifier.size(16.dp))
            }
        }
        if (receipt?.state == "pending") Detail(stringResource(R.string.pending_card_help))
        if (receipt?.state == "approved") Detail(stringResource(
            if (request?.registering == true) R.string.activate_this_account else R.string.sign_in_recovered_help))
        if (request != null && !correcting && receipt == null && !missing && state.busy != Operation.Submitting) {
            Detail(stringResource(R.string.check_before_retry))
        }
        when {
            request == null -> {
                WideButton(stringResource(R.string.pair_login), R.drawable.ic_unlock, enabled = state.idle && state.clock.ready) {
                    onRequestLogin(slot)
                }
                TextButton({ model.prepareDiscard(slot) }, enabled = state.idle) {
                    Text(stringResource(R.string.discard_staged), color = MaterialTheme.colorScheme.error)
                }
            }
            correcting -> {
                Detail(stringResource(R.string.correct_registration_help))
                FieldsWithActions {
                    NicknameField(newName, label = R.string.corrected_name, unchanged = newName.trim() == request.name) { newName = it }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically) {
                        Button({ correction = newName.trim() }, Modifier.heightIn(min = 48.dp),
                            enabled = state.idle && validName(newName.trim()) && newName.trim() != request.name) {
                            Text(stringResource(R.string.confirm_nickname))
                        }
                        TextButton({ model.prepareDiscard(slot) }, Modifier.heightIn(min = 48.dp), enabled = state.idle) {
                            Text(stringResource(R.string.discard_application), color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
            receipt?.state == "approved" -> {
                WideButton(
                    stringResource(if (request.registering) R.string.activate else R.string.recovered_sign_in),
                    R.drawable.ic_unlock,
                    enabled = state.idle && state.clock.ready,
                ) { onRequestLogin(slot) }
            }
            receipt?.state == "rejected" -> {
                Detail(stringResource(R.string.rejected_record_hint))
                TextButton({ model.prepareDiscard(slot) }, enabled = state.idle) {
                    Glyph(R.drawable.ic_delete, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.error)
                    Spacer(Modifier.width(6.dp))
                    Text(stringResource(R.string.remove_application_record), color = MaterialTheme.colorScheme.error)
                }
            }
            missing -> {
                Detail(stringResource(R.string.original_request_hint))
                WideButton(stringResource(R.string.check_before_resubmit), R.drawable.ic_refresh, enabled = state.idle) {
                    model.checkRequest(slot)
                }
                TextButton({ model.prepareDiscard(slot) }, enabled = state.idle) {
                    Text(stringResource(R.string.discard_application), color = MaterialTheme.colorScheme.error)
                }
            }
            state.busy == Operation.Submitting -> Unit
            else -> {
                // Highlight checking progress as the primary step before approval.
                WideButton(stringResource(R.string.check_status), R.drawable.ic_refresh, enabled = state.idle) {
                    model.checkRequest(slot)
                }
                TextButton({ model.prepareDiscard(slot) }, enabled = state.idle) {
                    Text(stringResource(R.string.discard_application), color = MaterialTheme.colorScheme.error)
                }
            }
        }
    }
    if (details) ReadOnlyDialog(detailsLabel, { details = false }, R.drawable.ic_info,
        gull = if (request == null || receipt?.state == "approved") GullPose.Key else GullPose.Mail) {
        Text(slot.displayName, style = MaterialTheme.typography.titleMedium)
        StatusPill(if (request == null) statusText else "$kindLabel · $statusText", statusTone, maxLines = 3)
        if (request != null && receipt != null) Detail(stringResource(R.string.pending_reference_help))
        if (request != null) CopyValue(stringResource(R.string.request_id), request.id, share = receipt != null)
        CopyValue(stringResource(R.string.device_fingerprint), slot.fingerprint, share = receipt != null)
        CopyValue(stringResource(R.string.account_id), slot.account)
    }
    correction?.let { name ->
        Decision(stringResource(R.string.submit_correction), stringResource(R.string.submit), { correction = null }, {
            correction = null
            model.correctName(slot, name)
        }, enabled = state.idle && correcting, icon = R.drawable.ic_info) {
            Text(name, style = MaterialTheme.typography.titleLarge)
            Text(stringResource(R.string.correction_check))
            SettingsDisclosure(R.drawable.ic_fingerprint, stringResource(R.string.application_details), null) {
                request?.let { CopyValue(stringResource(R.string.request_id), it.id) }
                CopyValue(stringResource(R.string.device_fingerprint), slot.fingerprint)
            }
        }
    }
}

@Composable
private fun ReceiptNoticeDialog(notice: ReceiptNotice, clock: ClockReading, retryClock: () -> Unit, onDismiss: () -> Unit) {
    val receipt = notice.receipt
    val registering = receipt.kind == "register"
    val approved = receipt.state == "approved"
    val rejected = receipt.state == "rejected"
    val title = stringResource(when {
        registering && approved -> R.string.registration_approved_title
        registering && rejected -> R.string.registration_rejected_title
        registering && notice.checked -> R.string.registration_pending_title
        registering -> R.string.registration_submitted_title
        approved -> R.string.recovery_approved_title
        rejected -> R.string.recovery_rejected_title
        notice.checked -> R.string.recovery_pending_title
        else -> R.string.application_receipt_title
    })
    val detail = stringResource(when {
        approved && !clock.ready -> R.string.approval_needs_clock
        registering && approved -> R.string.registration_approved_detail
        registering && rejected -> R.string.registration_rejected_detail
        registering && notice.checked -> R.string.registration_pending_detail
        registering -> R.string.registration_submitted_detail
        approved -> R.string.recovery_approved_detail
        rejected -> R.string.recovery_rejected_detail
        else -> R.string.pending_instructions
    })
    ChirpDialog(
        onDismissRequest = onDismiss,
        icon = if (approved) R.drawable.ic_check else R.drawable.ic_notice,
        destructive = rejected,
        gull = when {
            approved -> GullPose.Key
            rejected -> null
            else -> GullPose.Mail
        },
        title = { Text(title) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                if (receipt.name.isNotBlank()) {
                    Text(stringResource(R.string.receipt_person, receipt.name),
                        style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                }
                Text(detail)
                if (approved) ClockNotice(clock, retryClock)
                ReferenceDetails(stringResource(R.string.check_request_reference), receipt) {
                    if (!rejected) Detail(stringResource(R.string.reference_use))
                    CopyValue(stringResource(R.string.request_id), receipt.id, share = true)
                    CopyValue(stringResource(R.string.device_fingerprint), receipt.fingerprint, share = true)
                }
            }
        },
        confirmButton = { TextButton(onDismiss) { Text(stringResource(R.string.ok)) } },
    )
}

@Composable
private fun MissingResubmitDialog(slot: IdentitySlot, state: MainState, model: MainViewModel) {
    Decision(
        title = stringResource(R.string.application_not_received_title),
        action = stringResource(R.string.retry_original),
        dismiss = model::dismissMissingResubmit,
        confirm = { model.resubmitRequest(slot) },
        enabled = state.idle && slot.application?.correcting == false,
        icon = R.drawable.ic_send,
    ) {
        RequestSubject(slot, state.site)
        Text(stringResource(R.string.retry_original_effect))
        slot.application?.let { CopyValue(stringResource(R.string.request_id), it.id) }
        CopyValue(stringResource(R.string.device_fingerprint), slot.fingerprint)
    }
}

@Composable
private fun RequestSubject(slot: IdentitySlot, site: Site?) {
    val request = slot.application
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(slot.displayName, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
        if (site != null) Note(R.drawable.ic_link, site.authority)
        if (request != null) Detail(stringResource(if (request.registering) R.string.registration_request else R.string.recovery_request))
    }
}

@Composable
private fun DiscardReviewDialog(review: DiscardReview, state: MainState, model: MainViewModel) {
    val slot = review.slot
    val registering = slot.application?.registering == true
    val rejected = review.status == DiscardStatus.Rejected ||
        (review.status == DiscardStatus.NonRegistration && state.receiptFor(slot)?.state == "rejected")
    val title = stringResource(when {
        rejected -> R.string.remove_record_title
        review.status == DiscardStatus.Missing -> R.string.remove_missing_request
        registering -> R.string.discard_registration_title
        slot.application != null -> R.string.discard_recovery_title
        else -> R.string.discard_paired_title
    })
    val confirmLabel = stringResource(when {
        rejected -> R.string.remove_application_record
        slot.application != null -> R.string.discard_application
        else -> R.string.discard
    })
    val keep = stringResource(if (!rejected && slot.application != null) R.string.keep_application else R.string.cancel)
    Decision(
        title = title,
        action = confirmLabel,
        dismiss = model::dismissDiscardReview,
        confirm = { model.confirmDiscard(review) },
        enabled = state.idle,
        danger = true,
        dismissLabel = keep,
        icon = R.drawable.ic_delete,
    ) {
        RequestSubject(slot, state.site)
        when (review.status) {
            DiscardStatus.Pending -> {
                Notice(stringResource(R.string.discard_pending_registration_warning), isError = true)
                Detail(stringResource(R.string.contact_admin_if_needed))
            }
            DiscardStatus.Rejected -> Text(stringResource(R.string.discard_rejected_registration_detail))
            DiscardStatus.Missing -> Text(stringResource(R.string.discard_missing_registration_detail))
            DiscardStatus.NonRegistration -> Text(stringResource(when {
                rejected -> R.string.remove_rejected_recovery
                slot.application != null -> R.string.discard_recovery_effect
                else -> R.string.discard_staged_effect
            }))
        }
        if (slot.application == null) Detail(stringResource(R.string.device_ending, slot.device.takeLast(6)))
        ReferenceDetails(stringResource(if (slot.application == null) R.string.check_paired_identity
            else R.string.check_request_reference), slot) {
            if (slot.application == null) CopyValue(stringResource(R.string.device_id), slot.device)
            else CopyValue(stringResource(R.string.request_id), slot.application.id)
            CopyValue(stringResource(R.string.device_fingerprint), slot.fingerprint)
        }
    }
}

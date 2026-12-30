@file:OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class, androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package cn.youzifeile.chirp.ui

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.selection.selectable
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.data.*
import cn.youzifeile.chirp.data.AdminAction.Member.Operation as MemberOp
import cn.youzifeile.chirp.media.*
import java.text.DateFormat
import java.util.Date

internal enum class AdminPage(val label: Int) {
    Requests(R.string.admin_requests), Members(R.string.admin_members), Rooms(R.string.admin_rooms), Site(R.string.admin_site)
}

@Composable
internal fun AdministrationScreen(state: MainState, model: MainViewModel, selected: AdminPage, choose: (AdminPage) -> Unit) {
    val user = state.signed?.takeIf { it.admin } ?: return
    val data = state.adminData
    val refresh = PageRefresh(state, !state.blocking && state.failure == null, model::loadAdmin)
    RefreshOnEntry(state.sessionId, refresh)
    val bottomPadding = floatingBottomPadding()
    var editingRoom by remember(state.sessionId, selected) { mutableStateOf<String?>(null) }
    val editor = data?.rooms?.firstOrNull { it.id == editingRoom }
    FormPane {
        Scaffold(
            contentWindowInsets = WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Top),
            topBar = {
                val typing = WindowInsets.isImeVisible
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    val heading = if (typing && editor != null) stringResource(R.string.editing_named_room, editor.title(), editor.id)
                        else stringResource(R.string.administration)
                    ScreenBar(heading, largeTitle = !typing,
                        subtitle = state.site?.authority?.takeUnless { typing }, actions = {
                        if (data != null) TextButton(
                            onClick = refresh.action,
                            modifier = Modifier.heightIn(min = 48.dp),
                            enabled = refresh.enabled,
                            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 6.dp),
                        ) {
                            if (refresh.loading) CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                            else Glyph(R.drawable.ic_refresh, Modifier.size(16.dp))
                            Spacer(Modifier.width(4.dp))
                            Text(stringResource(if (refresh.loading) R.string.refreshing_admin else R.string.refresh),
                                color = if (refresh.loading) MaterialTheme.colorScheme.primary else LocalContentColor.current)
                        }
                    })
                    Box(Modifier.widthIn(max = 800.dp)) { AdminTabs(selected, data, choose) }
                }
            },
        ) { padding ->
            PageContent(padding, refresh, progressInToolbar = data != null) {
                Column(Modifier.widthIn(max = 800.dp).fillMaxHeight().fillMaxWidth()) {
                    if (data == null) {
                        if (state.idle) {
                            EmptyState(stringResource(R.string.refresh_required),
                                stringResource(R.string.refresh_detail), gull = GullPose.Search)
                            Button(refresh.action, Modifier.align(Alignment.CenterHorizontally).heightIn(min = 48.dp),
                                enabled = refresh.enabled) {
                                Glyph(R.drawable.ic_refresh, Modifier.size(18.dp))
                                Spacer(Modifier.width(8.dp))
                                Text(stringResource(R.string.refresh))
                            }
                        }
                        return@Column
                    }
                    TabContent(
                        targetState = selected,
                        modifier = Modifier.fillMaxSize(),
                        label = "Admin tab",
                    ) { activeAdminTab ->
                        var filter by remember(activeAdminTab) { mutableStateOf("") }
                        val searching = filter.isNotBlank()
                        val list = rememberLazyListState()
                        fun search(value: String) {
                            // The search row has a stable key. Reset its anchor when clearing to show creation controls again.
                            if (searching && value.isBlank()) list.requestScrollToItem(0)
                            filter = value
                        }
                        LazyColumn(
                            Modifier.fillMaxSize().padding(bottom = bottomPadding +
                                if (editor != null && !WindowInsets.isImeVisible) 10.dp else 0.dp),
                            state = list,
                            contentPadding = PaddingValues(16.dp, 10.dp, 16.dp, 18.dp),
                            verticalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            val staleWindow = data.maintenance != state.maintenance
                            if (state.adminNeedsRefresh || activeAdminTab == AdminPage.Site && staleWindow) item("stale") {
                                Banner(stringResource(R.string.refresh_required), stringResource(R.string.refresh_detail),
                                    icon = R.drawable.ic_refresh) {
                                    Button(model::loadAdmin, Modifier.heightIn(min = 48.dp), enabled = !state.blocking) {
                                        Text(stringResource(R.string.refresh))
                                    }
                                }
                            }
                            if (state.maintenance.active && (activeAdminTab != AdminPage.Site || staleWindow))
                                item("maintenance") { MaintenanceNotice(state.maintenance) }
                            if (activeAdminTab != AdminPage.Site && !searching) item("site-notices") {
                                certificateReminder(user)?.let { expiry ->
                                    val date = DateFormat.getDateInstance(DateFormat.MEDIUM).format(Date(expiry * 1000))
                                    val swatch = LocalChirpTones.current.amber
                                    Surface({ choose(AdminPage.Site) }, Modifier.fillMaxWidth().heightIn(min = 48.dp),
                                        color = swatch.container, contentColor = swatch.ink, shape = MaterialTheme.shapes.medium) {
                                        Row(Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                                            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                            Glyph(R.drawable.ic_key, Modifier.size(19.dp))
                                            Text(stringResource(R.string.site_expiry_link, date), Modifier.weight(1f),
                                                style = MaterialTheme.typography.bodyMedium)
                                            Glyph(R.drawable.ic_chevron, Modifier.size(18.dp))
                                        }
                                    }
                                }
                            }
                            when (activeAdminTab) {
                                AdminPage.Requests -> {
                                    // While filtering, leave space for results even with a certificate warning.
                                    if (!searching || data.requests.isEmpty()) item("gate") {
                                        SettingsGroup {
                                            Row(Modifier.padding(horizontal = 16.dp, vertical = 14.dp),
                                                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                                GullIllustration(GullPose.Identity, size = 46.dp)
                                                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                                    Text(stringResource(if (data.open) R.string.registration_open else R.string.registration_closed),
                                                        style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                                                    Text(stringResource(if (data.open) R.string.registration_gate_open else R.string.registration_gate_closed),
                                                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                                }
                                                ChirpSoftButton(
                                                    { model.prepareAdmin(AdminAction.Registration(!data.open)) },
                                                    enabled = state.canManage,
                                                    contentPadding = PaddingValues(horizontal = 12.dp)
                                                ) {
                                                    Text(stringResource(if (data.open) R.string.close_registration else R.string.open_registration),
                                                        style = MaterialTheme.typography.titleSmall)
                                                }
                                            }
                                        }
                                    }
                                    if (data.requests.isEmpty()) item("empty") {
                                        EmptyState(stringResource(R.string.no_requests),
                                            stringResource(if (data.open) R.string.no_requests_hint else R.string.no_requests_closed),
                                            gull = GullPose.Mail)
                                    } else {
                                        item("search") { SearchField(filter, stringResource(R.string.search_admin_requests), change = ::search) }
                                        val query = DirectorySearch(filter)
                                        val matches = data.requests.filter { row ->
                                            query.label(row.name) || query.identifier(row.account) ||
                                                query.identifier(row.id) || query.identifier(row.fingerprint)
                                        }
                                        if (matches.isEmpty()) item("no-match") {
                                            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                                                EmptyState(stringResource(R.string.no_match),
                                                    stringResource(R.string.change_search), gull = GullPose.Search)
                                                if (filter.isNotEmpty()) TextButton({ filter = "" }, Modifier.heightIn(min = 48.dp)) {
                                                    Text(stringResource(R.string.clear_search))
                                                }
                                            }
                                        }
                                        if (searching && matches.isNotEmpty()) item("matches") {
                                            Detail(stringResource(R.string.matched_requests, matches.size), Modifier.padding(horizontal = 6.dp))
                                        }
                                        items(matches, key = { it.id }) { row -> RequestCard(row, model, state.canManage) }
                                    }
                                }
                                AdminPage.Members -> {
                                    item("search") { SearchField(filter, stringResource(R.string.search_devices), change = ::search) }
                                    val query = DirectorySearch(filter)
                                    val matches = data.devices.filter { row ->
                                        query.label(row.name) || query.identifier(row.account) || query.identifier(row.id) ||
                                            query.identifier(row.fingerprint)
                                    }
                                    if (matches.isEmpty()) item("empty") {
                                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                                            EmptyState(stringResource(R.string.no_matching_device),
                                                stringResource(R.string.change_search), gull = GullPose.Search)
                                            if (filter.isNotEmpty()) TextButton({ filter = "" }, Modifier.heightIn(min = 48.dp)) {
                                                Text(stringResource(R.string.clear_search))
                                            }
                                        }
                                    }
                                    if (matches.isNotEmpty()) item("device-count") {
                                        if (searching) Detail(stringResource(R.string.matched_devices, matches.size), Modifier.padding(horizontal = 6.dp))
                                        else SectionHeading(pluralStringResource(R.plurals.registered_device_count, data.devices.size, data.devices.size))
                                    }
                                    items(matches, key = { it.id }) { row -> AdminDevice(row, state, model) }
                                }
                                AdminPage.Rooms -> {
                                    if (!searching || data.rooms.isEmpty()) item("create") {
                                        if (editor == null) RoomEditor(null, state, model)
                                        else SettingsGroup {
                                            SettingRow(R.drawable.ic_plus, stringResource(R.string.create_room),
                                                onClick = { editingRoom = null; list.requestScrollToItem(0) }, expanded = false)
                                        }
                                    }
                                    if (data.rooms.isNotEmpty()) {
                                        item("search") {
                                            SearchField(filter, stringResource(R.string.search_admin_rooms)) {
                                                editingRoom = null
                                                search(it)
                                            }
                                        }
                                    }
                                    val query = DirectorySearch(filter)
                                    val matches = data.rooms.filter { room ->
                                        query.label(room.name) || query.label(room.description) || query.identifier(room.id)
                                    }
                                    if (data.rooms.isNotEmpty() && matches.isEmpty()) item("no-match") {
                                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                                            EmptyState(stringResource(R.string.no_match),
                                                stringResource(R.string.change_search), gull = GullPose.Search)
                                            if (filter.isNotEmpty()) TextButton({ filter = "" }, Modifier.heightIn(min = 48.dp)) {
                                                Text(stringResource(R.string.clear_search))
                                            }
                                        }
                                    }
                                    if (searching && matches.isNotEmpty()) item("matches") {
                                        Detail(stringResource(R.string.matched_rooms, matches.size), Modifier.padding(horizontal = 6.dp))
                                    }
                                    items(matches, key = { it.id }) { room ->
                                        RoomEditor(room, state, model, highlightId = searching && query.identifier(room.id),
                                            expanded = room.id == editingRoom,
                                            toggle = { editingRoom = if (editingRoom == room.id) null else room.id })
                                    }
                                }
                                AdminPage.Site -> item("site") {
                                    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                                        if (!staleWindow) WindowEditor(data.maintenance, state, model)
                                        user.certificateExpiry?.let { expiry ->
                                            val reminder = certificateReminder(user) != null
                                            val formatted = DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.LONG)
                                                .format(Date(expiry * 1000))
                                            SettingsCard(title = stringResource(R.string.admin_certificate),
                                                containerColor = if (reminder && !staleWindow) LocalChirpTones.current.amber.container
                                                    else MaterialTheme.colorScheme.surfaceContainerLow) {
                                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                                    GullIllustration(GullPose.License, size = 56.dp)
                                                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                                        if (reminder) {
                                                            Text(stringResource(R.string.cert_renew), style = MaterialTheme.typography.titleMedium,
                                                                color = LocalChirpTones.current.amber.ink)
                                                            Text(stringResource(R.string.admin_certificate_valid_until, formatted),
                                                                style = MaterialTheme.typography.bodyMedium,
                                                                color = LocalChirpTones.current.amber.ink)
                                                            Text(stringResource(R.string.admin_certificate_renew),
                                                                style = MaterialTheme.typography.bodySmall,
                                                                color = LocalChirpTones.current.amber.ink)
                                                        } else {
                                                            Text(stringResource(R.string.admin_certificate_valid_until, formatted))
                                                            Detail(stringResource(R.string.admin_certificate_operator))
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        state.site?.let { site ->
                                            val details = remember(site) { BringIntoViewRequester() }
                                            Column(Modifier.fillMaxWidth().bringIntoViewRequester(details).padding(bottom = 12.dp)) {
                                                SettingsGroup {
                                                    SettingsDisclosure(R.drawable.ic_shield, stringResource(R.string.server_details), site.authority,
                                                        onExpanded = { details.bringIntoView() }) {
                                                        SiteDetails(site)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun AdminTabs(selected: AdminPage, data: AdminData?, choose: (AdminPage) -> Unit) {
    val colors = MaterialTheme.colorScheme
    val track = if (LocalChirpPalette.current.dark) colors.surfaceContainerLow else colors.surfaceContainer
    val highlight = if (LocalChirpPalette.current.dark) colors.surfaceContainerHighest else colors.surfaceContainerLow
    val pages = AdminPage.entries
    Surface(Modifier.padding(horizontal = 16.dp, vertical = 4.dp), color = track, shape = MaterialTheme.shapes.large) {
        SlidingTabRow(selected.ordinal, pages.size, modifier = Modifier.padding(4.dp),
            indicator = Modifier.chirpShadow(MaterialTheme.shapes.large, 2.dp)
                .background(highlight, MaterialTheme.shapes.large)) {
            pages.forEach { page ->
                val active = page == selected
                val icon = when (page) {
                    AdminPage.Requests -> R.drawable.ic_file_document
                    AdminPage.Members -> R.drawable.ic_group_outlined
                    AdminPage.Rooms -> R.drawable.ic_waveform
                    AdminPage.Site -> R.drawable.ic_tune
                }
                val tint = if (active) colors.primary else colors.onSurfaceVariant
                Column(Modifier.weight(1f).clip(MaterialTheme.shapes.large)
                    .selectable(selected = active, role = Role.Tab, onClick = { choose(page) })
                    .heightIn(min = 58.dp).padding(horizontal = 2.dp, vertical = 5.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterVertically)) {
                    BadgedBox(badge = {
                        val requests = data?.requests?.size ?: 0
                        if (page == AdminPage.Requests && requests > 0) {
                            Badge(Modifier.offset(x = 6.dp, y = (-3).dp), containerColor = colors.primary) {
                                Text(if (requests > 99) "99+" else requests.toString())
                            }
                        }
                    }) { Glyph(icon, Modifier.size(20.dp), tint = tint) }
                    Text(stringResource(page.label), color = tint, style = MaterialTheme.typography.labelMedium,
                        fontWeight = if (active) FontWeight.Bold else FontWeight.Medium)
                }
            }
        }
    }
}

@Composable
private fun RequestCard(row: Receipt, model: MainViewModel, enabled: Boolean) {
    val recovery = row.kind == "recover"
    var expanded by remember(row) { mutableStateOf(false) }
    val disclosure = stringResource(if (expanded) R.string.settings_expanded else R.string.settings_collapsed)
    SettingsGroup {
        Column(Modifier.fillMaxWidth().clickable(role = Role.Button, onClickLabel = stringResource(R.string.request_references)) {
            expanded = !expanded
        }.semantics { stateDescription = disclosure }.padding(horizontal = 16.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                Avatar(row.account, row.name, null, null, 44.dp, padded = false)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(row.name, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold,
                        maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text(stringResource(R.string.request_number_short, row.id.take(10) + "…"),
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                StatusPill(stringResource(if (recovery) R.string.recovery_request else R.string.registration_request),
                    if (recovery) ChirpTone.Amber else ChirpTone.Blue)
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Note(R.drawable.ic_fingerprint, stringResource(R.string.request_references),
                    Modifier.weight(1f), color = MaterialTheme.colorScheme.primary)
                DisclosureArrow(expanded, MaterialTheme.colorScheme.primary)
            }
        }
        DisclosureContent(expanded) {
            Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Detail(stringResource(R.string.approval_hint))
                CopyValue(stringResource(R.string.request_id), row.id)
                CopyValue(stringResource(R.string.device_fingerprint), row.fingerprint)
                CopyValue(stringResource(R.string.account_id), row.account)
            }
        }
        if (!expanded) Detail(stringResource(R.string.approval_check_first),
            Modifier.padding(start = 16.dp, end = 16.dp, bottom = 6.dp))
        Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, bottom = 14.dp, top = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            ChirpSoftButton({ model.prepareAdmin(AdminAction.Decision(row, false)) },
                Modifier.weight(1f), enabled = enabled) { Text(stringResource(R.string.reject)) }
            Button({ model.prepareAdmin(AdminAction.Decision(row, true)) },
                Modifier.weight(1f).heightIn(min = 48.dp), enabled = enabled, shape = MaterialTheme.shapes.medium) {
                Text(stringResource(R.string.approve))
            }
        }
    }
}

@Composable
private fun AdminDevice(row: RegisteredDevice, state: MainState, model: MainViewModel) {
    var expanded by remember(row) { mutableStateOf(false) }
    val own = state.signed?.ref
    val owner = when {
        row.id == own?.id && row.account == own.account -> stringResource(R.string.this_device)
        row.account == own?.account -> stringResource(R.string.own_account)
        else -> null
    }
    val status = stringResource(when {
        row.banned -> R.string.banned
        row.revoked -> R.string.revoked
        else -> R.string.registered
    })
    SettingsGroup {
        val inactive = row.banned || row.revoked
        val fingerprint = stringResource(R.string.fingerprint_prefix, row.fingerprint.shortID())
        SettingRow(R.drawable.ic_account, row.name,
            listOfNotNull(owner.takeIf { inactive }, status.takeUnless { inactive }, fingerprint).joinToString(" · "),
            onClick = { expanded = !expanded }, expanded = expanded,
            value = if (inactive) status else owner,
            valueBesideTitle = true,
            valueColor = if (inactive) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.primary,
            avatar = { UserAvatar(state, row.account) })
        DisclosureContent(expanded) {
            Column(Modifier.padding(horizontal = 18.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)) {
                HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                CopyValue(stringResource(R.string.device_fingerprint), row.fingerprint)
                SettingsDisclosure(R.drawable.ic_info, stringResource(R.string.admin_device_details), null) {
                    CopyValue(stringResource(R.string.account_id), row.account)
                    CopyValue(stringResource(R.string.device_id), row.id)
                }
                ChirpSoftButton({ model.prepareAdmin(AdminAction.Member(row, MemberOp.Reset)) },
                    Modifier.fillMaxWidth(), enabled = state.canManage) {
                    Text(MemberOp.Reset.title())
                }
                if (!row.banned) {
                    HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
                    Notice(stringResource(if (row.revoked) R.string.admin_ban_account_only else R.string.admin_bans_permanent), isError = true)
                    if (!row.revoked) BanRow(MemberOp.BanDevice, state.canManage) {
                        model.prepareAdmin(AdminAction.Member(row, MemberOp.BanDevice))
                    }
                    BanRow(MemberOp.Ban, state.canManage) {
                        model.prepareAdmin(AdminAction.Member(row, MemberOp.Ban))
                    }
                }
            }
        }
    }
}

@Composable
private fun BanRow(operation: MemberOp, enabled: Boolean, click: () -> Unit) {
    val device = operation == MemberOp.BanDevice
    val colors = MaterialTheme.colorScheme
    TextButton(click, Modifier.fillMaxWidth().heightIn(min = 48.dp), enabled = enabled,
        colors = ButtonDefaults.textButtonColors(contentColor = colors.error),
        contentPadding = PaddingValues(horizontal = 6.dp, vertical = 8.dp)) {
        Glyph(if (device) R.drawable.ic_fingerprint else R.drawable.ic_account, Modifier.size(19.dp))
        Spacer(Modifier.width(10.dp))
        Text(operation.title())
        Spacer(Modifier.width(12.dp))
        Text(stringResource(if (device) R.string.ban_one_device else R.string.ban_all_devices),
            Modifier.weight(1f), style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
        Glyph(R.drawable.ic_chevron, Modifier.size(16.dp), tint = colors.onSurfaceVariant)
    }
}

@Composable
private fun WindowEditor(window: Maintenance, state: MainState, model: MainViewModel) {
    var input by remember(window) { mutableStateOf("30") }
    val minutes = input.toIntOrNull()
    val overdue = window.active && window.awaitingEnd(wallSeconds(window.deadlineAt))
    SettingsCard(title = stringResource(R.string.maintenance_control)) {
        if (window.active) {
            if (overdue) Banner(stringResource(R.string.maintenance_late),
                stringResource(R.string.maintenance_late_detail, localTime(window.deadlineAt)),
                R.drawable.ic_clock, warning = true)
            else MaintenanceNotice(window)
            WideButton(stringResource(R.string.maintenance_end), R.drawable.ic_check, enabled = state.canManage) {
                model.prepareAdmin(AdminAction.Window(window.revision, 0))
            }
            HorizontalDivider(thickness = 0.5.dp, color = LocalChirpPalette.current.hairline)
        } else {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(stringResource(R.string.maintenance_inactive), style = MaterialTheme.typography.titleLarge)
                    Detail(stringResource(R.string.maintenance_effect))
                    Detail(stringResource(R.string.maintenance_manual_end))
                }
                GullIllustration(GullPose.Chime, size = 58.dp)
            }
        }
        FieldsWithActions {
            OutlinedTextField(input, { if (it.length <= 4 && it.all(Char::isDigit)) input = it }, Modifier.fillMaxWidth(),
                enabled = state.canManage,
                shape = MaterialTheme.shapes.medium,
                colors = chirpInputColors(),
                isError = minutes == null || minutes !in 1..1440,
                supportingText = {
                    val message = stringResource(when {
                        minutes == null || minutes < 1 -> R.string.maintenance_minimum
                        minutes > 1440 -> R.string.maintenance_maximum
                        window.active -> R.string.maintenance_update_range
                        else -> R.string.maintenance_range
                    })
                    Text(if (window.active && (minutes == null || minutes !in 1..1440))
                        stringResource(R.string.maintenance_update_error, message) else message)
                },
                label = { Text(stringResource(R.string.duration_minutes)) }, singleLine = true, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number))
            val valid = state.canManage && minutes != null && minutes in 1..1440
            fun schedule() { minutes?.let { model.prepareAdmin(AdminAction.Window(window.revision, it)) } }
            Actions {
                if (window.active) {
                    ChirpSoftButton(::schedule, Modifier.fillMaxWidth(), enabled = valid) {
                        Text(stringResource(R.string.maintenance_update))
                    }
                } else {
                    WideButton(stringResource(R.string.maintenance_start), R.drawable.ic_clock, enabled = valid, click = ::schedule)
                }
            }
        }
    }
}

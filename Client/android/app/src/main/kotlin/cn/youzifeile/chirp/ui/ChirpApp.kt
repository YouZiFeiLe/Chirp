package cn.youzifeile.chirp.ui

import cn.youzifeile.chirp.data.LogEvent
import androidx.activity.ComponentActivity
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.adaptive.currentWindowAdaptiveInfoV2
import androidx.compose.material3.adaptive.layout.calculatePaneScaffoldDirective
import androidx.compose.material3.adaptive.layout.calculatePaneScaffoldDirectiveWithTwoPanesOnMediumWidth
import androidx.compose.material3.adaptive.navigation3.ListDetailSceneStrategy
import androidx.compose.material3.adaptive.navigation3.rememberListDetailSceneStrategy
import androidx.compose.material3.adaptive.navigationsuite.NavigationSuiteScaffold
import androidx.compose.material3.adaptive.navigationsuite.NavigationSuiteScaffoldDefaults
import androidx.compose.material3.adaptive.navigationsuite.NavigationSuiteType
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleStartEffect
import androidx.navigation3.runtime.NavKey
import androidx.navigation3.runtime.entryProvider
import androidx.navigation3.runtime.rememberNavBackStack
import androidx.navigation3.ui.NavDisplay
import androidx.window.core.layout.WindowSizeClass
import cn.youzifeile.chirp.R
import cn.youzifeile.chirp.media.CallPhase
import cn.youzifeile.chirp.media.CallState
import kotlinx.serialization.Serializable

private enum class HomeTab { Rooms, Friends, Account }

@Serializable private data object LoginRoute : NavKey
@Serializable private data object SignedOutSettingsRoute : NavKey
@Serializable private data object SignedOutLogRoute : NavKey

@Serializable private data object DirectoryRoute : NavKey
@Serializable private data class RoomRoute(val roomID: String) : NavKey
@Serializable private data class RoomAudioRoute(val roomID: String) : NavKey

@Serializable private data object FriendsDirectoryRoute : NavKey
@Serializable private data class FriendDetailRoute(val root: String) : NavKey

@Serializable private data object AccountRoute : NavKey
@Serializable private data object LogRoute : NavKey
@Serializable private data object ProfileRoute : NavKey
@Serializable private data object AudioRoute : NavKey
@Serializable private data object StorageRoute : NavKey
@Serializable private data object DevicesRoute : NavKey
@Serializable private data object BlacklistRoute : NavKey
@Serializable private data object LocalIdentityRoute : NavKey

@Composable
internal fun ChirpApp(activity: ComponentActivity, state: MainState, call: CallState, model: MainViewModel) {
    LifecycleStartEffect(model) {
        model.setDirectoryVisible(true)
        onStopOrDispose { model.setDirectoryVisible(false) }
    }
    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.surface) {
        if (state.readingSavedLogin) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
        } else if (state.lockedUntil != null) {
            FormPane { LockedLoginScreen(state, model::unlock, model::logout) { model.checkClock(manual = true) } }
        } else if (state.setupStep != null && !state.completingLogin) {
            LogScreen(LogEvent.identitySetup, state.setupStep)
            IdentitySetupScreen(activity, state, model)
        } else if (state.account == null) {
            val signedOutStack = rememberNavBackStack(LoginRoute)
            LaunchedEffect(Unit) { model.reloadLocalIdentities() }
            NavDisplay(
                backStack = signedOutStack,
                onBack = { if (signedOutStack.size > 1) signedOutStack.removeLastOrNull() },
                transitionSpec = { sharedAxisForward() },
                popTransitionSpec = { sharedAxisBackward() },
                predictivePopTransitionSpec = { sharedAxisBackward() },
                entryProvider = entryProvider {
                    entry<LoginRoute> {
                        val localPermission = rememberPermission(activity, ChirpPermission.LocalNetwork) {}
                        LogScreen(LogEvent.login)
                        FormPane {
                            LoginScreen(
                                state, model::editAddress, model::confirm, model::authorize,
                                model::cancelAuthorization, model::openRegistration, localPermission,
                                onSettings = {
                                    if (signedOutStack.lastOrNull() != SignedOutSettingsRoute) {
                                        signedOutStack.add(SignedOutSettingsRoute)
                                    }
                                },
                                onRetryClock = { model.checkClock(manual = true) },
                                onRetryLogin = model::retryLogin,
                            )
                        }
                    }
                    entry<SignedOutSettingsRoute> {
                        SignedOutSettings(
                            activity,
                            state,
                            model,
                            back = { if (signedOutStack.size > 1) signedOutStack.removeLastOrNull() },
                            onLogs = {
                                if (signedOutStack.lastOrNull() != SignedOutLogRoute) {
                                    signedOutStack.add(SignedOutLogRoute)
                                }
                            },
                        )
                    }
                    entry<SignedOutLogRoute> {
                        LogSettings(activity) { if (signedOutStack.size > 1) signedOutStack.removeLastOrNull() }
                    }
                },
            )
        } else {
            CompositionLocalProvider(LocalServerSample provides state.feedback.time) {
                SignedIn(activity, state, call, model)
            }
        }
    }
}

private fun sharedAxisForward() =
    (fadeIn(tween(190)) + slideInHorizontally(tween(210)) { it / 16 }) togetherWith
        (fadeOut(tween(110)) + slideOutHorizontally(tween(210)) { -it / 24 })

private fun sharedAxisBackward() =
    (fadeIn(tween(190)) + slideInHorizontally(tween(210)) { -it / 24 }) togetherWith
        (fadeOut(tween(110)) + slideOutHorizontally(tween(210)) { it / 16 })

@OptIn(androidx.compose.material3.adaptive.ExperimentalMaterial3AdaptiveApi::class)
@Composable
private fun SignedIn(activity: ComponentActivity, state: MainState, call: CallState, model: MainViewModel) {
    FeedbackDialogs(state, call, model)
    val tabState = rememberSaveableStateHolder()
    val roomsStack = rememberNavBackStack(DirectoryRoute)
    val friendsStack = rememberNavBackStack(FriendsDirectoryRoute)
    val accountStack = rememberNavBackStack(AccountRoute)
    var tab by rememberSaveable { mutableStateOf(HomeTab.Rooms) }
    var friendQuery by rememberSaveable { mutableStateOf("") }

    val topRoomEntry = roomsStack.lastOrNull()
    val inRoomAudio = topRoomEntry is RoomAudioRoute
    val activeRoomID = when (topRoomEntry) {
        is RoomRoute -> topRoomEntry.roomID
        is RoomAudioRoute -> topRoomEntry.roomID
        else -> null
    }
    val selectedFriendRoute = friendsStack.lastOrNull() as? FriendDetailRoute
    val selectedFriend = state.identity.friends.find { it.root == selectedFriendRoute?.root }
    val currentRoom = call.room
    val directory = state.directory ?: state.connection?.let { cn.youzifeile.chirp.data.Directory.loading(it.defaultRoom) }

    var miniMicGroup by remember(call.entryID) { mutableStateOf<String?>(null) }
    val requestMiniMic = rememberPermission(activity, ChirpPermission.Microphone) {
        model.calls.setMic(true, call.entryID, miniMicGroup)
        miniMicGroup = null
    }
    val toggleMiniMic = {
        if (call.micRequested) model.calls.setMic(false, call.entryID)
        else {
            miniMicGroup = call.micGroupID
            requestMiniMic()
        }
    }

    if (call.entryID != null && call.phase != CallPhase.Leaving) {
        key(call.entryID) { RoomVerificationDialogs(call.trust, model.calls) }
    }
    val info = currentWindowAdaptiveInfoV2()
    val splitAtHinge = info.windowPosture.hingeList.any { it.isVertical && (it.isSeparating || it.isOccluding) }
    val directive = if (splitAtHinge) calculatePaneScaffoldDirectiveWithTwoPanesOnMediumWidth(info) else calculatePaneScaffoldDirective(info)
    val twoPanes = directive.maxHorizontalPartitions > 1
    val wide = info.windowSizeClass.isWidthAtLeastBreakpoint(WindowSizeClass.WIDTH_DP_MEDIUM_LOWER_BOUND)
    val shortWideWindow = wide && !info.windowPosture.isTabletop &&
        !info.windowSizeClass.isHeightAtLeastBreakpoint(WindowSizeClass.HEIGHT_DP_MEDIUM_LOWER_BOUND)
    val showTabs = wide || when (tab) {
        HomeTab.Rooms -> activeRoomID == null
        HomeTab.Friends -> selectedFriend == null
        HomeTab.Account -> accountStack.size == 1
    }
    val adaptiveRooms = rememberListDetailSceneStrategy<NavKey>(directive = directive)
    val adaptiveFriends = rememberListDetailSceneStrategy<NavKey>(directive = directive)

    val openRoom: (String) -> Unit = { id ->
        tab = HomeTab.Rooms
        while (roomsStack.size > 1) roomsStack.removeLastOrNull()
        roomsStack.add(RoomRoute(id))
    }
    val selectFriend: (String) -> Unit = { root ->
        if (selectedFriendRoute?.root != root) {
            while (friendsStack.size > 1) friendsStack.removeLastOrNull()
            friendsStack.add(FriendDetailRoute(root))
        }
    }
    val onReturn = { if (currentRoom != null) openRoom(currentRoom.id) }
    val openAccount = { tab = HomeTab.Account }

    LaunchedEffect(state.directory) {
        if (state.directory?.fresh == true && activeRoomID != null && state.directory.rooms.none { it.id == activeRoomID }) {
            while (roomsStack.size > 1) roomsStack.removeLastOrNull()
        }
    }
    LaunchedEffect(state.identity.friends, state.identity.synced) {
        if (state.identity.synced && selectedFriendRoute != null &&
            state.identity.friends.none { it.root == selectedFriendRoute.root }
        ) {
            while (friendsStack.size > 1) friendsStack.removeLastOrNull()
        }
    }

    NavigationSuiteScaffold(
        navigationSuiteItems = {
            item(
                selected = tab == HomeTab.Rooms,
                onClick = { tab = HomeTab.Rooms },
                icon = { Glyph(if (tab == HomeTab.Rooms) R.drawable.ic_waveform_filled else R.drawable.ic_waveform) },
                label = { Text(stringResource(R.string.rooms)) },
            )
            item(
                selected = tab == HomeTab.Friends,
                onClick = { tab = HomeTab.Friends },
                icon = { Glyph(if (tab == HomeTab.Friends) R.drawable.ic_group else R.drawable.ic_group_outlined) },
                label = { Text(stringResource(R.string.friends)) },
            )
            item(
                selected = tab == HomeTab.Account,
                onClick = openAccount,
                icon = { Glyph(if (tab == HomeTab.Account) R.drawable.ic_account_filled else R.drawable.ic_account) },
                label = { Text(stringResource(R.string.account)) },
            )
        },
        layoutType = when {
            !showTabs -> NavigationSuiteType.None
            shortWideWindow -> NavigationSuiteType.NavigationRail
            else -> NavigationSuiteScaffoldDefaults.calculateFromAdaptiveInfo(info)
        },
        containerColor = MaterialTheme.colorScheme.surface,
    ) {
        Column(Modifier.fillMaxSize()) {
            Box(Modifier.weight(1f).fillMaxWidth()) {
                tabState.SaveableStateProvider(tab.name) {
                    if (tab == HomeTab.Friends) {
                        NavDisplay(
                            backStack = friendsStack,
                            onBack = { if (friendsStack.size > 1) friendsStack.removeLastOrNull() },
                            sceneStrategies = listOf(adaptiveFriends),
                            transitionSpec = { sharedAxisForward() },
                            popTransitionSpec = { sharedAxisBackward() },
                            predictivePopTransitionSpec = { sharedAxisBackward() },
                            entryProvider = entryProvider {
                                entry<FriendsDirectoryRoute>(
                                    metadata = ListDetailSceneStrategy.listPane(detailPlaceholder = { PickFriend() }),
                                ) {
                                    LogScreen(LogEvent.friends)
                                    FormPane {
                                        FriendDirectory(
                                            state = state,
                                            model = model,
                                            query = friendQuery,
                                            onQuery = { friendQuery = it },
                                            onSelect = selectFriend,
                                            selectedRoot = selectedFriendRoute?.root,
                                        )
                                    }
                                }
                                entry<FriendDetailRoute>(metadata = ListDetailSceneStrategy.detailPane()) { route ->
                                    val target = state.identity.friends.find { it.root == route.root }
                                    val back: (() -> Unit)? = if (twoPanes) null else ({
                                        if (friendsStack.size > 1) friendsStack.removeLastOrNull()
                                    })
                                    if (target == null) PickFriend()
                                    else FriendDetailScreen(state, model, target, back = back)
                                }
                            },
                        )
                    } else if (tab == HomeTab.Account) {
                        NavDisplay(
                            backStack = accountStack,
                            onBack = { if (accountStack.size > 1) accountStack.removeLastOrNull() },
                            transitionSpec = { sharedAxisForward() },
                            popTransitionSpec = { sharedAxisBackward() },
                            predictivePopTransitionSpec = { sharedAxisBackward() },
                            entryProvider = entryProvider {
                                entry<AccountRoute> {
                                    AccountScreen(
                                        activity, state, call, model,
                                        onProfile = { accountStack.add(ProfileRoute) },
                                        onAudio = { accountStack.add(AudioRoute) },
                                        onLogs = { accountStack.add(LogRoute) },
                                        onDevices = { accountStack.add(DevicesRoute) },
                                        onBlacklist = { accountStack.add(BlacklistRoute) },
                                        onLocalIdentity = { accountStack.add(LocalIdentityRoute) },
                                    )
                                }
                                entry<LogRoute> { LogSettings(activity) { accountStack.removeLastOrNull() } }
                                entry<ProfileRoute> { ProfileScreen(state, model) { accountStack.removeLastOrNull() } }
                                entry<AudioRoute> { AudioSettings(activity, call, model) { accountStack.removeLastOrNull() } }
                                entry<StorageRoute> { StorageSettings(model) { accountStack.removeLastOrNull() } }
                                entry<DevicesRoute> { DevicesScreen(state, model) { accountStack.removeLastOrNull() } }
                                entry<BlacklistRoute> { BlacklistScreen(state, model) { accountStack.removeLastOrNull() } }
                                entry<LocalIdentityRoute> {
                                    LogScreen(LogEvent.localIdentity)
                                    SettingsPage(stringResource(R.string.local_identity_data), { accountStack.removeLastOrNull() }) {
                                        LocalIdentityContents(state, model, onStorage = { accountStack.add(StorageRoute) })
                                    }
                                }
                            },
                        )
                    } else {
                        NavDisplay(
                            backStack = roomsStack,
                            onBack = { if (roomsStack.size > 1) roomsStack.removeLastOrNull() },
                            sceneStrategies = listOf(adaptiveRooms),
                            transitionSpec = { sharedAxisForward() },
                            popTransitionSpec = { sharedAxisBackward() },
                            predictivePopTransitionSpec = { sharedAxisBackward() },
                            entryProvider = entryProvider {
                                entry<DirectoryRoute>(metadata = ListDetailSceneStrategy.listPane(detailPlaceholder = { PickRoom() })) {
                                    LogScreen(LogEvent.rooms)
                                    DirectoryScreen(
                                        directory = directory,
                                        call = call,
                                        openRoom = openRoom,
                                        openAccount = openAccount,
                                        selected = activeRoomID,
                                        initialSyncFailed = state.directoryLoadFailed,
                                        account = state.account,
                                        loadAvatar = model::avatar,
                                    )
                                }
                                entry<RoomRoute>(metadata = ListDetailSceneStrategy.detailPane()) { route ->
                                    val room = state.directory?.rooms?.find { it.id == route.roomID }
                                        ?: currentRoom?.takeIf { it.id == route.roomID }
                                        ?: directory?.rooms?.find { it.id == route.roomID }
                                    val back: (() -> Unit)? = if (twoPanes) null else ({ roomsStack.removeLastOrNull() })
                                    if (room == null) PickRoom()
                                    else FormPane {
                                        RoomScreen(
                                            activity, room, state, call, model, back,
                                            audio = {
                                                if (roomsStack.lastOrNull() != RoomAudioRoute(route.roomID)) {
                                                    roomsStack.add(RoomAudioRoute(route.roomID))
                                                }
                                            },
                                        )
                                    }
                                }
                                entry<RoomAudioRoute>(metadata = ListDetailSceneStrategy.detailPane()) {
                                    AudioSettings(activity, call, model) {
                                        if (roomsStack.size > 1) roomsStack.removeLastOrNull()
                                    }
                                }
                            },
                        )
                    }
                }
            }
            FeedbackNotices(state, model, showWaiting = tab != HomeTab.Rooms || activeRoomID != state.preparingRoom || inRoomAudio)
            if (currentRoom != null && (tab != HomeTab.Rooms || activeRoomID != currentRoom.id || inRoomAudio)) {
                ReturnToCall(call, onReturn, onToggleMic = toggleMiniMic)
            }
        }
    }
}

@Composable
private fun PickRoom() {
    Box(Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) {
        EmptyState(R.drawable.ic_waveform, stringResource(R.string.room_select), stringResource(R.string.room_select_detail))
    }
}

@Composable
private fun PickFriend() {
    Box(Modifier.fillMaxSize().padding(24.dp), contentAlignment = Alignment.Center) {
        EmptyState(R.drawable.ic_group_outlined, stringResource(R.string.friends), stringResource(R.string.friend_private_status))
    }
}

# Local, unlocked Windows desktop. Uses only a disposable test project.
param([switch]$Contrast, [switch]$Microphone, [switch]$Rejoin, [switch]$Sounds, [switch]$Security, [switch]$Platforms, [switch]$Account, [switch]$Updates, [switch]$Desktop)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$before = $env:WINAPP_UI_WORKFLOW_ID
$oldTest = $env:CHIRP_ROOM_TEST
$env:WINAPP_UI_WORKFLOW_ID = [guid]::NewGuid().ToString('N')
$flags = @(if ($Contrast) { '--contrast' } elseif ($Microphone -or $Rejoin) { '--microphone' } elseif ($Sounds) { '--sounds' })
$work = python -X utf8 "$PSScriptRoot/prepare.py" @flags
if ($LASTEXITCODE) { throw 'Cannot prepare fixture' }
$env:CHIRP_ROOM_TEST = $work
$project = "$work/Chirp/Chirp.csproj"
$evidence = New-Item -ItemType Directory -Path "$work/evidence"
$answer = Join-Path $work answer
$hwnd = 0
$launched = $false

function Invoke-WinAppChecked {
    $out = & winapp @args
    if ($LASTEXITCODE) { throw "winapp $args failed. $out" }
    $out
}
function Invoke-Ui {
    Invoke-WinAppChecked ui @args -w $hwnd
}
function Invoke-Scenario([string]$mode) {
    if (Test-Path -LiteralPath $answer) { Remove-Item -LiteralPath $answer }
    [IO.File]::WriteAllText("$work/request", $mode)
    # A timeout can leave the last command pending. Only teardown may
    # supersede it, so cleanup does not mask the failed step with a file error.
    [IO.File]::Move("$work/request", "$work/command", $mode -eq 'stop')
    if ($mode -eq 'stop') { return }
    for ($i=0; $i -lt 80; $i++) {
        Start-Sleep -Milliseconds 75
        if (!(Test-Path -LiteralPath $answer)) { continue }
        $script:status = Get-Content -Raw -LiteralPath $answer
        if ($status -like 'ERROR*') { throw $status }
        if ($status) { return }
    }
    if ($fixtureProcess.HasExited) { throw "Fixture exited with code $($fixtureProcess.ExitCode) before responding to $mode" }
    throw "No response to $mode"
}
function Wait-Element([string]$item,[string]$value='') {
    $options = @()
    if ($value) { $options = @('--value', $value, '--contains') }
    Invoke-Ui wait-for $item -t 3500 @options | Out-Null
}
function Assert-Absent([string]$item) {
    Invoke-Ui wait-for $item --gone -t 2000 | Out-Null
}
function Invoke-Control([string]$item) {
    Invoke-Ui invoke $item | Out-Null
}
function Close-MemberDetails {
    Invoke-Ui send-keys esc --via send-input | Out-Null
    Assert-Absent MemberDetails
}
function Invoke-MemberCheck([string]$id) {
    Invoke-Control "PeerDevice_$id"
    Wait-Element "CheckDevice_$id"
    Invoke-Control "CheckDevice_$id"
}
function Save-Evidence([string]$name) {
    $path = Join-Path $evidence "$name.png"
    Start-Sleep -Milliseconds 480
    Invoke-Ui screenshot --output $path | Out-Null
    if (!(Test-Path -LiteralPath $path) -or (Get-Item -LiteralPath $path).Length -lt 1000) { throw "Missing $name" }
}
function Test-Status([string]$expected, [string]$trayTip) {
    Invoke-Scenario read
    $counters, $tip = $status -split ' \| ', 2
    if ($counters -ne $expected -or ($trayTip -and $tip -cne $trayTip)) { throw "Unexpected fixture status $status" }
}
function Test-ReturnCall([string]$color, [string]$caption='返回房间') {
    Invoke-Ui wait-for ReturnCall -p Name --value $caption -t 2500 | Out-Null
    Invoke-Scenario "return$color"
}
function Test-RoomStatus([string]$caption) {
    Invoke-Ui wait-for RoomSecurity -p Name --value $caption -t 2500 | Out-Null
}
function Test-CheckButton([string]$member, [string]$caption, [string]$color) {
    Wait-Element "ProgressCheck_$member" $caption
    Invoke-Scenario "color-ProgressCheck_$member-$color"
}

function Start-RoomFixture {
    $script:launch = Invoke-WinAppChecked run $project -c Debug --arch x64 --no-build --devtools off --detach --json | ConvertFrom-Json
    if (!$launch.ProcessId -or $launch.ProcessScope -eq 'sandbox') { throw 'Missing local test PID' }
    $script:fixtureProcess = Get-Process -Id $launch.ProcessId
    $script:launched = $true
    for ($i=0; $i -lt 100 -and !(Test-Path $answer); $i++) { Start-Sleep -Milliseconds 100 }
    if (!(Test-Path $answer)) { throw 'Fixture not ready' }
    $main = Invoke-WinAppChecked ui list-windows -a $launch.ProcessId --json | ConvertFrom-Json |
        Where-Object { $_.title -eq 'Chirp' -and $_.processId -eq $launch.ProcessId } | Select-Object -First 1
    if (!$main.hwnd) { throw 'No test window' }
    $script:hwnd = $main.hwnd
    Wait-Element Room_test
}

try {
    Write-Output "Fixture $work"
    dotnet build $project -c Debug -p:Platform=x64
    if ($LASTEXITCODE) { throw 'Build failed' }
    Start-RoomFixture
    if ($Rejoin) {
        . "$PSScriptRoot/Test-Rejoin.ps1"
        return
    }
    if ($Desktop) {
        . "$PSScriptRoot/Test-Desktop.ps1"
        return
    }
    if ($Updates) {
        . "$PSScriptRoot/Test-Updates.ps1"
        return
    }
    if ($Account) {
        . "$PSScriptRoot/Test-Account.ps1"
        return
    }
    if ($Platforms) {
        Invoke-Scenario wide
        Invoke-Scenario limited
        Invoke-Scenario stage
        Wait-Element PeerDevice_C
        Invoke-Scenario message
        Wait-Element ChatDevices1
        Save-Evidence platforms
        Invoke-Scenario reception
        Invoke-Control PeerDevice_C
        Wait-Element PeerVolume
        Wait-Element CheckDevice_C
        Assert-Absent PeerNetwork
        Assert-Absent 'C-DEMO'
        $popup = Invoke-WinAppChecked ui list-windows -a $launch.ProcessId --json | ConvertFrom-Json |
            Where-Object { $_.processId -eq $launch.ProcessId -and $_.hwnd -ne $hwnd -and $_.ownerHwnd -eq $hwnd } |
            Select-Object -First 1
        if ($popup.hwnd) {
            Invoke-WinAppChecked ui screenshot -w $popup.hwnd --output "$evidence/member.png" | Out-Null
        } else { Save-Evidence member }
        Invoke-Ui set-value PeerVolume 65 | Out-Null
        Wait-Element PeerVolumeValue '65%'
        Wait-Element SeatVolume_C '65%'
        Invoke-Control PeerMute
        Wait-Element PeerMute '65%'
        Invoke-Control PeerMute
        Wait-Element PeerVolumeValue '65%'
        Invoke-Control ResetPeerVolume
        Wait-Element PeerVolumeValue '100%'
        Invoke-Control PeerConnection
        # Diagnostic samples expire after three seconds. Refresh after the
        # volume controls so slower UIA invocations cannot age out the sample.
        Invoke-Scenario reception
        Wait-Element PeerNetwork '1240'
        Invoke-Control MemberIdentity
        Wait-Element 'C-DEMO'
        Invoke-Control CheckDevice_C
        Wait-Element VerificationStep
        Wait-Element Android
        Invoke-Scenario compare
        Wait-Element PrivateLabel Robin
        Wait-Element Android
        Invoke-Control VerificationDetails
        Wait-Element 'C-DEMO'
        Wait-Element VerificationGroup_1
        Wait-Element VerificationGroup_2
        Wait-Element VerificationGroup_3
        Wait-Element MismatchVerification
        Invoke-Ui wait-for ConfirmVerification -p IsEnabled --value True -t 2000 | Out-Null
        Invoke-Scenario mask
        Save-Evidence compare-details
        Invoke-Control VerificationDetails
        Assert-Absent 'C-DEMO'
        Invoke-Ui wait-for ConfirmVerification -p IsEnabled --value True -t 2000 | Out-Null
        Save-Evidence nickname
        Invoke-Ui set-value PrivateLabel ('文' * 81) | Out-Null
        Invoke-Ui wait-for ConfirmVerification -p IsEnabled --value False -t 2000 | Out-Null
        Invoke-Ui set-value PrivateLabel '可修改' | Out-Null
        Wait-Element PrivateLabel '可修改'
        Invoke-Ui wait-for ConfirmVerification -p IsEnabled --value True -t 2000 | Out-Null
        Invoke-Control MinimizeVerification
        Wait-Element ResumeVerification
        Invoke-Scenario checkShortcut
        Invoke-Control ResumeVerification
        Wait-Element PrivateLabel '可修改'
        Invoke-Control CancelVerification
        Assert-Absent RoomVerification
        Invoke-Scenario invite
        Wait-Element ReviewInvitation
        Invoke-Control ReviewInvitation
        Wait-Element InvitationReview
        Wait-Element Android
        Save-Evidence invitation-review
        Invoke-Control VerificationDetails
        Wait-Element 'C-DEMO'
        Invoke-Control PrimaryButton
        Wait-Element VerificationStep
        Invoke-Scenario compare
        Wait-Element PrivateLabel Robin
        Invoke-Control ConfirmVerification
        Wait-Element VerificationStep '已确认，等待对方'
        Wait-Element Android
        Invoke-Scenario saved
        Assert-Absent VerificationStep
        Invoke-Scenario dismiss
        Invoke-Scenario multipleDevices
        Wait-Element FriendAccount_demo-c
        Invoke-Control FriendAccount_demo-c
        Wait-Element '指纹 14fc627a4029'
        Wait-Element '指纹 d2af4f489190'
        Wait-Element 'iOS'
        Save-Evidence devices
        Invoke-Control '编辑备注'
        Wait-Element EditPrivateLabel '小林'
        Invoke-Control CloseButton
        Invoke-Control ReturnCall
        Invoke-MemberCheck C
        Wait-Element VerificationStep
        Invoke-Scenario compare
        Wait-Element PrivateLabel '小林'
        Invoke-Control CancelVerification
        Invoke-Scenario dark
        Invoke-Scenario minimum
        Invoke-Scenario limited
        Invoke-Scenario stage
        Invoke-MemberCheck C
        Wait-Element VerificationStep
        Invoke-Scenario compare
        Wait-Element PrivateLabel '小林'
        Invoke-Scenario mask
        Save-Evidence dark-verification
        Invoke-Control MismatchVerification
        Assert-Absent VerificationStep
        [ordered]@{
            status = 'PASS'
            scenarios = @('member controls', 'collapsed diagnostics and identity', 'editable prefill', 'minimize and resume',
                'accept and confirm', 'grouped devices', 'account label', 'English mismatch at the desktop minimum')
            screenshots = @(Get-ChildItem -LiteralPath $evidence -Filter '*.png' | Select-Object -ExpandProperty FullName)
        } | ConvertTo-Json | Set-Content -LiteralPath "$work/test-results.json"
        Write-Output 'PASS member details, editable prefill, resume, confirmation, mismatch and repeated device platforms'
        return
    }
    if ($Security) {
        Invoke-Scenario rotationMatrix
        Write-Output $status
        Invoke-Scenario solo
        Test-RoomStatus '仅你一人'
        Invoke-Ui hover VerificationProgress --dwell-time 250 | Out-Null
        Invoke-Scenario checkSecurityStrip
        Save-Evidence solo-hover
        Invoke-Ui click StageKeys | Out-Null
        Invoke-Ui wait-for '通话加密详情' --type Text -t 2500 | Out-Null
        Invoke-Control CloseButton
        Assert-Absent CloseButton
        Write-Output 'PASS solo status on hover and compact lock opens call encryption details'
        Invoke-Scenario allNew
        Test-RoomStatus '安全等级受限'
        Invoke-Scenario checkSecurityStrip
        Assert-Absent RoomSecurityAdvice
        Invoke-Scenario rememberStage
        Invoke-Control VerificationProgress
        Wait-Element VerificationCount '0/3'
        Wait-Element VerificationAdvice '核对安全码'
        Test-CheckButton B '发起核验' Mint
        Test-CheckButton C '发起核验' Mint
        Save-Evidence checks-new
        Invoke-Scenario invite
        Invoke-Scenario invite
        Test-CheckButton C '查看邀请' Yellow
        Test-CheckButton B '发起核验' Mint
        Save-Evidence checks-incoming
        Invoke-Scenario awaitReports
        Wait-Element ProgressLevel '正在确认核验状态'
        Test-CheckButton C '查看邀请' Yellow
        Assert-Absent ProgressCheck_B
        Invoke-Scenario allNew
        Invoke-Control ProgressCheck_C
        Wait-Element InvitationReview
        Wait-Element '邀请你核对设备'
        Invoke-Control VerificationDetails
        Wait-Element 'C-DEMO'
        Invoke-Control CloseButton
        Wait-Element ReviewInvitation '查看核验邀请'
        Invoke-Scenario color-ReviewInvitation-Yellow
        Invoke-Scenario checkShortcut
        Invoke-Scenario stableStage
        Save-Evidence invitation
        Invoke-Scenario contacts
        Assert-Absent ReviewInvitation
        Invoke-Control ReturnCall
        Wait-Element ReviewInvitation '查看核验邀请'
        Invoke-Scenario invite
        Invoke-Scenario stableStage
        Invoke-Scenario fixtureWarning
        Wait-Element OpenMicrophoneSettings
        Invoke-Scenario stableStage
        Invoke-Ui invoke CloseButton --root Banner | Out-Null
        Assert-Absent Banner
        Wait-Element ReviewInvitation
        Invoke-Scenario dismiss
        Assert-Absent ReviewInvitation
        Write-Output 'PASS three new members, live yellow invitation, review and dismissal'
        Invoke-Scenario limited
        Invoke-Control VerificationProgress
        Test-CheckButton C '发起核验' Mint
        Assert-Absent ProgressCheck_B
        Invoke-Scenario one
        Test-CheckButton C '重新发起核验' Gray
        Wait-Element PairState_C '等待对方核验'
        Save-Evidence checks-waiting
        Invoke-Scenario verified
        Wait-Element ProgressLevel '安全等级已就绪'
        Wait-Element VerificationCount '3/3'
        Assert-Absent ProgressCheck_B
        Assert-Absent ProgressCheck_C
        Save-Evidence checks-ready
        Invoke-Control VerifiedMembers
        Test-CheckButton B '重新发起核验' Gray
        Test-CheckButton C '重新发起核验' Gray
        Save-Evidence checks-expanded
        Invoke-Control ProgressCheck_C
        Wait-Element VerificationStep '等待对方接受邀请'
        Invoke-Control CancelVerification
        Assert-Absent VerificationStep
        Test-RoomStatus '安全等级已就绪'
        Invoke-Scenario checkSecurityStrip
        Save-Evidence room-ready
        Invoke-Control VerificationProgress
        Wait-Element VerifiedMembers
        Assert-Absent ProgressCheck_C
        Invoke-Scenario invite
        Test-CheckButton C '查看邀请' Yellow
        Assert-Absent ProgressCheck_B
        Invoke-Scenario dismiss
        Assert-Absent ProgressCheck_C
        Invoke-Control CloseButton
        Write-Output 'PASS one-sided checks, collapsed verified members, manual rechecks and invite priority'
        Invoke-Scenario dark
        Invoke-Scenario minimum
        Invoke-Scenario allNew
        Test-RoomStatus 'Limited security'
        Invoke-Control VerificationProgress
        Test-CheckButton C 'Verify' Mint
        Invoke-Scenario invite
        Test-CheckButton C 'View invite' Yellow
        Save-Evidence checks-dark
        Invoke-Scenario dismiss
        Invoke-Scenario one
        Test-CheckButton C 'Verify again' Gray
        Invoke-Control CloseButton
        Invoke-Scenario rememberStage
        Wait-Element ChatComposer
        Invoke-Scenario invite
        Wait-Element ReviewInvitation 'View invite'
        Invoke-Scenario checkShortcut
        Invoke-Scenario stableStage
        Invoke-Scenario dismiss
        Invoke-Scenario lobby
        Invoke-Scenario maintenance
        Wait-Element ServiceNotice
        Invoke-Ui invoke CloseButton --root ServiceNotice | Out-Null
        Invoke-Scenario maintenance
        Assert-Absent ServiceNotice
        Invoke-Scenario available
        Invoke-Scenario maintenance
        Wait-Element ServiceNotice
        Invoke-Scenario available
        Invoke-Scenario account
        Invoke-Scenario clockBehind
        Wait-Element RetryNetworkClock
        Invoke-Ui invoke CloseButton --root ClockNotice | Out-Null
        Wait-Element ClockSummary
        Invoke-Control ClockSummary
        Wait-Element RetryNetworkClock
        Invoke-Scenario clockOK
        Assert-Absent ClockNotice
        Assert-Absent ClockSummary
        Write-Output 'PASS minimum desktop dark English verification actions'
        return
    }
    if ($Sounds) {
        Invoke-Scenario sounds-setup
        Test-RoomStatus '安全等级已就绪'
        Invoke-Ui wait-for MicButton -p IsEnabled --value True -t 2500 | Out-Null
        Invoke-Ui focus MicButton | Out-Null
        Invoke-Control MicButton
        Invoke-Ui wait-for MicButton -p Name --value 关麦 -t 2500 | Out-Null
        Invoke-Scenario sounds-slow
        Write-Output $status
        Save-Evidence slow-rotation
        Invoke-Scenario sounds-live
        Write-Output $status
        Save-Evidence sounds-zh
        Invoke-Control MicButton
        Invoke-Scenario dark
        Invoke-Scenario minimize
        Start-Sleep -Milliseconds 500
        Invoke-Scenario sounds-minimized
        Write-Output $status
        Invoke-Scenario restore
        Wait-Element RoomSecurity 'Limited security'
        Save-Evidence sounds-en
        Invoke-Scenario sounds-faults
        Write-Output $status
        Invoke-Scenario light
        Invoke-Control LeaveButton
        Wait-Element PrimaryButton
        Invoke-Control PrimaryButton
        Invoke-Scenario sounds-departures
        Write-Output $status
        Get-Content -LiteralPath "$work/sounds.txt"
        return
    }
    if ($Microphone) {
        . "$PSScriptRoot/Test-Microphone.ps1"
        return
    }
    if ($Contrast) {
        $palette = (Get-Content "$work/Chirp/App.xaml" -Raw).Split('<ResourceDictionary x:Key="Dark">')[-1].Split('</ResourceDictionary>')[0]
        if (!$palette.Contains('x:Key="ChirpMintBrush" Color="#000000"') -or !$palette.Contains('x:Key="ChirpRoseInkBrush" Color="#FFFFFF"')) {
            throw 'High contrast resource substitution missing'
        }
        Invoke-Scenario dark
        Invoke-Scenario minimum
        Invoke-Scenario limited
        Wait-Element RoomSecurity 'Limited security'
        Invoke-Scenario message
        Wait-Element ChatComposer
        Invoke-Control ChatDevices1
        Wait-Element PeerVolume
        Invoke-Control MemberIdentity
        Wait-Element 'C-DEMO'
        Save-Evidence contrast-details
        Close-MemberDetails
        Invoke-Scenario verified
        Test-RoomStatus 'Security ready'
        Save-Evidence contrast-verified
        Invoke-Scenario unsafe
        Wait-Element RoomSecurity 'Security issue'
        Save-Evidence contrast-unsafe
        Write-Output 'PASS simulated high contrast, English UIA labels and side-by-side chat'
        return
    }

    Invoke-Scenario wide
    Wait-Element LobbyFriends
    Wait-Element LobbyProfile
    Wait-Element LobbySettings
    Assert-Absent LobbyAdmin
    Wait-Element RoomDirectory
    Assert-Absent RoomSearch
    Assert-Absent RoomFilter
    Wait-Element JoinRoom
    Invoke-Scenario minimum
    Wait-Element Room_test
    Wait-Element LobbyFriends
    Invoke-Ui click Room_test | Out-Null
    Wait-Element JoinRoom
    Wait-Element RoomDirectory
    Invoke-Scenario wide
    Wait-Element JoinRoom
    Invoke-Control LobbyFriends
    Wait-Element ContactDirectory
    Wait-Element RoomDirectory
    Wait-Element LobbyProfile
    Invoke-Control LobbySettings
    Wait-Element LanguageChoice
    Wait-Element RoomDirectory
    Invoke-Ui click Room_test | Out-Null
    Wait-Element JoinRoom
    Write-Output 'PASS persistent sidebar, full room directory, minimum-size room details and return'

    Invoke-Scenario both
    Invoke-Scenario contacts
    Wait-Element ContactDirectory
    Assert-Absent FriendsSearch
    Assert-Absent '成员目录'
    Assert-Absent VerifyFriend
    Assert-Absent ShowMyCode
    Assert-Absent ViewVerifications
    Assert-Absent ReviewInvitation
    Save-Evidence friends
    Invoke-Scenario blacklist
    Wait-Element '黑名单为空'
    Assert-Absent FriendsSearch
    Assert-Absent ReviewInvitation
    Assert-Absent ManageTrust
    Invoke-Scenario blockedDevices
    Wait-Element BlockedDevice_device-d
    Wait-Element BlockedDevice_device-e
    Wait-Element '设备授权已撤销'
    Wait-Element '账号已封禁'
    Assert-Absent '移除信任'
    Assert-Absent '编辑备注'
    Assert-Absent '解除封禁'
    Save-Evidence blacklist
    Test-Status '0/0/0/0/0'
    Write-Output 'PASS empty and populated read-only server blacklist'
    Invoke-Scenario dismiss
    Invoke-Scenario contacts
    Invoke-Control FriendsRooms
    Wait-Element Room_test
    Assert-Absent JoinMic
    foreach ($mode in 'full','maintenance') {
        Invoke-Scenario $mode
        Invoke-Ui wait-for JoinRoom -p IsEnabled --value False -t 2000 | Out-Null
        Invoke-Ui click Room_test --right | Out-Null
        Invoke-Ui wait-for EnterRoom_test -p IsEnabled --value False -t 2000 | Out-Null
        Invoke-Ui send-keys esc --via send-input | Out-Null
        Assert-Absent EnterRoom_test
    }
    Invoke-Scenario password
    Invoke-Ui click Room_test --right | Out-Null
    Invoke-Ui wait-for EnterRoom_test -p Name --value '加入房间' -t 3500 | Out-Null
    Save-Evidence room-menu
    Invoke-Control EnterRoom_test
    Wait-Element RoomPassword
    Assert-Absent ConfirmJoinMic
    Invoke-Control CloseButton
    Assert-Absent RoomPassword
    Test-Status '0/0/0/0/0'
    Write-Output 'PASS no out-of-room checks or alerts, full and maintenance menu disabled, password required on right-click'
    Invoke-Scenario available
    Invoke-Ui wait-for JoinRoom -p IsEnabled --value True -t 2000 | Out-Null
    Invoke-Control JoinRoom
    Wait-Element JoinInstruction '确认能否加入房间'
    Assert-Absent VerificationProgress
    Assert-Absent ReviewInvitation
    Invoke-Scenario queued
    Wait-Element JoinInstruction '排队'
    Wait-Element JoinTime '位置还会保留'
    Invoke-Scenario retrying
    Wait-Element JoinInstruction '重试'
    Wait-Element JoinTime '还会自动重试'
    Invoke-Scenario elapsed
    Wait-Element JoinInstruction '过期'
    Assert-Absent JoinTime
    Invoke-Control LeaveButton
    Wait-Element Room_test
    Start-Sleep -Milliseconds 500
    Invoke-Ui click Room_test --double | Out-Null
    Wait-Element JoinInstruction '确认能否加入房间'
    Invoke-Scenario minimum
    Wait-Element LeaveButton
    Assert-Absent MuteWaiting
    Assert-Absent MicButton
    Save-Evidence checking
    Invoke-Scenario wide
    Invoke-Scenario preparing
    Wait-Element JoinInstruction '建立加密通话'
    Test-Status '2/0/0/0/0'
    Write-Output 'PASS button, cancel, double-click, checking, queue, retry, expiry, group setup'
    Invoke-Scenario solo
    Wait-Element RoomSecurity '仅你一人'
    Wait-Element LobbyFriends
    Wait-Element RoomDirectory
    Wait-Element StageLobby
    Assert-Absent RoomSearch
    Assert-Absent RoomFilter
    Invoke-Ui wait-for MicButton -p Name --value 关麦 -t 2500 | Out-Null
    if ($status.Contains('0/0 对')) { throw 'Solo fraction' }
    Invoke-Scenario checkSecurityStrip
    Invoke-Ui wait-for VerificationProgress -p Name --value '查看安全状态' -t 2500 | Out-Null
    Save-Evidence solo
    Invoke-Control VerificationProgress
    Invoke-Ui wait-for '房间安全状态' --type Text -t 2500 | Out-Null
    Wait-Element VerificationAdvice '确认彼此的身份'
    Invoke-Control CloseButton
    Assert-Absent ProgressLevel
    Invoke-Scenario contacts
    Wait-Element ContactDirectory
    Assert-Absent FriendsRooms
    Test-ReturnCall Blue
    Invoke-Control ReturnCall
    Wait-Element RoomSecurity '仅你一人'
    Invoke-Scenario lobby
    Wait-Element Room_test
    Assert-Absent MicButton
    Test-ReturnCall Blue
    Invoke-Scenario minimum
    Test-ReturnCall Blue
    Invoke-Scenario wide
    Wait-Element LobbyProfile
    Test-ReturnCall Blue
    Invoke-Ui click Room_test --right | Out-Null
    Invoke-Ui wait-for EnterRoom_test -p Name --value 返回通话 -t 2000 | Out-Null
    Invoke-Control EnterRoom_test
    Wait-Element RoomSecurity '仅你一人'
    Test-Status '2/0/0/1/0'
    Write-Output 'PASS current-room menu returns to the existing call without a new admission'
    Invoke-Scenario pair
    Test-RoomStatus '安全等级受限'
    Invoke-Scenario pairDone
    Test-RoomStatus '安全等级已就绪'
    Invoke-Scenario verifiedFriend
    Wait-Element '移除信任'
    Test-ReturnCall Blue
    Invoke-Control '移除信任'
    Wait-Element PrimaryButton
    Assert-Absent DialogMute
    Save-Evidence 'remove-trust'
    Invoke-Control PrimaryButton
    Assert-Absent PrimaryButton
    Test-ReturnCall Yellow
    Save-Evidence return-yellow
    Assert-Absent ViewVerifications
    Assert-Absent FriendCheck_B
    Invoke-Scenario blacklist
    Wait-Element BlockedDevice_device-d
    Assert-Absent BlockedDevice_device-b
    Invoke-Control ReturnCall
    Test-RoomStatus '安全等级受限'
    Invoke-Control VerificationProgress
    Wait-Element VerificationCount '0/1'
    Test-CheckButton B '发起核验' Mint
    Invoke-Control CloseButton
    Invoke-Control PeerDevice_B
    Wait-Element CheckDevice_B
    Assert-Absent Blue
    Close-MemberDetails
    Invoke-Scenario checkSeats
    Test-Status '2/0/0/1/0'
    Write-Output 'PASS removing trust clears the label, keeps the call and offers another check'
    Invoke-Scenario adding
    Test-RoomStatus '安全等级受限'
    Wait-Element CallStatus '人候场，暂时听不到通话'
    Invoke-Scenario limited
    Invoke-Scenario message
    Wait-Element ChatDevices1
    Invoke-Scenario checkSecurityStrip
    Assert-Absent RoomSecurityAdvice
    Save-Evidence light-call
    Invoke-Scenario checkStatusIcons
    Assert-Absent CheckDevice_C
    Assert-Absent 'C-DEMO'
    Wait-Element StageMicrophone '麦克风已开启'
    Invoke-Control PeerDevice_A
    Invoke-Control MemberIdentity
    Wait-Element 'A-DEMO'
    Assert-Absent PeerVolume
    Close-MemberDetails
    Invoke-Ui click Blue --type Text --right | Out-Null
    Wait-Element PeerVolume
    Wait-Element CheckDevice_B
    Invoke-Control MemberIdentity
    Wait-Element 'B-DEMO'
    Close-MemberDetails
    Invoke-Scenario reception
    Invoke-Control PeerDevice_C
    Invoke-Control PeerConnection
    Wait-Element PeerNetwork '28.50 ms'
    Wait-Element PeerNetwork '1240'
    Save-Evidence member-details
    Invoke-Ui set-value PeerVolume 105 | Out-Null
    Wait-Element PeerVolumeValue '105%'
    Wait-Element SeatVolume_C '105%'
    Invoke-Control PeerMute
    Wait-Element PeerMute '105%'
    Wait-Element SeatVolume_C '本机静音'
    Invoke-Scenario checkStatusIcons
    Close-MemberDetails
    Invoke-Control ChatDevices1
    Wait-Element PeerMute '105%'
    Invoke-Control MemberIdentity
    Wait-Element 'C-DEMO'
    Invoke-Ui wait-for MessageDevices -p Name --value '接收范围 · 2 人' -t 2500 | Out-Null
    Invoke-Control PeerMute
    Wait-Element PeerMute '仅将此人静音'
    Wait-Element PeerVolumeValue '105%'
    Invoke-Control ResetPeerVolume
    Wait-Element PeerVolumeValue '100%'
    Close-MemberDetails
    Write-Output 'PASS icon-only member states, right-click details, local volume shared with chat, reception statistics'
    Invoke-Ui send-keys enter --target VerificationProgress --via send-input | Out-Null
    Wait-Element PairState_C '待你核验'
    Wait-Element VerificationCount '1/3'
    Wait-Element VerificationAdvice '核对安全码'
    Invoke-Scenario one
    Wait-Element PairState_C '你已核验，等待对方核验'
    Assert-Absent MyVerificationComplete
    Save-Evidence one-sided
    Invoke-Scenario pending
    Wait-Element PairState_C '正在等双方的结果'
    Assert-Absent MyVerificationComplete
    Invoke-Scenario others
    Wait-Element MyVerificationComplete
    Wait-Element OtherPairsSummary '1 对未完成'
    Wait-Element VerificationCount '2/3'
    Invoke-Scenario otherPending
    Wait-Element OtherPairsSummary '1 对待确认'
    Invoke-Scenario verified
    Wait-Element VerificationCount '3/3'
    Invoke-Ui send-keys esc --via send-input | Out-Null
    Assert-Absent ProgressLevel
    Write-Output 'PASS solo through 3/3, local vs remote progress, keyboard Enter and Esc'

    Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
    Add-Type -ReferencedAssemblies 'UIAutomationTypes','UIAutomationClient' -TypeDefinition @'
using System.Windows.Automation;
public static class RoomProbe {
    public static volatile int Count;
    public static AutomationEventHandler Handler = (src,e) => Count++;
}
'@
    $window = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr][long]$hwnd)
    $condition = [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::AutomationIdProperty, 'RoomSecurity')
    $label = $window.FindFirst([System.Windows.Automation.TreeScope]::Descendants,$condition)
    $live = [System.Windows.Automation.AutomationElementIdentifiers]::LiveRegionChangedEvent
    [System.Windows.Automation.Automation]::AddAutomationEventHandler($live,$label,[System.Windows.Automation.TreeScope]::Element,[RoomProbe]::Handler)
    try {
        Invoke-Scenario restore
        Invoke-Ui focus VerificationProgress | Out-Null
        Invoke-Ui wait-for VerificationProgress -p HasKeyboardFocus --value True -t 2500 | Out-Null
        Invoke-Scenario rotate
        Invoke-Scenario rotate
        Test-RoomStatus '安全等级已就绪'
        if ([RoomProbe]::Count -ne 0) { throw 'Continuous rotation announced a security change' }
        Invoke-Scenario rotateMissing
        Invoke-Scenario rotateMissing
        Wait-Element RoomSecurity '正在确认'
        if ($label.Current.Name.Contains('名单已变')) { throw 'Same-roster warning' }
        Invoke-Scenario rotate
        Test-RoomStatus '安全等级已就绪'
        Invoke-Scenario changed
        Invoke-Scenario changed
        Wait-Element RoomSecurity '名单已变'
        Start-Sleep -Milliseconds 350
        if ([RoomProbe]::Count -ne 3) { throw "Unexpected live announcements $([RoomProbe]::Count)" }
        $focused = [System.Windows.Automation.AutomationElement]::FocusedElement.Current
        if ($focused.AutomationId -ne 'VerificationProgress') {
            if ($focused.ProcessId -ne $launch.ProcessId) { throw 'The test window lost foreground activation during the focus check' }
            throw "The announcement moved keyboard focus to $($focused.AutomationId)"
        }
    } finally {
        [System.Windows.Automation.Automation]::RemoveAutomationEventHandler($live,$label,[RoomProbe]::Handler)
    }
    Write-Output 'PASS silent continuous rotation, UIA live-region events on missing evidence, recovery and roster change only, no focus theft'

    Invoke-Scenario limited
    Invoke-Scenario file
    Wait-Element ChatDevices2
    Invoke-Scenario verified
    Invoke-Control ChatDevices2
    Wait-Element '新设备 · 未核验'
    Wait-Element PeerVolume
    Invoke-Control MemberIdentity
    Invoke-Scenario reentered
    Assert-Absent PeerVolume
    Assert-Absent CheckDevice_D
    Wait-Element 'C-DEMO'
    Close-MemberDetails
    Invoke-Scenario one
    Invoke-Scenario blacklist
    Wait-Element BlockedDevice_device-d
    Invoke-Scenario both
    Invoke-Scenario both
    Assert-Absent FriendCheck_C
    Assert-Absent ViewVerifications
    Assert-Absent ReviewInvitation
    Test-ReturnCall Yellow
    Test-Status '2/0/0/1/0'
    Invoke-Control ReturnCall
    Wait-Element ReviewInvitation
    Test-Status '2/0/1/1/0'
    Invoke-Control ReviewInvitation
    Wait-Element PrimaryButton
    Assert-Absent DialogMute
    Invoke-Control PrimaryButton
    Wait-Element VerificationStep
    Assert-Absent VerificationMic
    Assert-Absent DialogMute
    Invoke-Scenario compare
    Wait-Element PrivateLabel
    Wait-Element VerificationGroup_1
    Wait-Element VerificationGroup_2
    Wait-Element VerificationGroup_3
    Invoke-Scenario mask
    Invoke-Scenario changed
    Wait-Element VerificationSecurity '名单已变'
    Save-Evidence compare-redacted
    Invoke-Scenario one
    Wait-Element PrivateLabel Robin
    Invoke-Ui wait-for ConfirmVerification -p IsEnabled --value True -t 2000 | Out-Null
    Invoke-Control MinimizeVerification
    Wait-Element ResumeVerification
    Invoke-Ui wait-for MicButton -p Name --value 关麦 -t 2000 | Out-Null
    Invoke-Control MicButton
    Invoke-Ui wait-for MicButton -p Name --value 开麦 -t 2000 | Out-Null
    Wait-Element StageMicrophone '麦克风已静音'
    Invoke-Scenario contacts
    Assert-Absent ResumeVerification
    Invoke-Control ReturnCall
    Wait-Element ResumeVerification
    Invoke-Scenario adding
    Invoke-Control ResumeVerification
    Wait-Element PrivateLabel
    Assert-Absent VerificationMic
    Invoke-Scenario reentered
    Assert-Absent VerificationStep
    Invoke-Ui wait-for MicButton -p Name --value 开麦 -t 2000 | Out-Null
    Assert-Absent ReviewInvitation
    Test-Status '2/1/1/1/0'
    Invoke-Scenario dismiss
    Wait-Element RoomSecurity
    Invoke-Scenario one
    Invoke-Control VerificationProgress
    Wait-Element ProgressCheck_C
    Invoke-Control ProgressCheck_C
    Wait-Element VerificationStep
    Invoke-Scenario expired
    Assert-Absent VerificationStep
    Invoke-Scenario dismiss
    Invoke-Scenario limited
    Invoke-MemberCheck C
    Wait-Element VerificationStep
    Invoke-Control CancelVerification
    Assert-Absent VerificationStep
    Write-Output 'PASS source binding, re-invite, accept, room-only mic control, resume, re-entry, expiry and cancel'

    Invoke-Scenario crossed
    Invoke-MemberCheck C
    Wait-Element PrimaryButton
    Invoke-Control CloseButton
    Assert-Absent PrimaryButton
    Invoke-Scenario busy
    Invoke-MemberCheck C
    Wait-Element '对方正忙，请稍后再邀请。'
    Invoke-Control CloseButton
    Assert-Absent PrimaryButton
    foreach ($result in 'failed','saved','invalidTag') {
        Invoke-MemberCheck C
        Wait-Element VerificationStep
        Invoke-Scenario compare
        Wait-Element PrivateLabel Robin
        Invoke-Control ConfirmVerification
        Wait-Element VerificationStep '已确认，等待对方'
        Invoke-Scenario $result
        Assert-Absent VerificationStep
        Test-RoomStatus '安全等级受限'
        Invoke-Scenario dismiss
    }
    Invoke-MemberCheck C
    Wait-Element VerificationStep
    Invoke-Scenario compare
    Invoke-Control MismatchVerification
    Assert-Absent VerificationStep
    Wait-Element '与「Robin」核对的数字不一致，通话仍在继续。请先检查设备安全，通过其他可信渠道确认对方身份后再试。'
    Test-RoomStatus '安全等级受限'
    Invoke-Scenario checkSeats
    Save-Evidence 'mismatch'
    Invoke-Scenario dismiss
    Invoke-MemberCheck C
    Wait-Element VerificationStep
    Invoke-Control CancelVerification
    Assert-Absent VerificationStep
    Test-RoomStatus '安全等级受限'
    Write-Output 'PASS historical attachment, crossed and busy requests, local result without false upgrade, invalid tag, mismatch and retry in the same call'
    Invoke-Scenario limited
    Invoke-Scenario message
    Invoke-Control ListenButton
    Invoke-Ui wait-for ListenButton -p Name --value 恢复收听 -t 2000 | Out-Null
    Invoke-Control MicButton
    Test-Status '2/1/1/2/0' 'Chirp · 麦克风已开，未收听'
    Invoke-Scenario checkStatusIcons
    Invoke-Scenario checkMicWarning
    Save-Evidence mic-warning
    Invoke-Control MicButton
    Invoke-Control ListenButton
    Invoke-Scenario dark
    Invoke-Scenario minimum
    Wait-Element ChatComposer
    Invoke-Control ChatButton
    Assert-Absent ChatComposer
    Invoke-Control ChatButton
    Wait-Element ChatComposer
    Invoke-Scenario verified
    Invoke-Scenario rotate
    Test-RoomStatus 'Security ready'
    Invoke-Scenario rotateMissing
    Wait-Element RoomSecurity 'Checking'
    Invoke-Scenario checkSecurityStrip
    Invoke-Ui wait-for VerificationProgress -p Name --value 'View security status' -t 2500 | Out-Null
    Save-Evidence dark-rotation
    Invoke-Scenario changed
    Wait-Element RoomSecurity 'Roster changed'
    Invoke-Scenario verified
    Invoke-Scenario minimize
    Start-Sleep -Milliseconds 500
    Invoke-Scenario drop
    Start-Sleep -Milliseconds 350
    Test-Status '2/1/1/2/0' 'Chirp'
    Invoke-Scenario trayMenu
    Invoke-WinAppChecked ui wait-for TrayOpen -a $launch.ProcessId --type MenuItem -p Name --value 'Open Chirp' -t 3500 | Out-Null
    Invoke-WinAppChecked ui wait-for TrayExit -a $launch.ProcessId --type MenuItem -p Name --value 'Exit Chirp' -t 3500 | Out-Null
    Invoke-WinAppChecked ui invoke TrayOpen -a $launch.ProcessId --type MenuItem | Out-Null
    Test-RoomStatus 'Limited security'
    Assert-Absent Banner
    Write-Output 'PASS minimized duplicate downgrade without a tray notification, clean tray tooltip and menu'
    Invoke-Scenario contacts
    Test-ReturnCall Yellow 'Return to room'
    Save-Evidence return-dark
    Invoke-Scenario verified
    Test-ReturnCall Blue 'Return to room'
    Invoke-Scenario minimum
    Invoke-Scenario others
    Test-ReturnCall Yellow 'Return to room'
    Save-Evidence return-minimum
    Invoke-Scenario wide
    Wait-Element FriendsCategoryTab0
    Wait-Element FriendsCategoryTab1 'Blacklist'
    Assert-Absent FriendsCategoryTab2
    Test-ReturnCall Yellow 'Return to room'
    Invoke-Scenario verified
    Test-ReturnCall Blue 'Return to room'
    Save-Evidence return-blue
    Invoke-Scenario drop
    Test-ReturnCall Yellow 'Return to room'
    Assert-Absent Banner
    Test-Status '2/1/1/2/0' 'Chirp'
    Write-Output 'PASS single return label, yellow for incomplete pairs including other members, blue after verification'
    Assert-Absent FriendsRooms
    Invoke-Scenario mic-left
    Wait-Element FriendsRooms 'Browse rooms'
    Assert-Absent ReturnCall
    Write-Output 'PASS only the sidebar returns to a call, and the friends page updates on leave'
} finally {
    try {
        if ($launched) {
            if (!$fixtureProcess.HasExited) { Invoke-Scenario stop }
            Invoke-WinAppChecked ui yield | Out-Null
        }
    } finally {
        $env:WINAPP_UI_WORKFLOW_ID = $before
        $env:CHIRP_ROOM_TEST = $oldTest
    }
}

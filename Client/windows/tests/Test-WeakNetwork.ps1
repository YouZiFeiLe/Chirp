# Windows x64. Build the staged dependencies with Build-Native.ps1 first.
# This suite uses a private loopback gateway, temporary identities and synthetic
# traffic. Real SFU tests are separate in Test-RoomMedia.ps1 -Case WeakNetwork.
[CmdletBinding(DefaultParameterSetName = 'Suite')]
param(
    [Parameter(ParameterSetName = 'Suite')][Parameter(ParameterSetName = 'Downloads')]
    [Parameter(ParameterSetName = 'Jitter')][Parameter(ParameterSetName = 'Backlog')]
    [ValidateRange(1, 100)][int]$Count = 1,
    [Parameter(Mandatory, ParameterSetName = 'Downloads')][switch]$SweepDownloads,
    [Parameter(Mandatory, ParameterSetName = 'Jitter')][switch]$SweepJitter,
    [Parameter(Mandatory, ParameterSetName = 'Backlog')][switch]$MeasureBacklog,
    [Parameter(Mandatory, ParameterSetName = 'Solo')][ValidateRange(1, 180)][int]$SoloMinutes,
    [switch]$Race
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$dest = (Resolve-Path (Join-Path $root '.build/winui-native')).Path
$tests = @(
    'WindowsRenewalVectors', 'WindowsRenewalLimits', 'WindowsBoundedPermitRetry',
    'WindowsDirectoryPoll', 'WindowsTrustWindow', 'WindowsRecoverySignal',
    'WindowsPermitBudget', 'WindowsRenewalCommitDeadline', 'WindowsPermitStreamReset',
    'RoomControlAdmission', 'RoomControlResponse', 'RoomDiagnostics', 'TunnelReadAhead',
    'RecordFrameBoundaries', 'RecordHeaderBatch', 'RecordHeaderClose',
    'FileRateFollowsRoom', 'FileRateFollowsMedia', 'UploadSlices', 'UploadYieldsDuringStall',
    'RejoinAfterLostRelease', 'WindowsEarlyPair', 'ReconnectCadence',
    'RoomRejoinPolicy', 'RoomRejoinLease', 'RoomRejoinBudget', 'RoomRejoinPreflight',
    'RoomRejoinDeadline', 'RoomRejoinPermitDenied', 'RoomRejoinTunnel', 'RoomRejoinDenied',
    'RoomRejoinRemoval', 'RoomRejoinPassword',
    'ReconnectAfterRouteFailure', 'InterruptReconnect',
    'WindowsPendingOffer', 'WindowsPendingPair', 'WindowsPendingPin',
    'WindowsWeakNetwork', 'WindowsPeerSpikes', 'WindowsPermitHistory', 'WindowsSharedStall', 'WindowsContendedLink', 'WindowsContendedUpload',
    'WindowsCompetingDownloads', 'WindowsSoloWriteBacklog', 'WindowsOneWeakPeer', 'WindowsReplyDuringBlockedWrite',
    'WindowsPermitTiming', 'WindowsPermitBusy', 'WindowsRevocationDuringDownloads', 'WindowsSaturatedRotation', 'WebRTCFilePriority'
)
$timeout = $Count * 6 + 2
$previousSolo = $env:CHIRP_TEST_SOLO_MINUTES
$previousSweep = $env:CHIRP_TEST_DOWNLOAD_SWEEP
if ($SweepDownloads) { $tests = @('WindowsSoloWriteBacklog') }
if ($SweepJitter) { $tests = @('WindowsChangingPath') }
if ($MeasureBacklog) {
    Write-Output 'Safety measurement only. Check retained=true/false separately for call retention.'
    $tests = @('WindowsBacklogBoundary')
}
if ($SoloMinutes) {
    $tests = @('WindowsSoloSoak')
    $timeout = $SoloMinutes + 3
}
$pattern = '^Test(' + ($tests -join '|') + ')$'
$exe = Join-Path $dest ("weak-network-{0}.test.exe" -f [guid]::NewGuid().ToString('N'))
$previousCgo = $env:CGO_ENABLED
Push-Location $root
try {
    foreach ($file in 'windows.mod', 'chirp_mls_native.dll') {
        if (!(Test-Path -LiteralPath (Join-Path $dest $file) -PathType Leaf)) {
            throw "Missing $file. Run Client/windows/scripts/Build-Native.ps1 first."
        }
    }
    $env:CGO_ENABLED = [string][int]$Race.IsPresent
    $env:CHIRP_TEST_DOWNLOAD_SWEEP = [string][int]$SweepDownloads.IsPresent
    if ($SoloMinutes) { $env:CHIRP_TEST_SOLO_MINUTES = [string]$SoloMinutes }
    $options = @(if ($Race) { '-race' })
    go test @options "-modfile=$dest/windows.mod" -tags integration -c -o $exe ./Client/windows/engine
    if ($LASTEXITCODE) { throw 'Windows weak network test compilation failed' }
    Set-Location Client/windows/engine
    $listed = @(& $exe '-test.list' $pattern | Where-Object { $_ -cmatch $pattern })
    if ($LASTEXITCODE -or $listed.Count -ne $tests.Count) { throw 'Incomplete Windows weak network test selection' }
    & $exe '-test.v' "-test.count=$Count" "-test.timeout=${timeout}m" '-test.run' $pattern
    if ($LASTEXITCODE) { throw 'Windows weak network suite failed' }
} finally {
    Pop-Location
    $env:CGO_ENABLED = $previousCgo
    $env:CHIRP_TEST_SOLO_MINUTES = $previousSolo
    $env:CHIRP_TEST_DOWNLOAD_SWEEP = $previousSweep
    if (Test-Path -LiteralPath $exe -PathType Leaf) { Remove-Item -LiteralPath $exe -Force }
}

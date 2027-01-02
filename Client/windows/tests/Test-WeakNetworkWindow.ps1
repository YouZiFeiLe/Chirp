#requires -Version 7.2
# Build-Native.ps1 -Test must have completed. All child runs share one wall
# clock budget. Never reduce the real permit or rotation durations for a test.
param(
    [Parameter(Mandatory)][string]$LiveKit,
    [switch]$Race,
    [switch]$Rehearsal
)
$ErrorActionPreference = 'Stop'
$clock = [Diagnostics.Stopwatch]::StartNew()
$limit = [TimeSpan]::FromMinutes(19) # reserve one minute for shutdown
$root = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../../..')).Path
$server = (Resolve-Path -LiteralPath $LiveKit).Path
$python = (Get-Command python -CommandType Application | Select-Object -First 1).Source
$results = New-Item -Type Directory -Path (Join-Path $root ('.build/weak-network/' + [guid]::NewGuid().ToString('N')))
$minutes, $rounds = if ($Rehearsal) { 2, 2 } else { 12, 11 }
$workers = [Collections.Generic.List[object]]::new()
$failed = [Collections.Generic.List[string]]::new()

function Start-WindowCheck([string]$name, [string]$program, [string[]]$arguments, [bool]$checkTrace = $false) {
    $info = [Diagnostics.ProcessStartInfo]::new($program)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.WorkingDirectory = $root
    $info.Environment['CGO_ENABLED'] = [string][int]($Race -and !$checkTrace)
    $info.Environment['CHIRP_WINDOWS_CORE_CHECKS'] = Join-Path $root '.build/winui-native/CoreChecks/CoreChecks.dll'
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    foreach ($argument in $arguments) { $info.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::Start($info)
    $workers.Add([pscustomobject]@{
        Name = $name
        Process = $process
        Output = $process.StandardOutput.ReadToEndAsync()
        Errors = $process.StandardError.ReadToEndAsync()
        Trace = $checkTrace
    })
}

function Start-WindowSuite([string]$name, [string[]]$options, [switch]$Media, [switch]$Soak) {
    $script = if ($Media) { 'Test-RoomMedia.ps1' } else { 'Test-WeakNetwork.ps1' }
    $argv = @('-NoProfile', '-NonInteractive', '-File', (Join-Path $PSScriptRoot $script)) + $options
    if ($Media) { $argv += @('-LiveKit', $server) }
    if ($Race -and !$Soak) { $argv += '-Race' }
    Start-WindowCheck $name (Join-Path $PSHOME 'pwsh.exe') $argv $Soak.IsPresent
}

Write-Output "Windows weak network results in $($results.FullName)"
try {
    Start-WindowSuite 'solo' @('-SoloMinutes', $minutes)
    Start-WindowSuite 'clean' @('-Case', 'Soak', '-Rounds', $rounds) -Media -Soak
    Start-WindowSuite 'congested' @('-Case', 'Soak', '-Rounds', $rounds, '-WeakPath') -Media -Soak
    Start-WindowSuite 'suite' @('-Count', 1)
    Start-WindowSuite 'jitter' @('-SweepJitter')
    Start-WindowSuite 'downloads' @('-SweepDownloads')
    Start-WindowSuite 'media' @('-Case', 'WeakNetwork', '-LongDownloads') -Media
    Start-WindowSuite 'rotation' @('-Case', 'WeakRotation') -Media
    Start-WindowSuite 'rejoin' @('-Case', 'Rejoin') -Media
    while ($workers.Count -and $clock.Elapsed -lt $limit) {
        foreach ($worker in $workers.ToArray()) {
            if (!$worker.Process.HasExited -or !$worker.Output.IsCompleted -or !$worker.Errors.IsCompleted) { continue }
            $name = $worker.Name
            $output = $worker.Output.GetAwaiter().GetResult()
            $errors = $worker.Errors.GetAwaiter().GetResult()
            [IO.File]::WriteAllText((Join-Path $results.FullName "$name.log"), $output + $errors)
            $code = $worker.Process.ExitCode
            $worker.Process.Dispose()
            [void]$workers.Remove($worker)
            Write-Output ("{0:mm\:ss} {1} exit={2}" -f $clock.Elapsed, $name, $code)
            if ($code) { $failed.Add($name); continue }
            if ($worker.Trace) {
                if ($output -notmatch '(?m)^Anonymous observations in (\.build/room-rotation/R11/media-[a-f0-9]{32})\r?$') {
                    $failed.Add("$name missing trace")
                    continue
                }
                Start-WindowCheck "$name-report" $python @('-B', '-X', 'utf8',
                    'Client/windows/tests/measure_room_rotation.py', $Matches[1],
                    '--expect-rounds', $rounds, '--require-continuity')
            }
        }
        if ($workers.Count) { Start-Sleep -Milliseconds 250 }
    }
} finally {
    foreach ($worker in $workers) {
        $failed.Add("$($worker.Name) interrupted")
        try {
            if (!$worker.Process.HasExited) { $worker.Process.Kill($true) }
        } catch [InvalidOperationException] {
            if (!$worker.Process.HasExited) { throw }
        } finally {
            $worker.Process.Dispose()
        }
    }
}
if ($failed.Count) { throw ("Failed or unfinished checks: " + ($failed -join ', ')) }
Write-Output 'All suites and both continuity reports passed.'

# Runs only in the isolated WinUI copy with a synthetic recorder and RPCs.
function Test-ReturnStep([string]$mode, [string]$pattern='*') {
    Invoke-Scenario "mic-$mode"
    for ($i=0; $i -lt 30 -and $status -notlike "*$pattern*"; $i++) { Invoke-Scenario mic-read }
    if ($status -notlike "*$pattern*") { throw "$mode expected $pattern, got $status" }
    Write-Output "$mode $status"
}
Invoke-Scenario wide
Test-ReturnStep returnInit
Invoke-Ui focus JoinRoom | Out-Null
Invoke-Control JoinRoom
Test-ReturnStep read 'held=preflight-'
Test-ReturnStep reply 'held=enter-'
Test-ReturnStep waiting
Test-ReturnStep reply 'entry=E1-'
Invoke-Ui focus LeaveButton | Out-Null
Test-ReturnStep ready 'held=mute-'
Test-ReturnStep open
Test-ReturnStep reply 'live=True*connected=1'
Test-ReturnStep pulse 'frames=1'
Test-ReturnStep return 'held=rejoin-*choice=True*input=False*returns=1'
Wait-Element CancelEntry '取消重连'
Save-Evidence rejoin-open
Test-ReturnStep retry 'held=rejoin-*choice=True*returns=2'
Test-ReturnStep waiting 'entry=-*live=False'
Test-ReturnStep reply 'entry=-*live=False'
Test-ReturnStep media 'entry=-*live=False*connected=1'
Wait-Element CancelEntry
Test-ReturnStep ready 'held=mute-*entry=E3-*input=False*connected=2'
Test-ReturnStep reply 'live=False'
Test-ReturnStep open 'live=True'
Test-ReturnStep pulse 'frames=2'
Write-Output 'PASS return with confirmed open mic, failed first attempt and new permit before usable media'

Test-ReturnStep tunnel 'entry=-*live=False'
Wait-Element CancelRoomReturn '仅取消房间重连'
Save-Evidence rejoin-login-open
Test-ReturnStep online 'held=rejoin-*choice=True*returns=3'
Test-ReturnStep reply
Test-ReturnStep ready 'held=mute-*connected=3'
Test-ReturnStep open
Test-ReturnStep reply 'live=True'
Invoke-Control MicButton
Test-ReturnStep read 'intent=False input=False'
Test-ReturnStep tunnel 'entry=-*live=False'
Wait-Element CancelRoomReturn '仅取消房间重连'
Invoke-Scenario dark
Save-Evidence rejoin-login-muted
Test-ReturnStep online 'held=rejoin-*choice=False*returns=4'
Wait-Element CancelEntry 'Stop reconnecting'
Save-Evidence rejoin-muted
Invoke-Ui click Room_other | Out-Null
Wait-Element CancelEntry 'Stop reconnecting'
Save-Evidence rejoin-other-room
Invoke-Ui click Room_test | Out-Null
Invoke-Scenario settings
Wait-Element CancelEntry
Save-Evidence rejoin-elsewhere
Invoke-Scenario lobby
Test-ReturnStep ready 'entry=-*live=False'
Test-ReturnStep reply 'entry=E5-*intent=False input=False permit=False live=False*connected=4'
Test-ReturnStep pulse 'frames=2'
Write-Output 'PASS open and muted across login changes, English and Chinese, cancellation stays available away from lobby'

Test-ReturnStep backoff 'choice=False*returns=4'
Invoke-Control CancelEntry
Test-ReturnStep read 'choice= intent=False*returns=4 cancelled=1'
Assert-Absent CancelEntry
Test-ReturnStep joinHint 'muted'
Invoke-Control JoinRoom
Test-ReturnStep read 'held=preflight-*choice=False'
Test-ReturnStep reply
Test-ReturnStep ready
Test-ReturnStep reply 'entry=E6-*live=False'
Test-ReturnStep return 'held=rejoin-*returns=5'
Test-ReturnStep waiting 'entry=-'
Invoke-Control CancelEntry
Test-ReturnStep read 'returns=5 cancelled=2'
Test-ReturnStep reply 'entry=-*live=False'
Test-ReturnStep ready 'entry=-*live=False'
Test-ReturnStep pulse 'frames=2'
Assert-Absent CancelEntry
Write-Output 'PASS cancel during backoff and pending entry, ignore late receipts and room snapshots'

Invoke-Control JoinRoom
Test-ReturnStep read 'held=preflight-*choice=False'
Test-ReturnStep reply
Test-ReturnStep ready
Test-ReturnStep reply 'entry=E8-*live=False*connected=6'
Test-ReturnStep tunnel 'entry=-*live=False'
Wait-Element CancelRoomReturn 'Skip rejoining the room'
Invoke-Control CancelRoomReturn
Test-ReturnStep read 'cancelled=3'
Assert-Absent CancelRoomReturn
Save-Evidence rejoin-login-cancelled
Test-ReturnStep online 'entry=-*returns=5'
Wait-Element JoinRoom
Assert-Absent CancelEntry
Test-ReturnStep joinHint 'muted'
Write-Output 'PASS cancel room return without cancelling login recovery'

Invoke-Control JoinRoom
Test-ReturnStep read 'held=preflight-*choice=False'
Test-ReturnStep reply
Test-ReturnStep ready
Test-ReturnStep reply 'entry=E9-*live=False*connected=7'
Test-ReturnStep deny
Test-ReturnStep return 'entry=-*returns=5 cancelled=4'
Assert-Absent CancelEntry
Test-ReturnStep pulse 'frames=2'
Write-Output 'PASS revoked microphone access prevents automatic entry even when muted'

Test-ReturnStep repair
Invoke-Control JoinRoom
Test-ReturnStep read 'held=preflight-*choice=False'
Test-ReturnStep reply
Test-ReturnStep ready
Test-ReturnStep reply 'entry=E10-*live=False*connected=8'
Test-ReturnStep return 'held=rejoin-*returns=6'
Test-ReturnStep reply
Test-ReturnStep swapSpeaker
Test-ReturnStep ready 'entry=-*input=False*returns=6 cancelled=5 connected=8'
Assert-Absent CancelEntry
Wait-Element Banner
Test-ReturnStep restoreSpeaker
Test-ReturnStep ready 'entry=-*live=False'
Test-ReturnStep pulse 'frames=2'
Write-Output 'PASS changed output after reservation cancels return before playback'

Invoke-Control JoinRoom
Test-ReturnStep read 'held=preflight-*choice=False'
Test-ReturnStep reply
Test-ReturnStep ready
Test-ReturnStep reply 'entry=E12-*live=False*connected=9'
Assert-Absent Banner
Test-ReturnStep return 'held=rejoin-*returns=7'
Test-ReturnStep retry 'held=rejoin-*returns=8'
Test-ReturnStep retry 'held=rejoin-*returns=9'
Wait-Element CancelEntry
Assert-Absent Banner
Save-Evidence rejoin-last
Test-ReturnStep CONNECTION_LOST 'entry=-*returns=9 cancelled=6'
Assert-Absent CancelEntry
Wait-Element JoinRoom
Test-ReturnStep joinHint 'muted'
Save-Evidence rejoin-failed
Invoke-Scenario dismiss
Write-Output 'PASS three unsuccessful attempts restore manual join and keep the mute choice'

Invoke-Control JoinRoom
Test-ReturnStep read 'held=preflight-*choice=False'
Test-ReturnStep reply
Test-ReturnStep ready
Test-ReturnStep reply 'entry=E16-*live=False*connected=10'
Invoke-Control LeaveButton
Test-ReturnStep read 'leaving=True'
Test-ReturnStep return 'entry=-*returns=9 cancelled=7'
Invoke-Ui send-keys esc --via send-input | Out-Null
Test-ReturnStep read 'leaving=False'
Assert-Absent CancelEntry
Invoke-Scenario dismiss
Write-Output 'PASS losing the network during a leave confirmation does not rejoin'

Invoke-Control JoinRoom
Test-ReturnStep read 'held=preflight-*choice=False'
Test-ReturnStep reply
Test-ReturnStep ready
Test-ReturnStep reply 'entry=E17-*live=False*connected=11'
Test-ReturnStep refused 'entry=-*returns=9 cancelled=8'
Assert-Absent CancelEntry
Write-Output 'PASS a stale offer cannot override a refusal'

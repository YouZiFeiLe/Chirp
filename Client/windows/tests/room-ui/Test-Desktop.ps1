# The fixture redirects the system launchers and never changes the host clock.
Invoke-Scenario minimum
Invoke-Scenario updateSignIn
Invoke-Scenario clockBehind
Invoke-Ui wait-for OpenTimeSettings -p IsEnabled --value True -t 2500 | Out-Null
Invoke-Ui wait-for RetryNetworkClock -p IsEnabled --value True -t 2500 | Out-Null
Save-Evidence clock-zh
Invoke-Scenario preview
Invoke-Control OpenTimeSettings
Wait-Element 'Test panel opened'
Invoke-Ui invoke CloseButton --root Banner | Out-Null
Invoke-Control RetryNetworkClock
Wait-Element ClockRetryStatus '12 秒后联网核对'
Assert-Absent RetryNetworkClock
Invoke-Ui invoke CloseButton --root ClockNotice | Out-Null
Wait-Element ClockSummary
Invoke-Control ClockSummary
Wait-Element ClockRetryStatus '12 秒后联网核对'
Invoke-Ui wait-for OpenTimeSettings -p IsEnabled --value True -t 2500 | Out-Null
Invoke-Scenario blockPanel
Invoke-Control OpenTimeSettings
Wait-Element '无法自动打开日期和时间设置。请按 Win + I，选择「时间和语言」→「日期和时间」。'
Invoke-Ui invoke CloseButton --root Banner | Out-Null
Invoke-Scenario clockBusy
Wait-Element ClockRetryStatus '正在联网核对时间'
Invoke-Scenario clockOK
Assert-Absent ClockNotice
Invoke-Scenario account
Invoke-Scenario dark
Invoke-Scenario clockOffline
Assert-Absent OpenTimeSettings
Invoke-Ui wait-for AuthorizeDevice -p IsEnabled --value False -t 2500 | Out-Null
Invoke-Control RetryNetworkClock
Wait-Element ClockRetryStatus 'Checking online in 12 s'
Invoke-Scenario clockBehind
Invoke-Control RetryNetworkClock
Wait-Element ClockRetryStatus 'Checking online in 12 s'
Save-Evidence clock-en
Invoke-Scenario minimize
Invoke-Scenario preview
Invoke-Scenario restore
Invoke-Scenario clockOK
Assert-Absent ClockNotice
Invoke-Ui wait-for AuthorizeDevice -p IsEnabled --value True -t 2500 | Out-Null
[ordered]@{
    status = 'PASS'
    scenarios = @('date and time fallback and failure', 'clock retries before sign-in and pairing', 'localized DWM submissions including minimized')
    screenshots = @(Get-ChildItem -LiteralPath $evidence -Filter '*.png' | Select-Object -ExpandProperty FullName)
} | ConvertTo-Json | Set-Content -LiteralPath "$work/test-results.json"
Write-Output 'PASS Windows clock actions and taskbar privacy artwork'

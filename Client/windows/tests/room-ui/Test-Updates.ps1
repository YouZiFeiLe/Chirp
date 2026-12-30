# Use the isolated release responses in Fixture.cs. Never launch a browser.
function Test-VersionRow([string]$label) {
    Wait-Element AppVersion
    Invoke-Ui wait-for CheckForUpdates -p Name --value $label -t 2500 | Out-Null
    Invoke-Ui wait-for CheckForUpdates -p IsKeyboardFocusable --value True -t 2500 | Out-Null
    Invoke-Ui wait-for CheckForUpdates -p IsOffscreen --value False -t 2500 | Out-Null
}
function Test-DownloadLink([string]$label) {
    Invoke-Ui wait-for OpenDownloadPage --type Hyperlink -p Name --value $label -t 2500 | Out-Null
    Invoke-Ui wait-for OpenDownloadPage -p IsKeyboardFocusable --value True -t 2500 | Out-Null
}
Invoke-Scenario account
Invoke-Scenario settings
Invoke-Scenario minimum
Invoke-Scenario endOfPage
Test-VersionRow '检查更新'
Save-Evidence settings-zh
Invoke-Scenario dark
Invoke-Scenario endOfPage
Test-VersionRow 'Check for updates'
Save-Evidence settings-en
Invoke-Scenario updateFailed
Invoke-Scenario updateStartup
Assert-Absent UpdateNotice
Assert-Absent Banner
Invoke-Control CheckForUpdates
Wait-Element "Couldn’t check for updates. Try again later."
Invoke-Scenario updateLatest
Invoke-Control CheckForUpdates
Wait-Element 'Chirp is up to date.'
Invoke-Scenario updateNewer
Invoke-Control CheckForUpdates
Test-DownloadLink 'Open download page'
Assert-Absent 'Chirp is up to date.'
Save-Evidence newer-en
Invoke-Ui invoke CloseButton --root UpdateNotice | Out-Null
Assert-Absent OpenDownloadPage
Invoke-Scenario updateSignIn
Invoke-Scenario light
Wait-Element WelcomeSettings
Invoke-Scenario updateStartup
Test-DownloadLink '前往下载页'
Save-Evidence startup-zh
Invoke-Ui invoke CloseButton --root UpdateNotice | Out-Null
Assert-Absent OpenDownloadPage
Invoke-Control WelcomeSettings
Test-VersionRow '检查更新'
Save-Evidence welcome-zh
Invoke-Scenario updateLatest
Invoke-Control CheckForUpdates
Wait-Element 'Chirp 已是最新版本。'
Invoke-Scenario updateNewer
Invoke-Control CheckForUpdates
Test-DownloadLink '前往下载页'
Save-Evidence newer-zh
Invoke-Control LanguageChoice
Invoke-Ui wait-for English --type ListItem -t 3000 | Out-Null
Invoke-Ui invoke English --type ListItem | Out-Null
Test-DownloadLink 'Open download page'
Invoke-Control 'Done'
Assert-Absent PrivacyPolicy
Invoke-Scenario dark
Invoke-Control WelcomeSettings
Test-VersionRow 'Check for updates'
Save-Evidence welcome-en
[ordered]@{
    status = 'PASS'
    scenarios = @('silent startup failure', 'current, offline and newer releases', 'keyboard access before and after sign-in')
    screenshots = @(Get-ChildItem -LiteralPath $evidence -Filter '*.png' | Select-Object -ExpandProperty FullName)
} | ConvertTo-Json | Set-Content -LiteralPath "$work/test-results.json"
Write-Output 'PASS Windows update checks before and after sign-in'

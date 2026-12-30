# Dot-sourced by Test-RoomUI.ps1 -Account. No credentials or real protocol process.
function Test-DeletionDialog([string]$entry, [string]$image) {
    Wait-Element $entry
    Invoke-Scenario endOfPage
    Save-Evidence $entry
    Invoke-Control $entry
    Wait-Element AcknowledgeDeleteAccount
    Invoke-Ui wait-for CloseButton -p HasKeyboardFocus --value True -t 2500 | Out-Null
    Invoke-Ui wait-for AcknowledgeDeleteAccount -p IsOffscreen --value False -t 2500 | Out-Null
    Invoke-Ui wait-for PrimaryButton -p IsEnabled --value False -t 2500 | Out-Null
    Invoke-Control AcknowledgeDeleteAccount
    Invoke-Ui wait-for PrimaryButton -p IsEnabled --value True -t 2500 | Out-Null
    Save-Evidence $image
    Invoke-Control AcknowledgeDeleteAccount
    Invoke-Ui wait-for PrimaryButton -p IsEnabled --value False -t 2500 | Out-Null
    Invoke-Control CloseButton
    Assert-Absent AcknowledgeDeleteAccount
    Wait-Element $entry
}
function Test-PolicyLink([string]$label) {
    Invoke-Ui wait-for PrivacyPolicy --type Hyperlink -p Name --value $label -t 2500 | Out-Null
    Invoke-Ui wait-for PrivacyPolicy -p IsKeyboardFocusable --value True -t 2500 | Out-Null
    Wait-Element ProjectRepository
}
Invoke-Scenario wide
Invoke-Scenario account
Test-DeletionDialog DeleteAccount deletion-zh
Invoke-Scenario limited
Invoke-Scenario settings
Invoke-Scenario dark
Invoke-Scenario minimum
Test-PolicyLink 'Privacy policy and contact'
Test-DeletionDialog SettingsDeleteAccount deletion-en
Invoke-Scenario trayMenu
Invoke-WinAppChecked ui wait-for TrayReturnCall -a $launch.ProcessId --type MenuItem -p Name --value 'Return to call · Mic muted' -t 3500 | Out-Null
Invoke-WinAppChecked ui invoke TrayReturnCall -a $launch.ProcessId --type MenuItem | Out-Null
Wait-Element RoomSecurity
Assert-Absent SettingsDeleteAccount
Invoke-Scenario light
Invoke-Scenario wide
Invoke-Scenario account
Invoke-Scenario endOfPage
Invoke-Control DeleteAccount
Wait-Element AcknowledgeDeleteAccount
Invoke-Control AcknowledgeDeleteAccount
Invoke-Control PrimaryButton
Wait-Element WelcomeSettings
Invoke-Scenario deletionResult
Save-Evidence deleted-zh
Invoke-Control WelcomeSettings
Test-PolicyLink '隐私政策与联系方式'
Assert-Absent SettingsDeleteAccount
Assert-Absent DeleteAccount
Save-Evidence welcome-zh
Invoke-Control CloseButton
Assert-Absent PrivacyPolicy
foreach ($kind in 'register', 'recover') {
    Invoke-Scenario $kind
    Wait-Element '查看进度'
    Invoke-Control '查看进度'
    Wait-Element ApplicationApproved ($kind -eq 'register' ? '注册申请已批准' : '恢复申请已通过')
    Wait-Element LoginServer 'https://example.org'
    Wait-Element AutoSignInNextTime
    if ($kind -eq 'register') { Save-Evidence approved-zh }
    else {
        # A long name must stay readable to UI Automation while the title wraps and resizes.
        foreach ($size in 'minimum', 'wide') {
            Invoke-Scenario $size
            Wait-Element LoginDisplayName '沿着灯塔和白色风帆一路向南的海岸旅行者'
            Invoke-Ui wait-for AutoSignInNextTime -p IsOffscreen --value False -t 2500 | Out-Null
        }
        Save-Evidence recovery-long-name
    }
    Invoke-Control CloseButton
    Assert-Absent ApplicationApproved
    Wait-Element ($kind -eq 'register' ? '激活并登录' : '登录')
}
[ordered]@{
    status = 'PASS'
    scenarios = @('delete acknowledgement and cancel in My account and Settings', 'simulated deletion receipt', 'bilingual privacy links',
        'tray return to active call', 'registration and recovery approval to sign-in confirmation')
    screenshots = @(Get-ChildItem -LiteralPath $evidence -Filter '*.png' | Select-Object -ExpandProperty FullName)
} | ConvertTo-Json | Set-Content -LiteralPath "$work/test-results.json"
Write-Output 'PASS account and settings actions, privacy links, tray return and sign-in confirmations'

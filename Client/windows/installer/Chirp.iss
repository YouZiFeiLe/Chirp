#define AppVersion GetVersionNumbersString(ChirpSourceDir + "\Chirp.dll")
#define Scheme "chirp"
#define AppDataPublisher "cn.youzifeile.Chirp"
#define LocalSettingsKey "Software\" + AppDataPublisher + "\Windows\RoomSecurityV1"
#define DataDirectory "{localappdata}\" + AppDataPublisher + "\Windows\RoomSecurityV1"
#define RunningMutex "Local\cn.youzifeile.Chirp.Desktop.Running"

[Setup]
AppId=cn.youzifeile.chirp.windows
AppName=Chirp
AppVersion={#AppVersion}
AppPublisher=Chirp
VersionInfoVersion={#AppVersion}
PrivilegesRequired=lowest
SetupArchitecture=x64
ArchitecturesAllowed=x64os
ArchitecturesInstallIn64BitMode=x64os
MinVersion=10.0.17763
DefaultDirName={localappdata}\Programs\Chirp
DefaultGroupName=Chirp
DisableDirPage=no
DisableProgramGroupPage=yes
AppMutex={#RunningMutex}
RestartApplications=no
ChangesAssociations=yes
SetupIconFile=..\Chirp\Assets\AppIcon.ico
; Keep registry cleanup entries from earlier profile formats out of this log.
UninstallLogMode=overwrite
UninstallDisplayName=Chirp
UninstallDisplayIcon={app}\Chirp.exe
OutputBaseFilename=Chirp-Windows-{#AppVersion}-x64-Setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "chinesesimp"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"

[Messages]
english.ConfirmUninstall=Uninstall %1 and delete this PC's Chirp Windows Hello key, device identities, settings and cache?
chinesesimp.ConfirmUninstall=卸载 %1 并删除此电脑上的 Chirp Windows Hello 密钥、设备身份、设置和缓存吗？
english.UninstallAppRunningError=%1 is running. Exit Chirp from the tray, then click OK to continue.
chinesesimp.UninstallAppRunningError=%1 正在运行。请从托盘退出 Chirp，再点“确定”继续卸载。

[CustomMessages]
english.DesktopShortcutFailed=Chirp is installed, but the desktop shortcut could not be created. Open Chirp from the Start menu or run %1.
chinesesimp.DesktopShortcutFailed=Chirp 已安装，但未能创建桌面快捷方式。请从开始菜单打开 Chirp，或运行 %1。
english.CleanupFailed=Chirp could not finish removing its Windows Hello key and local data. Close Chirp and retry, or cancel the uninstall.
chinesesimp.CleanupFailed=未能完整清除 Chirp 的 Windows Hello 密钥和本机数据。请关闭 Chirp 后重试，或取消卸载。

; Re-register only the shipped directories, including those already present
; when replacing an older uninstall log. Never recursively remove user files.
[Dirs]
#include ChirpDirectories

[Files]
Source: "{#ChirpSourceDir}\*"; DestDir: "{app}"; Excludes: "*.pdb"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{userdesktop}\Chirp"; Filename: "{app}\Chirp.exe"; WorkingDir: "{app}"
Name: "{group}\Chirp"; Filename: "{app}\Chirp.exe"; WorkingDir: "{app}"
Name: "{group}\{cm:UninstallProgram,Chirp}"; Filename: "{uninstallexe}"; Flags: preventpinning
; Retry through [Icons] so Setup notifies Explorer and records only links it created.
Name: "{userdesktop}\Chirp"; Filename: "{app}\Chirp.exe"; WorkingDir: "{app}"; Check: DesktopShortcutMissing

[Registry]
; Update only missing icons or icons owned by the previous Chirp installation.
Root: HKCU; Subkey: "Software\Classes\.chirpkey\DefaultIcon"; ValueType: string; ValueData: """{app}\Assets\ChirpKey.ico"",0"; Check: CanSetFileIcon('.chirpkey', 'Assets\ChirpKey.ico')
Root: HKCU; Subkey: "Software\Classes\.chirplog\DefaultIcon"; ValueType: string; ValueData: """{app}\Assets\ChirpLog.ico"",0"; Check: CanSetFileIcon('.chirplog', 'Assets\ChirpLog.ico')
Root: HKCU; Subkey: "Software\Classes\{#Scheme}"; ValueType: string; ValueData: "URL:Chirp"
Root: HKCU; Subkey: "Software\Classes\{#Scheme}"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\{#Scheme}\DefaultIcon"; ValueType: string; ValueData: """{app}\Chirp.exe"",0"
Root: HKCU; Subkey: "Software\Classes\{#Scheme}\shell\open\command"; ValueType: string; ValueData: """{app}\Chirp.exe"" ""----ms-protocol:%1"""
Root: HKCU; Subkey: "{#LocalSettingsKey}"; Flags: dontcreatekey uninsdeletekey
Root: HKCU; Subkey: "Software\Microsoft\Windows\Shell\Associations\UrlAssociations\{#Scheme}"; Flags: dontcreatekey uninsdeletekeyifempty

[UninstallDelete]
Type: dirifempty; Name: "{group}"
Type: dirifempty; Name: "{app}"
Type: dirifempty; Name: "{localappdata}\{#AppDataPublisher}\Windows"
Type: dirifempty; Name: "{localappdata}\{#AppDataPublisher}"

[Code]
var
  PreviousAppDir: String;

procedure InitializeWizard;
begin
  RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{#SetupSetting("AppId")}_is1',
                      'InstallLocation', PreviousAppDir);
end;

function DesktopShortcutMissing: Boolean;
begin
  try
    Result := not FileExists(ExpandConstant('{userdesktop}\Chirp.lnk'));
  except
    Result := False;
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Link: String;
begin
  if CurStep <> ssPostInstall then Exit;
  try
    Link := ExpandConstant('{userdesktop}\Chirp.lnk');
    if not FileExists(Link) then RaiseException('Missing desktop shortcut: ' + Link);
    Log('Desktop shortcut verified: ' + Link);
  except
    Log('Desktop shortcut failed: ' + GetExceptionMessage);
    if not WizardSilent then
      MsgBox(FmtMessage(CustomMessage('DesktopShortcutFailed'), [ExpandConstant('{app}\Chirp.exe')]), mbInformation, MB_OK);
  end;
end;

function IconMatches(const Key, Directory, Icon: String): Boolean;
var
  Value: String;
begin
  Result := (Directory <> '') and RegQueryStringValue(HKCU, Key, '', Value) and
            (CompareText(Value, '"' + AddBackslash(Directory) + Icon + '",0') = 0);
end;

function CanSetFileIcon(const Extension, Icon: String): Boolean;
var
  Key: String;
begin
  Key := 'Software\Classes\' + Extension + '\DefaultIcon';
  if RegValueExists(HKCU, Key, '') then
    Result := IconMatches(Key, PreviousAppDir, Icon)
  else
    Result := not RegValueExists(HKCR, Extension + '\DefaultIcon', '');
end;

{ The default icon or protocol may have been reassigned since setup. }
procedure RemoveIcon(const Name, Icon: String);
var
  Key: String;
begin
  Key := 'Software\Classes\' + Name + '\DefaultIcon';
  if IconMatches(Key, ExpandConstant('{app}'), Icon) then begin
    RegDeleteValue(HKCU, Key, '');
    RegDeleteKeyIfEmpty(HKCU, Key);
    RegDeleteKeyIfEmpty(HKCU, 'Software\Classes\' + Name);
  end;
end;

procedure RemoveShellEntries;
var
  Key, Value: String;
begin
  RemoveIcon('.chirpkey', 'Assets\ChirpKey.ico');
  RemoveIcon('.chirplog', 'Assets\ChirpLog.ico');
  Key := 'Software\Classes\{#Scheme}';
  if RegQueryStringValue(HKCU, Key + '\shell\open\command', '', Value) and
     (CompareText(Value, ExpandConstant('"{app}\Chirp.exe" "----ms-protocol:%1"')) = 0) then begin
    RegDeleteValue(HKCU, Key + '\shell\open\command', '');
    RegDeleteKeyIfEmpty(HKCU, Key + '\shell\open\command');
    RegDeleteKeyIfEmpty(HKCU, Key + '\shell\open');
    RegDeleteKeyIfEmpty(HKCU, Key + '\shell');
    if RegQueryStringValue(HKCU, Key, 'URL Protocol', Value) and (Value = '') then
      RegDeleteValue(HKCU, Key, 'URL Protocol');
    if RegQueryStringValue(HKCU, Key, '', Value) and (Value = 'URL:Chirp') then
      RegDeleteValue(HKCU, Key, '');
  end;
  RemoveIcon('{#Scheme}', 'Chirp.exe');
  RegDeleteKeyIfEmpty(HKCU, Key);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  DataDir, CleanupArgs: String;
  ResultCode: Integer;
begin
  if CurUninstallStep = usPostUninstall then begin
    { Remove parent keys only after the uninstaller has removed RoomSecurityV1. }
    RegDeleteKeyIfEmpty(HKCU, 'Software\{#AppDataPublisher}\Windows');
    RegDeleteKeyIfEmpty(HKCU, 'Software\{#AppDataPublisher}');
    Exit;
  end;
  if CurUninstallStep <> usUninstall then Exit;
  CreateMutex('Local\cn.youzifeile.Chirp.Desktop.Uninstalling');
  DataDir := ExpandConstant('{#DataDirectory}');
  if UninstallSilent then CleanupArgs := '--uninstall-data'
  else CleanupArgs := '--uninstall-data-interactive';
  CleanupArgs := CleanupArgs + ' "' + DataDir + '"';
  repeat
    if not CheckForMutexes('{#RunningMutex}') then begin
      if Exec(ExpandConstant('{app}\Chirp.exe'), CleanupArgs,
              ExpandConstant('{app}'), SW_HIDE, ewWaitUntilTerminated, ResultCode) and
          (ResultCode = 0) and not DirExists(DataDir) then begin
        RemoveShellEntries;
        Exit;
      end else
        Log(Format('Windows Hello or local data cleanup failed (%d).', [ResultCode]));
    end;
    if UninstallSilent then Abort;
    if MsgBox(CustomMessage('CleanupFailed'), mbError, MB_RETRYCANCEL) <> IDRETRY then Abort;
  until False;
end;

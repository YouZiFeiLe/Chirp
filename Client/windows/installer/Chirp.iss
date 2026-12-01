#define AppVersion GetVersionNumbersString(ChirpSourceDir + "\Chirp.dll")
#define Scheme "cn.youzifeile.chirp.windows"
#define AppDataPublisher "cn.youzifeile.Chirp"
#define LocalSettingsKey "Software\Classes\Local Settings\Software\" + AppDataPublisher
#define DataDirectory "{localappdata}\" + AppDataPublisher + "\Windows"
#define RunningMutex "Local\cn.youzifeile.Chirp.Desktop.Running"

[Setup]
AppId={#Scheme}
AppName=Chirp
AppVersion={#AppVersion}
AppPublisher=Chirp
VersionInfoVersion={#AppVersion}
PrivilegesRequired=lowest
SetupArchitecture=x64
ArchitecturesAllowed=x64os
ArchitecturesInstallIn64BitMode=x64os
MinVersion=10.0.26100
DefaultDirName={localappdata}\Programs\Chirp
DefaultGroupName=Chirp
DisableDirPage=yes
DisableProgramGroupPage=yes
AppMutex={#RunningMutex}
RestartApplications=no
ChangesAssociations=yes
SetupIconFile=..\Chirp\Assets\AppIcon.ico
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
english.UninstallAppRunningError=%1 is running. Close its window, then click OK to continue.
chinesesimp.UninstallAppRunningError=%1 正在运行。请关闭 Chirp 窗口，再点“确定”继续卸载。

[CustomMessages]
english.CleanupFailed=Chirp could not finish removing its Windows Hello key and local data. Close Chirp and retry, or cancel the uninstall.
chinesesimp.CleanupFailed=未能完整清除 Chirp 的 Windows Hello 密钥和本机数据。请关闭 Chirp 后重试，或取消卸载。

[Files]
Source: "{#ChirpSourceDir}\*"; DestDir: "{app}"; Excludes: "*.pdb"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{userdesktop}\Chirp"; Filename: "{app}\Chirp.exe"; WorkingDir: "{app}"
Name: "{group}\Chirp"; Filename: "{app}\Chirp.exe"; WorkingDir: "{app}"
Name: "{group}\{cm:UninstallProgram,Chirp}"; Filename: "{uninstallexe}"; Flags: preventpinning

[Registry]
Root: HKCU; Subkey: "Software\Classes\{#Scheme}"; ValueType: string; ValueData: "URL:Chirp"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\{#Scheme}"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\{#Scheme}\DefaultIcon"; ValueType: string; ValueData: """{app}\Chirp.exe"",0"
Root: HKCU; Subkey: "Software\Classes\{#Scheme}\shell\open\command"; ValueType: string; ValueData: """{app}\Chirp.exe"" ""----ms-protocol:%1"""
Root: HKCU; Subkey: "{#LocalSettingsKey}"; Flags: dontcreatekey uninsdeletekeyifempty
Root: HKCU; Subkey: "{#LocalSettingsKey}\Windows"; Flags: dontcreatekey uninsdeletekey
Root: HKCU; Subkey: "Software\Microsoft\Windows\Shell\Associations\UrlAssociations\{#Scheme}"; Flags: dontcreatekey uninsdeletekeyifempty

[UninstallDelete]
Type: dirifempty; Name: "{localappdata}\{#AppDataPublisher}"

[Code]
function DataAttributes(Path: String): Cardinal;
  external 'GetFileAttributesW@kernel32.dll stdcall';

function RemoveChirpData(const Path: String): Boolean;
var
  Attributes, ErrorCode: Cardinal;
begin
  Attributes := DataAttributes(Path);
  if Attributes = $FFFFFFFF then begin
    ErrorCode := DLLGetLastError;
    Result := (ErrorCode = 2) or (ErrorCode = 3); { file or path not found }
  end else if (Attributes and $10) <> 0 then
    Result := DelTree(Path, True, True, True)
  else
    Result := DeleteFile(Path);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  DataDir, CleanupArgs: String;
  ResultCode: Integer;
begin
  if CurUninstallStep <> usUninstall then Exit;
  CreateMutex('Local\cn.youzifeile.Chirp.Desktop.Uninstalling');
  DataDir := ExpandConstant('{#DataDirectory}');
  if UninstallSilent then CleanupArgs := '--clear-windows-hello'
  else CleanupArgs := '--clear-windows-hello-interactive';
  CleanupArgs := CleanupArgs + ' "' + DataDir + '"';
  repeat
    if not CheckForMutexes('{#RunningMutex}') then begin
      if Exec(ExpandConstant('{app}\Chirp.exe'), CleanupArgs,
              ExpandConstant('{app}'), SW_HIDE, ewWaitUntilTerminated, ResultCode) and (ResultCode = 0) then begin
        if RemoveChirpData(DataDir) then Exit;
        Log('Could not remove the Chirp data directory.');
      end else
        Log(Format('Windows Hello cleanup failed (%d).', [ResultCode]));
    end;
    if UninstallSilent then Abort;
    if MsgBox(CustomMessage('CleanupFailed'), mbError, MB_RETRYCANCEL) <> IDRETRY then Abort;
  until False;
end;

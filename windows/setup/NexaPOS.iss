; Native installer: the app runtime is x64, but setup itself needs no .NET Framework.
; Build with ISCC /DAppVersion=... /DRuntimeDir=... /DOutputBase=... /O...
#ifndef AppVersion
  #error AppVersion must be supplied by the release workflow.
#endif
#ifndef RuntimeDir
  #error RuntimeDir must be supplied by the release workflow.
#endif
#ifndef OutputBase
  #error OutputBase must be supplied by the release workflow.
#endif
#define AppExeName "nexapos_mobile.exe"

[Setup]
AppId=NexaPOS
AppName=NexaPOS
AppVersion={#AppVersion}
AppPublisher=NexaPOS
DefaultDirName={autopf}\NexaPOS
DefaultGroupName=NexaPOS
DisableDirPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=6.1
OutputBaseFilename={#OutputBase}
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\nexapos.ico
Compression=lzma2
SolidCompression=yes
; Setup closes NexaPOS itself ([Code] below), not through Windows' Restart
; Manager: with the in-app update's /CLOSEAPPLICATIONS the Restart Manager gives
; up ("Abort") whenever a NexaPOS was opened again meanwhile. The filter matches
; no file, so it never takes part, even when /CLOSEAPPLICATIONS is passed.
CloseApplications=no
CloseApplicationsFilter=*.nexapos-not-checked
RestartApplications=no
WizardStyle=modern

[Files]
; Every file is first moved aside (MoveAsideForUpdate below), so a NexaPOS opened
; during the update can never stop Setup half way. The program comes first: from
; then on a NexaPOS started from the shortcut is the new one, which quits while
; the update runs (windows/runner/update_guard.h).
Source: "{#RuntimeDir}\{#AppExeName}"; DestDir: "{app}"; Flags: ignoreversion; BeforeInstall: MoveAsideForUpdate
Source: "{#RuntimeDir}\*"; Excludes: "\{#AppExeName}"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion; BeforeInstall: MoveAsideForUpdate
; The NexaPOS logo icon for the shortcuts and Apps & features. The Windows 7/8 edition keeps its proven 1.0.52 program
; file, whose own icon cannot change, so the shortcuts point at this file rather than at the program.
Source: "..\runner\resources\app_icon.ico"; DestDir: "{app}"; DestName: "nexapos.ico"; Flags: ignoreversion; BeforeInstall: MoveAsideForUpdate

[Icons]
; Administrative installs use the common desktop. Old C# installers created
; a per-user desktop shortcut, so upgrades first remove both possible legacy
; locations below and then create exactly one common-desktop shortcut.
Name: "{commondesktop}\NexaPOS"; Filename: "{app}\nexapos_mobile.exe"; WorkingDir: "{app}"; IconFilename: "{app}\nexapos.ico"
Name: "{commonprograms}\NexaPOS\NexaPOS"; Filename: "{app}\nexapos_mobile.exe"; WorkingDir: "{app}"; IconFilename: "{app}\nexapos.ico"

; LAN sync accepts only authenticated, AES-GCM encrypted traffic carrying the
; shop's shared server-issued key. Windows Firewall still blocks inbound UDP/TCP
; for a newly installed desktop app by default, which made cloud sync work while
; two tills on the same LAN could not see one another. Add one program-scoped
; inbound rule during the already-elevated install; program scoping covers both
; UDP discovery (47824) and the short-lived TCP listener without opening a
; machine-wide port.
;
; Delete first so upgrades stay idempotent and never accumulate duplicate rules.
[Run]
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""NexaPOS LAN Sync"""; Flags: runhidden waituntilterminated
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""NexaPOS LAN Sync"" dir=in action=allow program=""{app}\nexapos_mobile.exe"" enable=yes profile=any"; Flags: runhidden waituntilterminated
; Always start NexaPOS after setup completes, including silent in-app updates,
; and never as administrator. runasoriginaluser alone is not enough: the in-app
; update starts Setup already elevated, so its "original user" IS the
; administrator - on 2026-11-25 such a copy kept running beside a normal one and
; the two emptied the shared key file. Explorer hands the start to the user's own
; desktop, which runs without administrator rights.
; EndUpdate first: the update signal must be gone, or the new NexaPOS would quit.
Filename: "{win}\explorer.exe"; Parameters: """{app}\{#AppExeName}"""; Flags: nowait runasoriginaluser; BeforeInstall: EndUpdate

[UninstallRun]
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""NexaPOS LAN Sync"""; Flags: runhidden waituntilterminated

; Clean up the legacy setup copy and shortcut locations before recreating the
; current shortcuts. This prevents upgraded PCs from showing two NexaPOS icons.
[InstallDelete]
Type: files; Name: "{app}\NexaPOS-Setup.exe"
Type: files; Name: "{userdesktop}\NexaPOS.lnk"
Type: files; Name: "{commondesktop}\NexaPOS.lnk"
Type: files; Name: "{userprograms}\NexaPOS\NexaPOS.lnk"
Type: files; Name: "{commonprograms}\NexaPOS\NexaPOS.lnk"

[Registry]
Root: HKLM; Subkey: "Software\Microsoft\Windows\CurrentVersion\Uninstall\NexaPOS"; Flags: deletekey
Root: HKLM; Subkey: "Software\Classes\nexapos"; ValueType: string; ValueName: ""; ValueData: "URL:NexaPOS"; Flags: uninsdeletekey
Root: HKLM; Subkey: "Software\Classes\nexapos"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKLM; Subkey: "Software\Classes\nexapos\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\nexapos_mobile.exe"" ""%1"""

[Code]
// Updates must replace every file or none. On 2026-12-11 a till was opened
// again two seconds into a silent update; that copy locked the files Setup had
// not reached, Setup stopped half way and the till kept running the old screens
// while its program file already said the new version - so it never offered the
// update again. Now:
//  - Setup holds an update-in-progress signal while it copies; a NexaPOS
//    started meanwhile quits at once (windows/runner/update_guard.h),
//  - each old file is renamed out of the way before its new copy is written.
//    Windows allows that even for a running program and its DLLs, so a copy in
//    use can no longer block the new one. If a file cannot be renamed, any
//    NexaPOS still running is closed and Setup tries again,
//  - nothing is left running the old code against the new files, and the old
//    copies are deleted at the end (or by the next update if still in use).
const
  UpdateInProgressName = 'Local\com.nexapos.NexaPOS.update-in-progress';
  AsideSuffix = '.nexapos-old';

function CreateMutexW(Attributes: THandle; InitialOwner: BOOL; Name: String): THandle;
  external 'CreateMutexW@kernel32.dll stdcall';
function CloseHandle(Handle: THandle): BOOL;
  external 'CloseHandle@kernel32.dll stdcall';

var
  UpdateSignal: THandle;
  UpdateEnded: Boolean;
  MovedFrom, MovedTo: TStringList;

function InitializeSetup: Boolean;
begin
  MovedFrom := TStringList.Create;
  MovedTo := TStringList.Create;
  Result := True;
end;

// Runs taskkill for NexaPOS; returns its exit code: 0 = found and told to
// close (or ended), 128 = none running, anything else = could not be closed.
function TaskKillNexaPOS(const Options: String): Integer;
var
  Code: Integer;
begin
  if Exec(ExpandConstant('{sys}\taskkill.exe'), Options + ' /IM {#AppExeName}', '',
      SW_HIDE, ewWaitUntilTerminated, Code) then
    Result := Code
  else
    Result := -1;
end;

// Ends every running NexaPOS. True when one was running. Gracefully first
// (like clicking X, for a NexaPOS left open during a manual install), then by force.
function StopRunningNexaPOS(Gracefully: Boolean): Boolean;
var
  Code, Waited: Integer;
begin
  Result := False;
  if Gracefully then
  begin
    Waited := 0;
    Code := TaskKillNexaPOS('');
    while (Code <> 128) and (Waited < 5000) do
    begin
      Result := True;
      Sleep(250);
      Waited := Waited + 250;
      Code := TaskKillNexaPOS('');
    end;
  end;
  if TaskKillNexaPOS('/F /T') = 0 then
    Result := True;
  if Result then
  begin
    Log('Closed a NexaPOS that was running during the update.');
    Sleep(300);
  end;
end;

// Deletes old copies left by an earlier update (still in use at the time).
procedure DeleteOldCopies(const Dir: String);
var
  FindRec: TFindRec;
begin
  if FindFirst(Dir + '\*', FindRec) then
  try
    repeat
      if (FindRec.Name <> '.') and (FindRec.Name <> '..') then
      begin
        if (FindRec.Attributes and FILE_ATTRIBUTE_DIRECTORY) <> 0 then
          DeleteOldCopies(Dir + '\' + FindRec.Name)
        else if Pos(AsideSuffix, FindRec.Name) > 0 then
        begin
          if DeleteFile(Dir + '\' + FindRec.Name) then
            Log('Deleted an old copy: ' + Dir + '\' + FindRec.Name);
        end;
      end;
    until not FindNext(FindRec);
  finally
    FindClose(FindRec);
  end;
end;

procedure BeginUpdate;
begin
  UpdateSignal := CreateMutexW(0, False, UpdateInProgressName);
  if UpdateSignal = 0 then
    Log('Could not raise the update-in-progress signal.');
  StopRunningNexaPOS(True);
  DeleteOldCopies(ExpandConstant('{app}'));
end;

// BeforeInstall of every file: rename the installed copy out of the way.
procedure MoveAsideForUpdate;
var
  Target, Aside: String;
  Attempt, N: Integer;
begin
  try
    Target := ExpandConstant(CurrentFileName);
  except
    Exit; // not copying a file (e.g. a temporary extraction)
  end;
  if not FileExists(Target) then
    Exit;
  for Attempt := 1 to 40 do
  begin
    // A free name for the old copy: an earlier one may still be in use.
    Aside := Target + AsideSuffix;
    N := 0;
    while FileExists(Aside) and (N < 20) do
    begin
      if DeleteFile(Aside) then
        Break;
      N := N + 1;
      Aside := Target + AsideSuffix + IntToStr(N);
    end;
    if RenameFile(Target, Aside) then
    begin
      MovedFrom.Add(Target);
      MovedTo.Add(Aside);
      Exit;
    end;
    Log(Format('Could not move %s aside (attempt %d); closing NexaPOS.', [Target, Attempt]));
    StopRunningNexaPOS(False);
    Sleep(250);
  end;
  Log('Could not move ' + Target + ' aside; Setup will try to replace it in place.');
end;

// After the last file, before NexaPOS is opened again. Runs once.
procedure EndUpdate;
var
  I: Integer;
begin
  if UpdateEnded then
    Exit;
  UpdateEnded := True;
  // No copy may keep running the old code against the new files.
  StopRunningNexaPOS(False);
  for I := 0 to MovedTo.Count - 1 do
    if not DeleteFile(MovedTo[I]) then
      Log('Old copy still in use, the next update deletes it: ' + MovedTo[I]);
  MovedFrom.Clear;
  MovedTo.Clear;
  if UpdateSignal <> 0 then
  begin
    CloseHandle(UpdateSignal);
    UpdateSignal := 0;
  end;
  Log('Update files in place.');
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssInstall then
    BeginUpdate
  else if CurStep = ssPostInstall then
    EndUpdate;
end;

// Setup stopped before the end (error, cancelled): put back every old file
// whose new copy never arrived, so NexaPOS still opens; the next update
// replaces everything again.
procedure DeinitializeSetup;
var
  I: Integer;
begin
  if (MovedFrom = nil) or UpdateEnded then
    Exit;
  for I := 0 to MovedFrom.Count - 1 do
    if not FileExists(MovedFrom[I]) then
    begin
      if RenameFile(MovedTo[I], MovedFrom[I]) then
        Log('Put back ' + MovedFrom[I])
      else
        Log('Could not put back ' + MovedFrom[I]);
    end;
end;

unit internal;

interface
 uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, ShlObj,
  System.Variants, System.Win.Registry, FMX.Gestures, IdBaseComponent,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Dialogs, FMX.Ani, FMX.Layouts,
  FMX.StdCtrls, FMX.Controls.Presentation, FMX.ExtCtrls, FMX.ScrollBox,
  WinAPI.PsAPI, System.Math, System.StrUtils, FMX.Memo, WinAPI.Windows,
  System.IOUtils, System.SyncObjs,
  TlHelp32, System.Rtti, FMX.Graphics, FMX.Grid.Style, FMX.Grid, FMX.TabControl,
  FMX.Edit, zstd,
  FMX.Objects, FMX.Menus, Inifiles, ShellApi, FMX.ListBox, FMX.EditBox,
  FMX.SpinBox, FMX.Media,
  System.Threading, System.DateUtils, FMX.Memo.Types,
  ActiveX, ComObj;



implementation


function KillTask(exeFileName: PAnsiChar): Integer; stdcall;
const
  PROCESS_TERMINATE = $0001;
var
  ContinueLoop: BOOL;
  FSnapshotHandle: THandle;
  FProcessEntry32: TProcessEntry32;
begin
  Result := 0;
  FSnapshotHandle := CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  FProcessEntry32.dwSize := sizeof(FProcessEntry32);
  ContinueLoop := Process32First(FSnapshotHandle, FProcessEntry32);
  while Integer(ContinueLoop) <> 0 do
  begin
    if ((UpperCase(ExtractFileName(FProcessEntry32.szExeFile))
      = UpperCase(exeFileName)) or (UpperCase(FProcessEntry32.szExeFile)
      = UpperCase(exeFileName))) then
      Result := Integer(TerminateProcess(OpenProcess(PROCESS_TERMINATE, BOOL(0),
        FProcessEntry32.th32ProcessID), 0));
    ContinueLoop := Process32Next(FSnapshotHandle, FProcessEntry32);
  end;
  CloseHandle(FSnapshotHandle);
end;

function FileSize(const aFilename: string): Int64;
var
  AttributeData: TWin32FileAttributeData;
begin
  if GetFileAttributesEx(PChar(aFilename), GetFileExInfoStandard, @AttributeData)
  then
  begin
    Int64Rec(Result).Lo := AttributeData.nFileSizeLow;
    Int64Rec(Result).Hi := AttributeData.nFileSizeHigh;
  end
  else
    Result := -1;
end;


function GetSpecialFolder(const CSIDL: Integer): string;
var
  RecPath: PWideChar;
begin
  RecPath := StrAlloc(MAX_PATH);
  try
    FillChar(RecPath^, MAX_PATH, 0);
    if SHGetSpecialFolderPath(0, RecPath, CSIDL, False) then
      Result := RecPath
    else
      Result := '';
  finally
    StrDispose(RecPath);
  end;
end;

   //Input to Megabytes
function ConvertKB2TB(Float: Int64): string;
    function NumToStr(Float: Single; DeciCount: Integer): string;
  begin
    FormatSettings := TFormatSettings.Invariant;
    Result := Format('%.' +inttostr(DeciCount) + 'n', [Float]);
    Result := ReplaceStr(Result, ',', '');
  end;
const
  MV = 1024;
var
  s, MB, GB, TB: string;
begin
   FormatSettings := TFormatSettings.Invariant;
  MB := 'MB';
  GB := 'GB';
  TB := 'TB';
  if Float < Power(1000, 2) then
  begin
    s := NumToStr(Float / Power(MV, 1), 2);
    if Length(AnsiLeftStr(s, AnsiPos(FormatSettings.DecimalSeparator, s) - 1)) = 1 then
      Result := NumToStr(Float / Power(MV, 1), 2) + ' ' + MB;
    if Length(AnsiLeftStr(s, AnsiPos(FormatSettings.DecimalSeparator, s) - 1)) = 2 then
      Result := NumToStr(Float / Power(MV, 1), 1) + ' ' + MB;
    if Length(AnsiLeftStr(s, AnsiPos(FormatSettings.DecimalSeparator, s) - 1)) = 3 then
      Result := NumToStr(Float / Power(MV, 1), 0) + ' ' + MB;
  end
  else if Float < Power(1000, 3) then
  begin
    s := NumToStr(Float / Power(MV, 2), 2);
    if Length(AnsiLeftStr(s, AnsiPos(FormatSettings.DecimalSeparator, s) - 1)) = 1 then
      Result := NumToStr(Float / Power(MV, 2), 2) + ' ' + GB;
    if Length(AnsiLeftStr(s, AnsiPos(FormatSettings.DecimalSeparator, s) - 1)) = 2 then
      Result := NumToStr(Float / Power(MV, 2), 1) + ' ' + GB;
    if Length(AnsiLeftStr(s, AnsiPos(FormatSettings.DecimalSeparator, s) - 1)) = 3 then
      Result := NumToStr(Float / Power(MV, 2), 0) + ' ' + GB;
  end
  else if Float < Power(1000, 4) then
  begin
    s := NumToStr(Float / Power(MV, 3), 2);
    if Length(AnsiLeftStr(s, AnsiPos(FormatSettings.DecimalSeparator, s) - 1)) = 1 then
      Result := NumToStr(Float / Power(MV, 3), 2) + ' ' + TB;
    if Length(AnsiLeftStr(s, AnsiPos(FormatSettings.DecimalSeparator, s) - 1)) = 2 then
      Result := NumToStr(Float / Power(MV, 3), 1) + ' ' + TB;
    if Length(AnsiLeftStr(s, AnsiPos(FormatSettings.DecimalSeparator, s) - 1)) = 3 then
      Result := NumToStr(Float / Power(MV, 3), 0) + ' ' + TB;
  end;
end;

procedure CloseHandleEx(var Handle: THandle);
var
  lpdwFlags: DWORD;
begin
  if Handle = 0 then
    exit;
  if GetHandleInformation(Handle, lpdwFlags) then
    if lpdwFlags <> HANDLE_FLAG_PROTECT_FROM_CLOSE then
    begin
      CloseHandle(Handle);
      Handle := 0;
    end;
end;

   function Exec(Executable, CommandLine, WorkDir: string): Boolean;
var
  StartupInfo: TStartupInfo;
  ProcessInfo: TProcessInformation;
  dwExitCode: DWORD;
  LWorkDir: PChar;
begin
  Result := False;
  FillChar(StartupInfo, sizeof(StartupInfo), #0);
  StartupInfo.cb := sizeof(StartupInfo);
  StartupInfo.dwFlags := STARTF_USESTDHANDLES or STARTF_USESHOWWINDOW;
  StartupInfo.wShowWindow := SW_HIDE;
  StartupInfo.hStdInput := 0;
  StartupInfo.hStdOutput := 0;
  StartupInfo.hStdError := 0;
  if WorkDir <> '' then
    LWorkDir := Pointer(WorkDir)
  else
    LWorkDir := Pointer(GetCurrentDir);
  if CreateProcess(nil, PChar('"' + Executable + '" ' + CommandLine), nil, nil,
    False, 0, nil, LWorkDir, StartupInfo, ProcessInfo) then
  begin
    CloseHandleEx(ProcessInfo.hThread);
    WaitForSingleObject(ProcessInfo.hProcess, INFINITE);
    GetExitCodeProcess(ProcessInfo.hProcess, dwExitCode);
    CloseHandleEx(ProcessInfo.hProcess);
    Result := dwExitCode = 0;
  end
  else
    RaiseLastOSError;
end;

function GetCPUThreads(): uint32;
const
  WbemUser = '';
  WbemPassword = '';
  WbemComputer = 'localhost';
  wbemFlagForwardOnly = $00000020;
var
  FSWbemLocator: OLEVariant;
  FWMIService: OLEVariant;
  FWbemObjectSet: OLEVariant;
  FWbemObject: OLEVariant;
  oEnum: IEnumvariant;
  iValue: LongWord;
begin;
  try
    FSWbemLocator := CreateOleObject('WbemScripting.SWbemLocator');
    FWMIService := FSWbemLocator.ConnectServer(WbemComputer, 'root\CIMV2',
      WbemUser, WbemPassword);
    FWbemObjectSet := FWMIService.ExecQuery
      ('SELECT NumberOfLogicalProcessors FROM Win32_Processor', 'WQL' ,
      wbemFlagForwardOnly);
    oEnum := IUnknown(FWbemObjectSet._NewEnum) as IEnumvariant;
    while oEnum.Next(1, FWbemObject, iValue) = 0 do
    begin
      result := uint32(FWbemObject.NumberOfLogicalProcessors);
      FWbemObject := Unassigned;
    end;
  except
  end;
end;

function GetCPUCores(): uint32;
const
  WbemUser = '';
  WbemPassword = '';
  WbemComputer = 'localhost';
  wbemFlagForwardOnly = $00000020;
var
  FSWbemLocator: OLEVariant;
  FWMIService: OLEVariant;
  FWbemObjectSet: OLEVariant;
  FWbemObject: OLEVariant;
  oEnum: IEnumvariant;
  iValue: LongWord;
begin;
  try
    FSWbemLocator := CreateOleObject('WbemScripting.SWbemLocator');
    FWMIService := FSWbemLocator.ConnectServer(WbemComputer, 'root\CIMV2',
      WbemUser, WbemPassword);
    FWbemObjectSet := FWMIService.ExecQuery
      ('SELECT NumberOfCores FROM Win32_Processor', 'WQL' ,
      wbemFlagForwardOnly);
    oEnum := IUnknown(FWbemObjectSet._NewEnum) as IEnumvariant;
    while oEnum.Next(1, FWbemObject, iValue) = 0 do
    begin
      result := uint32(FWbemObject.NumberOfCores);
      FWbemObject := Unassigned;
    end;
  except
  end;
end;

 function IsExeRunning(exeFileName: PAnsiChar): Boolean; stdcall;
var
  ContinueLoop: BOOL;
  FSnapshotHandle: THandle;
  FProcessEntry32: TProcessEntry32;
begin
  FSnapshotHandle := CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  FProcessEntry32.dwSize := sizeof(FProcessEntry32);
  ContinueLoop := Process32First(FSnapshotHandle, FProcessEntry32);
  Result := false;
  while Integer(ContinueLoop) <> 0 do
  begin
    if ((UpperCase(ExtractFileName(FProcessEntry32.szExeFile))
      = UpperCase(exeFileName)) or (UpperCase(FProcessEntry32.szExeFile)
      = UpperCase(exeFileName))) then
      Result := True;
    ContinueLoop := Process32Next(FSnapshotHandle, FProcessEntry32);
  end;
  CloseHandle(FSnapshotHandle);
end;

function ExtractFilenameOnlyWithoutExt(AFileName: String): String;
 begin
      Result := ChangeFileExt(ExtractFileName(AFileName), '');
 end;

function IsMP3(Data: TBytes): Boolean;
const
  MP3Signature: array[0..2] of Byte = ($49, $44, $33); // "ID3" in ASCII
var
  I: Integer;
begin
  Result := False;

  if Length(Data) >= Length(MP3Signature) then
  begin
    for I := 0 to Length(MP3Signature) - 1 do
    begin
      if Data[I] <> MP3Signature[I] then
        Exit;
    end;
    Result := True;
  end;
end;


function IsBrunsli(Data: TBytes): Boolean;
const
  brunsliSignature: array[0..3] of Byte = ($0A, $04, $42,$D2); // JPG signature
var
  I: Integer;
begin
  Result := False;
  if Length(Data) >= Length(brunsliSignature) then
  begin
    for I := 0 to Length(brunsliSignature) - 1 do
    begin
      if Data[I] <> brunsliSignature[I] then
        Exit;
    end;
    Result := True;
  end;
end;

function IsLepton(Data: TBytes): Boolean;
const
  LeptonSignature: array[0..3] of Byte = ($CF, $84, $01, $58); // Lepton signature  CF 84 01 58
var
  I: Integer;
begin
  Result := False;
  if Length(Data) >= Length(LeptonSignature) then
  begin
    for I := 0 to Length(LeptonSignature) - 1 do
    begin
      if Data[I] <> LeptonSignature[I] then
        Exit;
    end;
    Result := True;
  end;
end;



function IsWAV(Data: TBytes): Boolean;
const
  WAVSignature: array[0..2] of Byte = ($52, $49, $46); // WAV signature
var
  I: Integer;
begin
  Result := False;
  if Length(Data) >= Length(WAVSignature) then
  begin
    for I := 0 to Length(WAVSignature) - 1 do
    begin
      if Data[I] <> WAVSignature[I] then
        Exit;
    end;
    Result := True;
  end;
end;
function IsWavpack(Data: TBytes): Boolean;
const
  WAVpackSignature: array[0..2] of Byte = ($77, $76, $70); // WAVpack signature
var
  I: Integer;
begin
  Result := False;
  if Length(Data) >= Length(WAVpackSignature) then
  begin
    for I := 0 to Length(WAVpackSignature) - 1 do
    begin
      if Data[I] <> WAVpackSignature[I] then
        Exit;
    end;
    Result := True;
  end;
end;

function IsJPG(Data: TBytes): Boolean;
const
  JPGSignature: array[0..2] of Byte = ($FF, $D8, $FF); // JPG signature
var
  I: Integer;
begin
  Result := False;
  if Length(Data) >= Length(JPGSignature) then
  begin
    for I := 0 to Length(JPGSignature) - 1 do
    begin
      if Data[I] <> JPGSignature[I] then
        Exit;
    end;
    Result := True;
  end;
end;
function Ismpz(Data: TBytes): Boolean;
const
  JPGSignature: array[0..2] of Byte = ($05, $04 , $05); // JPG signature
var
  I: Integer;
begin
  Result := False;
  if Length(Data) >= Length(JPGSignature) then
  begin
    for I := 0 to Length(JPGSignature) - 1 do
    begin
      if Data[I] <> JPGSignature[I] then
        Exit;
    end;
    Result := True;
  end;
end;


function Ispmp(Data: TBytes): Boolean;
const
  pmpSignature: array[0..2] of Byte = ($4D, $53, $0A); //
var
  I: Integer;
begin
  Result := False;

  if Length(Data) >= Length(pmpSignature) then
  begin
    for I := 0 to Length(pmpSignature) - 1 do
    begin
      if Data[I] <> pmpSignature[I] then
        Exit;
    end;
    Result := True;
  end;
end;

function LoadFileToBytes(const FileName: string): TBytes;
var
  FileStream: TFileStream;
begin
  Result := nil;
  try
    FileStream := TFileStream.Create(FileName, fmOpenRead);
    try
      SetLength(Result, FileStream.Size);
      FileStream.ReadBuffer(Result[0], FileStream.Size);
    finally
      FileStream.Free;
    end;
  except
  end;
end;



function SaveDataToFile(const Data: TBytes; const FileName: string): Boolean;
var
  FileStream: TFileStream;
begin
  Result := False;

  // Create a file stream to write the compressed data to a file
  FileStream := TFileStream.Create(FileName, fmCreate);
  try
    // Write the compressed data to the file stream
    FileStream.WriteBuffer(Data[0], Length(Data));
    Result := True; // Set the result to indicate success
  finally
    FileStream.Free;
  end;
end;




end.

unit Media;

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes,
  System.Variants, System.Rtti, System.Math, System.IOUtils, System.SyncObjs,
  Winapi.Windows, Winapi.ShellAPI,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.Layouts,
  FMX.StdCtrls, FMX.Controls.Presentation, FMX.ExtCtrls, FMX.ScrollBox,
  FMX.Grid.Style, FMX.Grid, FMX.Edit, FMX.EditBox, FMX.SpinBox, FMX.Objects;

type
  TJob = record
    Row: Integer;
    Path: string;
  end;

  TForm1 = class(TForm)
    Button1: TButton;
    Button2: TButton;
    StyleBook1: TStyleBook;
    StringGrid1: TStringGrid;
    StringColumn1: TStringColumn;
    StringColumn2: TStringColumn;
    StringColumn3: TStringColumn;
    StringColumn4: TStringColumn;
    StringColumn5: TStringColumn;
    StringColumn6: TStringColumn;
    OpenDialog1: TOpenDialog;
    Button4: TButton;
    SpinBox1: TSpinBox;
    Label1: TLabel;
    Edit1: TEdit;
    Label4: TLabel;
    SearchEditButton1: TSearchEditButton;
    Button5: TButton;
    Label5: TLabel;
    Button3: TButton;
    paypal: TImageViewer;
    Text1: TText;
    Label7: TLabel;
    Label22: TLabel;
    Button11: TButton;
    Button10: TButton;
    ImageViewer1: TImageViewer;
    Label45: TLabel;
    Label6: TLabel;
    Label8: TLabel;
    Label9: TLabel;
    Label10: TLabel;
    procedure Button1Click(Sender: TObject);
    procedure Button2Click(Sender: TObject);
    procedure Button3Click(Sender: TObject);
    procedure Button4Click(Sender: TObject);
    procedure Button5Click(Sender: TObject);
    procedure Button10Click(Sender: TObject);
    procedure Button11Click(Sender: TObject);
    procedure paypalClick(Sender: TObject);
    procedure SearchEditButton1Click(Sender: TObject);
    procedure FormCreate(Sender: TObject);
    procedure FormCloseQuery(Sender: TObject; var CanClose: Boolean);
  private
    FJobs: array of TJob;
    FNext: Integer;
    FActive: Integer;
    FClosing: Boolean;
    FOutDir: string;
    procedure SetButtons(Value: Boolean);
    procedure WorkerDone(Sender: TObject);
  public
    function NextJob(out Job: TJob): Boolean;
  end;

var
  Form1: TForm1;

implementation

{$R *.fmx}

uses
  Codecs;

const
  COL_NUM = 0;
  COL_NAME = 1;
  COL_SIZE = 2;
  COL_STATUS = 3;
  COL_TYPE = 4;
  COL_PATH = 5;

type
  TWorker = class(TThread)
  private
    FJob: TJob;
    FStatus: string;
    procedure ShowStatus;
    procedure Report(const Status: string);
  protected
    procedure Execute; override;
  end;

var
  SaveLock: TCriticalSection;

function SizeText(const FileName: string): string;
var
  F: TFileStream;
begin
  F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
  try
    if F.Size < 1024 * 1024 then
      Result := Format('%.1f KB', [F.Size / 1024])
    else
      Result := Format('%.2f MB', [F.Size / (1024 * 1024)]);
  finally
    F.Free;
  end;
end;

procedure OpenUrl(const Url: string);
begin
  ShellExecute(0, 'open', PChar(Url), nil, nil, SW_SHOWNORMAL);
end;

procedure SaveOutput(const Base, Ext: string; const Data: TBytes);
var
  FileName: string;
  N: Integer;
begin
  SaveLock.Enter;
  try
    FileName := Base + Ext;
    N := 1;
    while FileExists(FileName) do
    begin
      FileName := Format('%s (%d)%s', [Base, N, Ext]);
      Inc(N);
    end;
    try
      TFile.WriteAllBytes(FileName, Data);
    except
      System.SysUtils.DeleteFile(FileName);
      raise;
    end;
  finally
    SaveLock.Leave;
  end;
end;

procedure ProcessFile(const FileName, OutDir: string);
var
  Kind: TMediaType;
  Data: TBytes;
begin
  Kind := DetectMedia(FileName);
  if Kind = mtUnknown then
    raise EMediaError.Create('Invalid file');
  Data := ConvertMedia(Kind, TFile.ReadAllBytes(FileName));
  SaveOutput(OutDir + ChangeFileExt(ExtractFileName(FileName), ''),
    OutputExt[Kind], Data);
end;

{ TWorker }

procedure TWorker.ShowStatus;
begin
  Form1.StringGrid1.Cells[COL_STATUS, FJob.Row] := FStatus;
end;

procedure TWorker.Report(const Status: string);
begin
  FStatus := Status;
  Synchronize(ShowStatus);
end;

procedure TWorker.Execute;
begin
  while Form1.NextJob(FJob) do
  begin
    Report('Working');
    try
      ProcessFile(FJob.Path, Form1.FOutDir);
      Report('Done');
    except
      on E: Exception do
        Report('Error: ' + E.Message);
    end;
  end;
end;

{ TForm1 }

procedure TForm1.FormCreate(Sender: TObject);
begin
  SpinBox1.Min := 1;
  SpinBox1.Max := TThread.ProcessorCount;
  SpinBox1.Value := TThread.ProcessorCount;
 // Edit1.Text := TPath.Combine(TPath.GetDocumentsPath, 'Fox Engine');
end;

function TForm1.NextJob(out Job: TJob): Boolean;
var
  I: Integer;
begin
  I := TInterlocked.Increment(FNext) - 1;
  Result := not FClosing and (I < Length(FJobs));
  if Result then
    Job := FJobs[I];
end;

procedure TForm1.SetButtons(Value: Boolean);
begin
  Button1.Enabled := Value;
  Button2.Enabled := Value;
  Button3.Enabled := Value;
  Button4.Enabled := Value;
  SearchEditButton1.Enabled := Value;
end;

procedure TForm1.WorkerDone(Sender: TObject);
begin
  Dec(FActive);
  if FActive > 0 then
    Exit;
  SetButtons(True);
  if FClosing then
    Close;
end;

procedure TForm1.Button1Click(Sender: TObject);
var
  FileName, Skipped: string;
  Kind: TMediaType;
  Row: Integer;
begin
  if not OpenDialog1.Execute then
    Exit;
  Skipped := '';
  for FileName in OpenDialog1.Files do
  begin
    Kind := DetectMedia(FileName);
    if Kind = mtUnknown then
    begin
      Skipped := Skipped + sLineBreak + ExtractFileName(FileName);
      Continue;
    end;
    Row := StringGrid1.RowCount;
    StringGrid1.RowCount := Row + 1;
    StringGrid1.Cells[COL_NUM, Row] := IntToStr(Row + 1);
    StringGrid1.Cells[COL_NAME, Row] := ExtractFileName(FileName);
    StringGrid1.Cells[COL_SIZE, Row] := SizeText(FileName);
    StringGrid1.Cells[COL_STATUS, Row] := 'Pending';
    StringGrid1.Cells[COL_TYPE, Row] := MediaName[Kind];
    StringGrid1.Cells[COL_PATH, Row] := ExtractFilePath(FileName);
  end;
  if Skipped <> '' then
    ShowMessage('Skipped, not valid files:' + Skipped);
end;

procedure TForm1.Button2Click(Sender: TObject);
var
  X, Y: Integer;
begin
  if (StringGrid1.Selected < 0) or (StringGrid1.Selected >= StringGrid1.RowCount) then
    Exit;
  StringGrid1.BeginUpdate;
  try
    for Y := StringGrid1.Selected to StringGrid1.RowCount - 2 do
      for X := COL_NAME to COL_PATH do
        StringGrid1.Cells[X, Y] := StringGrid1.Cells[X, Y + 1];
    StringGrid1.RowCount := StringGrid1.RowCount - 1;
  finally
    StringGrid1.EndUpdate;
  end;
end;

procedure TForm1.Button3Click(Sender: TObject);
var
  I: Integer;
begin
  for I := 0 to StringGrid1.RowCount - 1 do
    StringGrid1.Cells[COL_STATUS, I] := 'Pending';
end;

procedure TForm1.Button4Click(Sender: TObject);
var
  I, N: Integer;
  Worker: TWorker;
begin
  SetLength(FJobs, StringGrid1.RowCount);
  N := 0;
  for I := 0 to StringGrid1.RowCount - 1 do
    if StringGrid1.Cells[COL_STATUS, I] = 'Pending' then
    begin
      FJobs[N].Row := I;
      FJobs[N].Path := StringGrid1.Cells[COL_PATH, I] + StringGrid1.Cells[COL_NAME, I];
      Inc(N);
    end;
  SetLength(FJobs, N);
  if N = 0 then
    Exit;

  FOutDir := IncludeTrailingPathDelimiter(Edit1.Text);
  ForceDirectories(FOutDir);
  FNext := 0;
  FActive := Min(N, Round(SpinBox1.Value));
  SetButtons(False);
  for I := 1 to FActive do
  begin
    Worker := TWorker.Create(True);
    Worker.FreeOnTerminate := True;
    Worker.OnTerminate := WorkerDone;
    Worker.Start;
  end;
end;

procedure TForm1.Button5Click(Sender: TObject);
begin
  Close;
end;

procedure TForm1.FormCloseQuery(Sender: TObject; var CanClose: Boolean);
begin
  CanClose := FActive = 0;
  if not CanClose then
  begin
    FClosing := True;
    Caption := 'Finishing current files...';
  end;
end;

procedure TForm1.SearchEditButton1Click(Sender: TObject);
var
  Dir: string;
begin
  if SelectDirectory('', '', Dir) then
    Edit1.Text := Dir;
end;

procedure TForm1.Button10Click(Sender: TObject);
begin
  OpenUrl('https://www.patreon.com/foxsuite');
end;

procedure TForm1.Button11Click(Sender: TObject);
begin
  OpenUrl('https://www.youtube.com/@jimmertzos3967');
end;

procedure TForm1.paypalClick(Sender: TObject);
begin
  OpenUrl('https://www.paypal.me/jimimertzos/25');
end;

initialization

SaveLock := TCriticalSection.Create;

finalization

SaveLock.Free;

end.

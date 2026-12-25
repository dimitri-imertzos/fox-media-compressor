unit Media;

interface
 uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, ShlObj,
  System.Variants, System.Win.Registry, FMX.Gestures, IdBaseComponent,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Dialogs, FMX.Ani, FMX.Layouts,
  FMX.StdCtrls, FMX.Controls.Presentation, FMX.ExtCtrls, FMX.ScrollBox,
  WinAPI.PsAPI, System.Math, System.StrUtils, FMX.Memo, WinAPI.Windows,
  System.IOUtils, System.SyncObjs,
  TlHelp32, System.Rtti, FMX.Graphics, FMX.Grid.Style, FMX.Grid, FMX.TabControl,
  FMX.Edit,   FMX.Objects, FMX.ListBox, FMX.EditBox, FMX.SpinBox,
   FMX.Menus, Inifiles, ShellApi,   FMX.Media,
  System.Threading, System.DateUtils, FMX.Memo.Types,
  ActiveX, ComObj;



type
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
    OpenDialog1: TOpenDialog;
    Button4: TButton;
    SpinBox1: TSpinBox;
    Label1: TLabel;
    Label2: TLabel;
    Label3: TLabel;
    ComboBox1: TComboBox;
    ComboBox2: TComboBox;
    SaveDialog1: TSaveDialog;
    Edit1: TEdit;
    Label4: TLabel;
    ListBoxItem1: TListBoxItem;
    ListBoxItem2: TListBoxItem;
    ListBoxItem3: TListBoxItem;
    ListBoxItem5: TListBoxItem;
    ListBoxItem6: TListBoxItem;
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
    Label9: TLabel;
    Label10: TLabel;
    procedure Button1Click(Sender: TObject);
    procedure Button4Click(Sender: TObject);
    procedure FormCreate(Sender: TObject);
    procedure SearchEditButton1Click(Sender: TObject);
    procedure Button2Click(Sender: TObject);
    procedure Button5Click(Sender: TObject);
    procedure Button10Click(Sender: TObject);
    procedure Button11Click(Sender: TObject);
    procedure paypalClick(Sender: TObject);
    procedure Button3Click(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);

  private
    { Private declarations }
  public
    { Public declarations }
  end;

var
  Form1: TForm1;



implementation

{$R *.fmx}

 uses
 functions,Threading;


var
  Sync: TCriticalSection;
  Task: TTask; // declaration


function encode(Index: Integer): string;
var
container,cmdline: string;
begin
      if (Form1.Combobox1.itemindex = 0) and (Form1.Combobox2.itemindex = 0) then
      begin
           container:='.brn';
           cmdline  :=' c ';
      end;
       if (Form1.Combobox1.itemindex = 1) and (Form1.Combobox2.itemindex = 0) then
      begin
           container:='.jpg';
           cmdline  :=' d ';
      end;
       if (Form1.Combobox1.itemindex = 0) and (Form1.Combobox2.itemindex = 1) then
      begin
           container:='.mpz';
           cmdline  :=' c ';
      end;
       if (Form1.Combobox1.itemindex = 1) and (Form1.Combobox2.itemindex = 1) then
      begin
           container:='.mp3';
           cmdline  :=' d  ';
      end;
        if (Form1.Combobox1.itemindex = 0) and (Form1.Combobox2.itemindex = 2) then
      begin
           container:='.wv';
           cmdline  :=' -hh -x3  ';
      end;
       if (Form1.Combobox1.itemindex = 1) and (Form1.Combobox2.itemindex = 2) then
      begin
           container:='.wav';
           cmdline  :=' ';
      end;

        result := cmdline + '"' + Form1.StringGrid1.Cells
                                  [4, index] + Form1.StringGrid1.Cells[1, index] + '" ' +  ' "'
                                 + Form1.Edit1.text + ExtractFilenameOnlyWithoutExt
                             (Form1.StringGrid1.Cells[1, index])+container+'"';

 end;

procedure transcode(method: string;Index: Integer);
var
  encoder: string;
begin

  Sync.Acquire;
  try
    encoder:= encode(index);
  finally
    Sync.Release;
  end;
 // RunProcess(prog, index, args);
   Exec (method,encoder,'.\');

end;

 procedure TForm1.Button4Click(Sender: TObject);
var
k: boolean;
l: Integer;
method:string;
begin

      Sync.Acquire;
  try

     if (Form1.Combobox1.itemindex = 0) and (Form1.Combobox2.itemindex = 0) then
      begin
        for l := 0 to StringGrid1.RowCount - 1 do
          begin
           k:=isjpg(LoadFileToBytes(StringGrid1.Cells[4, l]+StringGrid1.Cells[1, l]));
           if k= false then StringGrid1.Cells[3, l] := 'Invalid';
           method:='fox_brunsli.exe';
          end;
      end;
       if (Form1.Combobox1.itemindex = 1) and (Form1.Combobox2.itemindex = 0) then
      begin
           for l := 0 to StringGrid1.RowCount - 1 do
          begin
           k:=isbrunsli(LoadFileToBytes(StringGrid1.Cells[4, l]+StringGrid1.Cells[1, l]));
           if k= false then StringGrid1.Cells[3, l] := 'Invalid';
           method:='fox_brunsli.exe';
          end;
      end;
            if (Form1.Combobox1.itemindex = 0) and (Form1.Combobox2.itemindex = 1) then
      begin
                 for l := 0 to StringGrid1.RowCount - 1 do
          begin
           k:=ismp3(LoadFileToBytes(StringGrid1.Cells[4, l]+StringGrid1.Cells[1, l]));
           if k= false then StringGrid1.Cells[3, l] := 'Invalid';
           method:='fox_mpz.exe';
          end;
      end;
       if (Form1.Combobox1.itemindex = 1) and (Form1.Combobox2.itemindex = 1) then
      begin
            for l := 0 to StringGrid1.RowCount - 1 do
          begin
           k:=ismpz(LoadFileToBytes(StringGrid1.Cells[4, l]+StringGrid1.Cells[1, l]));
           if k= false then StringGrid1.Cells[3, l] := 'Invalid';
           method:='fox_mpz.exe';
          end;
      end;
        if (Form1.Combobox1.itemindex = 0) and (Form1.Combobox2.itemindex = 2) then
      begin
                  for l := 0 to StringGrid1.RowCount - 1 do
          begin
           k:=iswav(LoadFileToBytes(StringGrid1.Cells[4, l]+StringGrid1.Cells[1, l]));
           if k= false then StringGrid1.Cells[3, l] := 'Invalid';
           method:='fox_wavpack.exe';
          end;

      end;
       if (Form1.Combobox1.itemindex = 1) and (Form1.Combobox2.itemindex = 2) then
      begin
          for l := 0 to StringGrid1.RowCount - 1 do
          begin
           k:=iswavpack(LoadFileToBytes(StringGrid1.Cells[4, l]+StringGrid1.Cells[1, l]));
           if k= false then StringGrid1.Cells[3, l] := 'Invalid';
           method:='fox_wv.exe';
          end;
      end;

  finally
    Sync.Release;
  end;

  Button1.Enabled := false;
  Button2.Enabled := false;
  Button3.Enabled := false;
  Button4.Enabled := false;
  Combobox1.Enabled := false;
  Combobox2.Enabled := false;
  Task.Perform(
    procedure
    var
      i, J: Integer;
      Tasks: array of TTask;
    begin

      if round(Form1.SpinBox1.Value) > Form1.StringGrid1.RowCount then
        Form1.SpinBox1.Value := Form1.StringGrid1.RowCount;
      SetLength(Tasks, round(Form1.SpinBox1.Value)); // number of instances
      for i := Low(Tasks) to High(Tasks) do
      begin
        Tasks[i] := TTask.Create;
        Tasks[i].Perform(
          procedure(X: IntPtr)
          begin

                 if Form1.StringGrid1.Cells[3, X] = 'Pending' then
              begin
                   transcode(method,X);
                   Form1.StringGrid1.Cells[3, X] := 'Done';

               end;
          end);
      end;
      for i := 0 to StringGrid1.RowCount - 1 do
      begin
        J := WaitForAny(Tasks);  // wait for any thread that is finished
        Tasks[J].Update(i);      // Update the value to pass to transcode function
        Tasks[J].Start;          // start thread
      end;
      WaitForAll(Tasks);
      for i := Low(Tasks) to High(Tasks) do Tasks[i].free;
        Form1.BeginUpdate;
        Button1.Enabled := true;
        Button2.Enabled := true;
        Button3.Enabled := true;
        Button4.Enabled := true;
        Combobox1.Enabled := true;
        Combobox2.Enabled := true;
        Form1.EndUpdate;
    end);
  Task.Start;
end;


 procedure TForm1.Button2Click(Sender: TObject);
var
  i, X, y: Integer;
begin
  StringGrid1.BeginUpdate;
  if StringGrid1.RowCount > 0 then
  begin
    if StringGrid1.Selected <> StringGrid1.RowCount - 1 then
    begin
      y := 0;
      repeat
        for X := 0 to (StringGrid1.ColumnCount - 1) do
          StringGrid1.Cells[X, StringGrid1.Selected + y] :=
            StringGrid1.Cells[X, StringGrid1.Selected + (y + 1)];
        y := y + 1;
      until StringGrid1.Selected + y = StringGrid1.RowCount - 1;
    end;
    for X := 0 to (StringGrid1.ColumnCount - 1) do
    begin
      StringGrid1.Cells[X, StringGrid1.RowCount - 1] := '';
    end;
    StringGrid1.RowCount := StringGrid1.RowCount - 1;
    if StringGrid1.Selected <> 0 then
      StringGrid1.Selected := StringGrid1.Selected - 1;
  end;

  for i := 0 to StringGrid1.RowCount - 1 do
    StringGrid1.Cells[0, i] := IntToStr(i + 1);
  StringGrid1.EndUpdate;
end;


procedure TForm1.Button3Click(Sender: TObject);
Var
  i: Integer;
begin

  for i := 0 to StringGrid1.RowCount - 1 do
  begin
    StringGrid1.Cells[3, i] := 'Pending';
  end;
end;

procedure TForm1.Button5Click(Sender: TObject);
begin
         if IsExeRunning('fox_packmp3.exe') = True then  KillTask('fox_packmp3.exe');
         if IsExeRunning('fox_wavpack.exe') = True then  KillTask('fox_wavpack.exe');
         if IsExeRunning('fox_wv.exe') = True then  KillTask('fox_wv.exe');
         if IsExeRunning('fox_lepton.exe') = True then  KillTask('fox_lepton.exe');
         if IsExeRunning('fox_brunsli.exe') = True then  KillTask('fox_brunsli.exe');
        application.Terminate;
end;

procedure TForm1.Button10Click(Sender: TObject);
var
  URL: string;
begin
  URL := 'https://www.patreon.com/foxsuite';
  URL := StringReplace(URL, '"', '%22', [rfReplaceAll]);
  ShellExecute(0, 'open', PChar(URL), nil, nil, SW_SHOWNORMAL);

end;

procedure TForm1.Button11Click(Sender: TObject);
var
  URL: string;
begin
  URL := 'https://www.youtube.com/@jimmertzos3967';
  URL := StringReplace(URL, '"', '%22', [rfReplaceAll]);
  ShellExecute(0, 'open', PChar(URL), nil, nil, SW_SHOWNORMAL);
end;

procedure TForm1.Button1Click(Sender: TObject);
var
  L: Integer;
begin
  if (OpenDialog1.Execute()) then
  begin
    for L := 0 to OpenDialog1.Files.Count - 1 do
    begin
       StringGrid1.RowCount := StringGrid1.RowCount + 1;
       StringGrid1.Selected := StringGrid1.RowCount - 1;
         StringGrid1.Cells[0, StringGrid1.Selected] :=
         inttostr(StringGrid1.RowCount);
         StringGrid1.Cells[1, StringGrid1.Selected] :=
         ExtractFileName(OpenDialog1.Files.Strings[L]);
         StringGrid1.Cells[2, StringGrid1.Selected] :=
         ConvertKB2TB(FileSize(OpenDialog1.Files.Strings[L]) div 1024);
         StringGrid1.Cells[3, StringGrid1.Selected] := 'Pending';
         StringGrid1.Cells[4, StringGrid1.Selected] :=
         ExtractFilePath(OpenDialog1.Files.Strings[L]);
    end;
  end;
end;



procedure TForm1.FormClose(Sender: TObject; var Action: TCloseAction);
begin
         if IsExeRunning('fox_packmp3.exe') = True then  KillTask('fox_packmp3.exe');
         if IsExeRunning('fox_wavpack.exe') = True then  KillTask('fox_wavpack.exe');
         if IsExeRunning('fox_wv.exe') = True then  KillTask('fox_wv.exe');
         if IsExeRunning('fox_lepton.exe') = True then  KillTask('fox_lepton.exe');
         if IsExeRunning('fox_brunsli.exe') = True then  KillTask('fox_brunsli.exe');
         if IsExeRunning('mpz.exe') = True then  KillTask('mpz.exe');
         application.Terminate;
end;

procedure TForm1.FormCreate(Sender: TObject);
begin
      SpinBox1.Min := 1;
      SpinBox1.Max := GetCPUThreads;
      SpinBox1.value := GetCPUThreads;



      Edit1.text := (GetSpecialFolder(CSIDL_MYDocuments));
      Edit1.text := (Edit1.text + '\Fox Engine\');
      if not TDirectory.Exists(Edit1.text) then
      TDirectory.CreateDirectory(Edit1.text);
end;

procedure TForm1.paypalClick(Sender: TObject);
var
  URL: string;
begin
  URL := 'https://www.paypal.me/jimimertzos/25';
  URL := StringReplace(URL, '"', '%22', [rfReplaceAll]);
  ShellExecute(0, 'open', PChar(URL), nil, nil, SW_SHOWNORMAL);
end;

procedure TForm1.SearchEditButton1Click(Sender: TObject);
var
  Dir: string;
begin
  begin
    SaveDialog1.Filename := '';
    if SelectDirectory('', '', Dir) then
      Edit1.text := Dir;
  end;
end;

initialization

Sync := TCriticalSection.Create;
Task := TTask.Create;

finalization

Sync.free;

end.

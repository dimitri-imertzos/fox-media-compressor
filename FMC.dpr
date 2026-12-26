program FMC;

uses
  System.StartUpCopy,
  FMX.Forms,
  Media in 'Media.pas' {Form1},
  Codecs in 'Utils\Codecs.pas';

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(TForm1, Form1);
  Application.Run;
end.

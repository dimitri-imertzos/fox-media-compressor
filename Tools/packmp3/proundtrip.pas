program proundtrip;
{ Full native round trip: mp3 -> pmp -> mp3, using only the public API. }
{$MODE DELPHI}
uses SysUtils, Classes, PackMp3Buf, PackMp3Coders, PackMp3Engine;
var
  FS: TFileStream; raw: TBytes;
  pmp, mp3: PByte; pmpN, mp3N: Cardinal;
  i: Integer; ok: Boolean;
begin
  FS := TFileStream.Create(ParamStr(1), fmOpenRead);
  SetLength(raw, FS.Size); if FS.Size>0 then FS.ReadBuffer(raw[0], FS.Size); FS.Free;

  if not CompressWithPackmp3(@raw[0], Length(raw), pmp, pmpN) then
  begin WriteLn('COMPRESS FAILED: ', LastPackmp3Error); Halt(2); end;

  if ParamCount >= 2 then begin
    FS := TFileStream.Create(ParamStr(2), fmCreate); FS.WriteBuffer(pmp^, pmpN); FS.Free;
  end;

  if not DecompressWithPackmp3(pmp, pmpN, mp3, mp3N) then
  begin WriteLn('DECOMPRESS FAILED: ', LastPackmp3Error); Halt(3); end;

  ok := (mp3N = Cardinal(Length(raw)));
  if ok then
    for i := 0 to Length(raw)-1 do
      if PByte(NativeUInt(mp3)+NativeUInt(i))^ <> raw[i] then
      begin WriteLn(Format('  differs at byte %d', [i])); ok := False; Break; end;

  WriteLn(Format('%d -> %d -> %d  (%.1f%%)  %s',
    [Length(raw), pmpN, mp3N, 100.0*pmpN/Length(raw),
     BoolToStr(ok, 'ROUND-TRIP BIT-IDENTICAL', 'MISMATCH')]));
  FreePackmp3Buffer(pmp); FreePackmp3Buffer(mp3);
  if not ok then Halt(4);
end.

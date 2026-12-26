unit Codecs;

interface

uses
  System.SysUtils, System.Classes, System.Math;

type
  TMediaType = (mtUnknown, mtMP3, mtJPG, mtOGG, mtWAV, mtPMP, mtPGP, mtOGP, mtWV);

  EMediaError = class(Exception);

const
  MediaName: array [TMediaType] of string = ('', 'MP3', 'JPG', 'OGG', 'WAV',
    'PMP', 'PGP', 'OGP', 'WV');
  OutputExt: array [TMediaType] of string = ('', '.pmp', '.pgp', '.ogp', '.wv',
    '.mp3', '.jpg', '.ogg', '.wav');

function DetectMedia(const FileName: string): TMediaType;
function ConvertMedia(Kind: TMediaType; const Src: TBytes): TBytes;

implementation

uses
  PackMp3Buf, mp3detect, PackJPG, LibFlac, OggPreC;

const
  HEAD_SIZE = 256 * 1024;

function ReadBlock(F: TStream; Pos: Int64): TBytes;
begin
  Result := nil;
  if Pos >= F.Size then
    Exit;
  F.Position := Pos;
  SetLength(Result, Min(F.Size - Pos, HEAD_SIZE));
  F.ReadBuffer(Result[0], Length(Result));
end;

function IsWav(const Buf: TBytes; Size: Int64): Boolean;
var
  Hdr: TWAVE_hdr;
  DataSize, HdrSize: Cardinal;
begin
  DataSize := 0;
  HdrSize := 0;
  GetWAVEInfo(@Buf[0], Length(Buf), @Hdr, @DataSize, @HdrSize);
  Result := (HdrSize > 0) and (DataSize > 0) and
    (Int64(HdrSize) + DataSize <= Size);
end;

function IsPackedWav(const Buf: TBytes): Boolean;
var
  Pos: Int64;
begin
  Pos := Int64(PCardinal(@Buf[0])^) + 4;
  Result := (PCardinal(@Buf[4])^ = RIFF_SIGN + 1) and (Pos + 4 <= Length(Buf))
    and (PCardinal(@Buf[Pos])^ = $43614C66); // fLaC
end;

function IsOgg(const Buf: TBytes): Boolean;
begin
  // must start with a proper first page
  Result := (Length(Buf) > 28) and LooksLikeOgg(@Buf[0], Length(Buf)) and
    (Buf[4] = 0) and (Buf[5] and 2 <> 0) and (Buf[26] > 0);
end;

function IsMP3(F: TStream; Buf: TBytes): Boolean;
var
  Info: TMP3DetectionResult;
begin
  // cover art can be bigger than the block, so jump over the ID3 tag
  if (Buf[0] = $49) and (Buf[1] = $44) and (Buf[2] = $33) then
    Buf := ReadBlock(F, 10 + (Buf[6] and $7F) shl 21 + (Buf[7] and $7F) shl 14 +
      (Buf[8] and $7F) shl 7 + (Buf[9] and $7F));
  Info := DetectMP3Stream(Buf, 0, 4);
  Result := Info.IsMP3 and (Info.FirstHeader.MPEGLayer = layer3);
end;

function DetectMedia(const FileName: string): TMediaType;
var
  F: TFileStream;
  Buf: TBytes;
begin
  Result := mtUnknown;
  try
    F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
    try
      if (F.Size < 16) or (F.Size > MaxInt) then
        Exit;
      Buf := ReadBlock(F, 0);
      if (Buf[0] = $FF) and (Buf[1] = $D8) and (Buf[2] = $FF) then
        Result := mtJPG
      else if (Buf[0] = Ord('J')) and (Buf[1] = Ord('S')) and
        (Buf[2] in [$00, $02, FORMAT_VERSION_CURRENT]) then
        Result := mtPGP
      else if (Buf[0] = Ord('M')) and (Buf[1] = Ord('S')) and
        (Buf[2] in [20 .. 31]) then
        Result := mtPMP
      else if IsOggPreArchive(@Buf[0], Length(Buf)) then
        Result := mtOGP
      else if IsOgg(Buf) then
        Result := mtOGG
      else if PCardinal(@Buf[0])^ = RIFF_SIGN then
      begin
        if IsWav(Buf, F.Size) then
          Result := mtWAV;
      end
      else if IsPackedWav(Buf) then
        Result := mtWV
      else if IsMP3(F, Buf) then
        Result := mtMP3;
    finally
      F.Free;
    end;
  except
    on EStreamError do
      Result := mtUnknown;
  end;
end;

function TakeBuffer(P: PByte; Size: NativeInt): TBytes;
begin
  SetLength(Result, Size);
  Move(P^, Result[0], Size);
  FreeMem(P);
end;

{ .wv layout: LibFlac block, whatever followed the data chunk, size of that }
function PackWav(const Src: TBytes): TBytes;
var
  Hdr: TWAVE_hdr;
  DataSize, HdrSize, OutSize, Tail: Cardinal;
  P: PByte;
begin
  if not GetWAVEInfo(@Src[0], Length(Src), @Hdr, @DataSize, @HdrSize) then
    raise EMediaError.Create('Unsupported WAV');
  Tail := Cardinal(Length(Src)) - HdrSize - DataSize;
  if not CompressWithFlac(@Src[0], HdrSize + DataSize, P, OutSize) then
    raise EMediaError.Create('WAV can not be compressed');
  Result := TakeBuffer(P, OutSize);
  SetLength(Result, OutSize + Tail + 4);
  if Tail > 0 then
    Move(Src[HdrSize + DataSize], Result[OutSize], Tail);
  PCardinal(@Result[OutSize + Tail])^ := Tail;
end;

function UnpackWav(const Src: TBytes): TBytes;
var
  OutSize, Tail: Cardinal;
  Size: Int64;
  P: PByte;
begin
  Tail := PCardinal(@Src[Length(Src) - 4])^;
  Size := Int64(Length(Src)) - 4 - Tail;
  if (Size <= 0) or not DecompressWithFlac(@Src[0], Size, P, OutSize) then
    raise EMediaError.Create('Damaged WV');
  Result := TakeBuffer(P, OutSize);
  SetLength(Result, OutSize + Tail);
  if Tail > 0 then
    Move(Src[Size], Result[OutSize], Tail);
end;

function Convert(Kind: TMediaType; const Src: TBytes): TBytes;
var
  P: PByte;
  Size: NativeInt;
  Ok: Boolean;
  Err: string;
begin
  Ok := True;
  case Kind of
    mtMP3, mtPMP:
      begin
        if Kind = mtMP3 then
          Ok := CompressWithPackmp3(@Src[0], Length(Src), P, Size, Err)
        else
          Ok := DecompressWithPackmp3(@Src[0], Length(Src), P, Size, Err);
        if Ok then
          Result := TakeBuffer(P, Size);
      end;
    mtJPG: Ok := CompressWithPackJPG(Src, Result, Err);
    mtPGP: Ok := DecompressWithPackJPG(Src, Result, Err);
    mtOGG: Result := EncodeOgg(Src);
    mtOGP: Result := DecodeOpre(Src);
    mtWAV: Result := PackWav(Src);
    mtWV: Result := UnpackWav(Src);
  else
    raise EMediaError.Create('Invalid file');
  end;
  if not Ok then
    raise EMediaError.Create(Err);
end;

function ConvertMedia(Kind: TMediaType; const Src: TBytes): TBytes;
var
  Back: TBytes;
begin
  Result := Convert(Kind, Src);
  if Kind in [mtMP3 .. mtWAV] then
  begin
    // unpack it again, never leave a file that can't be restored
    Back := Convert(TMediaType(Ord(Kind) + 4), Result);
    if (Length(Back) <> Length(Src)) or
      not CompareMem(@Back[0], @Src[0], Length(Src)) then
      raise EMediaError.Create('Verify failed');
  end;
end;

initialization

FlacVerify := False; // ConvertMedia checks the whole file

end.

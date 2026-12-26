unit LibFlac;

{ Drop-in replacement for the Flac.dll based FLACDLL.pas.
  Same public functions and the same container format
    [hdr_size: 4 bytes][WAV header, first dword + 1][FLAC stream]
  so archives written with the DLL version decompress unchanged.  The FLAC
  stream is what libFLAC 1.5.0 produces at level 8 (see FlacEncoder.pas
  for the exact meaning of "same output").

  Everything now runs in native Pascal (FlacEncoder / FlacDecoder);
  Flac.dll is no longer loaded.  DLLLoaded is kept and is always True.

  Behaviour changes versus the DLL version (all for safety):
  - WAVs whose PCM would not round-trip exactly are declined (Result =
    False, the caller stores them some other way): trailing chunks after
    'data' and data sizes that are not a whole number of sample frames.
    The DLL version silently dropped those bytes.
  - Sample widths that are not a multiple of 8 (e.g. 20 bits in 3 bytes)
    are encoded at the container width, so they round-trip; the DLL
    version wrote them back with too few bytes.
  - With FlacVerify (default True) the stream is decoded and compared
    with the input before it is accepted.
  - The decoder stops at the first CRC error instead of skipping frames. }

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}
{$POINTERMATH ON}
{$Q-}{$R-}

interface

uses
{$IFDEF FPC}
  SysUtils, Math,
{$ELSE}
  System.SysUtils, System.Math,
{$ENDIF}
  FlacCommon, FlacEncoder, FlacDecoder;

const
  RIFF_SIGN = $46464952;
  WAVE_SIGN = $45564157;
  fmt_SIGN = $20746D66;
  data_SIGN = $61746164;

  WAVE_FORMAT_PCM = 1;
  WAVE_FORMAT_EXTENSIBLE = $FFFE;

type
  PRIFF_hdr = ^TRIFF_hdr;

  TRIFF_hdr = packed record
    chunk_id, chunk_size, form_type: Cardinal;
  end;

  PWAVE_hdr = ^TWAVE_hdr;

  TWAVE_hdr = packed record
    audio_format, num_channels: Word;
    sample_rate, byte_rate: Cardinal;
    block_align, bits_per_sample: Word;
  end;

  PWAVE_subchunk_hdr = ^TWAVE_subchunk_hdr;

  TWAVE_subchunk_hdr = packed record
    subchunk_id, subchunk_size: Cardinal;
  end;

  PWAVE_subformat = ^TWAVE_subformat;

  TWAVE_subformat = packed record
    f1: Cardinal;
    f2, f3: Word;
    f4: array [0 .. 7] of Byte;
  end;

  PWAVE_ext_hdr = ^TWAVE_ext_hdr;

  TWAVE_ext_hdr = packed record
    cb_size, valid_bits: Word;
    ch_mask: Cardinal;
    est: TWAVE_subformat;
  end;

var
  { kept for source compatibility with the DLL version }
  DLLLoaded: Boolean = True;
  { compression level used by CompressWithFlac (the DLL version used 8) }
  FlacCompressionLevel: Cardinal = 8;
  { decode the result and compare with the input before accepting it }
  FlacVerify: Boolean = True;

function GetWAVEInfo(InBuff: PByte; InSize: NativeInt; wave_hdr: PWAVE_hdr;
  chunk_size, header_size: PCardinal): Boolean;

function CompressWithFlac(InBuff: PByte; InSize: Cardinal; out OutBuff: PByte;
  out OutSize: Cardinal): Boolean;

function DecompressWithFlac(InBuff: PByte; InSize: Cardinal; out OutBuff: PByte;
  out OutSize: Cardinal): Boolean;

{ Buffer-to-buffer variants for callers that own their memory (PrecompMedia).
  Both return the number of bytes written to OutBuff, or 0 on failure.

  FlacEncodeStream: InBuff = a complete WAV file (header + PCM, exactly
    InSize bytes).  Writes only the FLAC stream (no [hdr_size][header]
    container) to OutBuff.  Fails if the WAV would not round-trip, if the
    stream does not fit in OutCap, or if verification fails.
  FlacDecodeStream: InBuff = a FLAC stream.  Writes interleaved
    little-endian PCM (no WAV header) to OutBuff, failing if it does not fit
    in OutCap.  Decoder may be a long-lived TFlacDecoder to reuse (one per
    thread/instance, never shared between threads), or nil. }
function FlacEncodeBuff(InBuff: PByte; InSize: Cardinal; OutBuff: PByte;
  OutCap: Cardinal; Level: Cardinal): Cardinal;

function FlacDecodeBuff(Decoder: TFlacDecoder; InBuff: PByte;
  InSize: Cardinal; OutBuff: PByte; OutCap: Cardinal): Cardinal;

implementation

function GetWAVEInfo(InBuff: PByte; InSize: NativeInt; wave_hdr: PWAVE_hdr;
  chunk_size, header_size: PCardinal): Boolean;
var
  Pos, LastPos: NativeInt;
  riffhdr: TRIFF_hdr;
  subchunk_hdr: TWAVE_subchunk_hdr;
  wave_hdr_ex: TWAVE_ext_hdr;
begin
  Result := False;
  Pos := 0;
  if InSize - Pos < SizeOf(TRIFF_hdr) then
    exit;
  Move((InBuff + Pos)^, riffhdr, SizeOf(TRIFF_hdr));
  Inc(Pos, SizeOf(TRIFF_hdr));
  if (riffhdr.chunk_id <> RIFF_SIGN) or (riffhdr.form_type <> WAVE_SIGN) then
    exit;
  while True do
  begin
    if InSize - Pos < SizeOf(TWAVE_subchunk_hdr) then
      exit;
    Move((InBuff + Pos)^, subchunk_hdr, SizeOf(TWAVE_subchunk_hdr));
    Inc(Pos, SizeOf(TWAVE_subchunk_hdr));
    if subchunk_hdr.subchunk_id = fmt_SIGN then
    begin
      LastPos := Pos;
      if InSize - Pos < SizeOf(TWAVE_hdr) then
        exit;
      Move((InBuff + Pos)^, wave_hdr^, SizeOf(TWAVE_hdr));
      Inc(Pos, SizeOf(TWAVE_hdr));
      if wave_hdr^.audio_format = WAVE_FORMAT_EXTENSIBLE then
      begin
        if InSize - Pos < SizeOf(TWAVE_ext_hdr) then
          exit;
        Move((InBuff + Pos)^, wave_hdr_ex, SizeOf(TWAVE_ext_hdr));
        Inc(Pos, SizeOf(TWAVE_ext_hdr));
        wave_hdr^.audio_format := wave_hdr_ex.est.f1;
      end
      else if wave_hdr^.audio_format <> WAVE_FORMAT_PCM then
        exit;
      Pos := LastPos + subchunk_hdr.subchunk_size;
    end
    else if subchunk_hdr.subchunk_id = data_SIGN then
    begin
      chunk_size^ := Min(subchunk_hdr.subchunk_size,
        (riffhdr.chunk_size + 8 - Pos));
      header_size^ := Pos;
      Result := chunk_size^ + header_size^ <= InSize;
      exit;
    end
    else
      Inc(Pos, subchunk_hdr.subchunk_size + (subchunk_hdr.subchunk_size and 1));
  end;
end;

type
  { growable output buffer, freed by the owner.  With Fixed = True it is a
    window onto caller memory instead: never reallocated, never freed, and a
    write that does not fit fails (which aborts the encoder/decoder) }
  TByteSink = class
    Data: PByte;
    Size, Capacity: NativeInt;
    Fixed: Boolean;
    destructor Destroy; override;
    function Append(const Buffer; Count: NativeInt): Boolean;
    function OnEncoderWrite(const Buffer; Bytes: NativeInt;
      Samples, CurrentFrame: Cardinal): Boolean;
  end;

  { packs decoded frames as little-endian interleaved PCM }
  TPcmSink = class(TByteSink)
    function OnDecoderWrite(const Frame: TFlacFrameInfo;
      const Buffers: TFlacChannelBuffers): Boolean;
  end;

  { compares decoded frames against the original PCM bytes }
  TVerifySink = class
    Pcm: PByte;
    Frames: NativeInt; { sample frames in Pcm }
    Channels, BytesPerSample: Cardinal;
    Pos: NativeInt; { next sample frame to compare }
    function OnDecoderWrite(const Frame: TFlacFrameInfo;
      const Buffers: TFlacChannelBuffers): Boolean;
  end;

destructor TByteSink.Destroy;
begin
  if (Data <> nil) and not Fixed then
    FreeMem(Data);
  inherited Destroy;
end;

function TByteSink.Append(const Buffer; Count: NativeInt): Boolean;
var
  NewCap: NativeInt;
begin
  Result := False;
  if Size + Count > Capacity then
  begin
    if Fixed then
      Exit;
    NewCap := Capacity * 2;
    if NewCap < Size + Count then
      NewCap := Size + Count + 65536;
    ReallocMem(Data, NewCap);
    Capacity := NewCap;
  end;
  Move(Buffer, (Data + Size)^, Count);
  Inc(Size, Count);
  Result := True;
end;

function TByteSink.OnEncoderWrite(const Buffer; Bytes: NativeInt;
  Samples, CurrentFrame: Cardinal): Boolean;
begin
  Result := Append(Buffer, Bytes);
end;

function TPcmSink.OnDecoderWrite(const Frame: TFlacFrameInfo;
  const Buffers: TFlacChannelBuffers): Boolean;
var
  NB, Need: NativeInt;
  I, C: Integer;
  P: PByte;
  X: Integer;
begin
  { same layout as the old FlacDecoderWriteCB, but (bps + 7) div 8 bytes
    per sample so non byte-multiple widths round-trip }
  NB := (Frame.BitsPerSample + 7) div 8;
  Need := NativeInt(Frame.BlockSize) * Frame.Channels * NB;
  if Size + Need > Capacity then
  begin
    if Fixed then
      Exit(False);
    Capacity := Capacity * 2;
    if Capacity < Size + Need + 65536 then
      Capacity := Size + Need + 65536;
    ReallocMem(Data, Capacity);
  end;
  P := Data + Size;
  for I := 0 to Integer(Frame.BlockSize) - 1 do
    for C := 0 to Integer(Frame.Channels) - 1 do
    begin
      X := Buffers[C][I];
      P[0] := Byte(X);
      if NB > 1 then
        P[1] := Byte(X shr 8);
      if NB > 2 then
        P[2] := Byte(X shr 16);
      if NB > 3 then
        P[3] := Byte(X shr 24);
      Inc(P, NB);
    end;
  Inc(Size, Need);
  Result := True;
end;

function ReadSample(P: PByte; NB: Cardinal): Integer; inline;
var
  U: Cardinal;
begin
  case NB of
    1: U := P[0];
    2: U := P[0] or (Cardinal(P[1]) shl 8);
    3: U := P[0] or (Cardinal(P[1]) shl 8) or (Cardinal(P[2]) shl 16);
  else
    U := P[0] or (Cardinal(P[1]) shl 8) or (Cardinal(P[2]) shl 16) or
      (Cardinal(P[3]) shl 24);
  end;
  { sign-extend from NB*8 bits; 8-bit is treated as signed like the DLL
    version did, so its streams stay compatible }
  if NB < 4 then
    Result := Sar32(Integer(U shl (32 - 8 * NB)), 32 - 8 * NB)
  else
    Result := Integer(U);
end;

function TVerifySink.OnDecoderWrite(const Frame: TFlacFrameInfo;
  const Buffers: TFlacChannelBuffers): Boolean;
var
  I, C: Integer;
  P: PByte;
begin
  Result := False;
  if (Frame.Channels <> Channels) or (Pos + Frame.BlockSize > Frames) then
    Exit;
  P := Pcm + Pos * Channels * BytesPerSample;
  for I := 0 to Integer(Frame.BlockSize) - 1 do
    for C := 0 to Integer(Channels) - 1 do
    begin
      if Buffers[C][I] <> ReadSample(P, BytesPerSample) then
        Exit;
      Inc(P, BytesPerSample);
    end;
  Inc(Pos, Frame.BlockSize);
  Result := True;
end;

{ Shared core: validates the WAV, encodes its PCM into Sink and (FlacVerify)
  decodes the result again.  On True the FLAC stream is in Sink. }
function EncodeWav(InBuff: PByte; InSize: Cardinal; Level: Cardinal;
  Sink: TByteSink; out hdr_size: Cardinal): Boolean;
const
  CHUNK = 4096;
var
  wave_hdr: TWAVE_hdr;
  data_size, NB, Ch, SmpSize: Cardinal;
  Frames, Pos: NativeInt;
  Cnt, I: Integer;
  Enc: TFlacEncoder;
  Decoder: TFlacDecoder;
  Verify: TVerifySink;
  Pcm: array of Integer;
  P: PByte;
  Ok: Boolean;
begin
  Result := False;
  hdr_size := 0;
  if not GetWAVEInfo(InBuff, InSize, @wave_hdr, @data_size, @hdr_size) then
    Exit;
  Ch := wave_hdr.num_channels;
  NB := (wave_hdr.bits_per_sample + 7) div 8;
  if (Ch = 0) or (Ch > FLAC_MAX_CHANNELS) or (NB = 0) or (NB > 4) then
    Exit;
  SmpSize := Ch * NB;
  { the container keeps only header + FLAC: refuse anything that would not
    round-trip exactly (trailing chunks, partial sample frames) }
  if (hdr_size + data_size <> InSize) or (data_size mod SmpSize <> 0) then
    Exit;
  Frames := data_size div SmpSize;

  Enc := TFlacEncoder.Create;
  try
    Enc.Channels := Ch;
    { encode the full container width: identical to the DLL for 8/16/24/32
      bits, and lossless for 12/20-bit style WAVs too }
    Enc.BitsPerSample := NB * 8;
    Enc.SampleRate := wave_hdr.sample_rate;
    Enc.CompressionLevel := Level;
    if not Enc.Init(Sink.OnEncoderWrite) then
      Exit;
    SetLength(Pcm, CHUNK * Ch);
    P := InBuff + hdr_size;
    Pos := 0;
    Ok := True;
    while Ok and (Pos < Frames) do
    begin
      if Frames - Pos < CHUNK then
        Cnt := Frames - Pos
      else
        Cnt := CHUNK;
      for I := 0 to Cnt * Integer(Ch) - 1 do
      begin
        Pcm[I] := ReadSample(P, NB);
        Inc(P, NB);
      end;
      Ok := Enc.ProcessInterleaved(@Pcm[0], Cnt);
      Inc(Pos, Cnt);
    end;
    Ok := Enc.Finish and Ok;
    if (not Ok) or (Sink.Size = 0) then
      Exit;

    if FlacVerify then
    begin
      Verify := TVerifySink.Create;
      Decoder := TFlacDecoder.Create;
      try
        Verify.Pcm := InBuff + hdr_size;
        Verify.Frames := Frames;
        Verify.Channels := Ch;
        Verify.BytesPerSample := NB;
        if not Decoder.DecodeMemory(Sink.Data, Sink.Size, Verify.OnDecoderWrite) or
          (Verify.Pos <> Frames) then
          Exit;
      finally
        Decoder.Free;
        Verify.Free;
      end;
    end;
    Result := True;
  finally
    Enc.Free;
  end;
end;

function CompressWithFlac(InBuff: PByte; InSize: Cardinal; out OutBuff: PByte;
  out OutSize: Cardinal): Boolean;
var
  hdr_size, TotalSize: Cardinal;
  Sink: TByteSink;
begin
  Result := False;
  OutBuff := nil;
  OutSize := 0;
  Sink := TByteSink.Create;
  try
    if not EncodeWav(InBuff, InSize, FlacCompressionLevel, Sink, hdr_size) then
      Exit;
    { [header_size][WAV header, first dword + 1][FLAC data] }
    TotalSize := SizeOf(Cardinal) + hdr_size + Cardinal(Sink.Size);
    if TotalSize < InSize then
    begin
      GetMem(OutBuff, TotalSize);
      PCardinal(OutBuff)^ := hdr_size;
      Move(InBuff^, (OutBuff + SizeOf(Cardinal))^, hdr_size);
      Inc(PInteger(OutBuff + SizeOf(Cardinal))^);
      Move(Sink.Data^, (OutBuff + SizeOf(Cardinal) + hdr_size)^, Sink.Size);
      OutSize := TotalSize;
      Result := True;
    end;
  finally
    Sink.Free;
  end;
end;

function FlacEncodeBuff(InBuff: PByte; InSize: Cardinal; OutBuff: PByte;
  OutCap: Cardinal; Level: Cardinal): Cardinal;
var
  Sink: TByteSink;
  hdr_size: Cardinal;
begin
  Result := 0;
  if (InBuff = nil) or (OutBuff = nil) or (OutCap = 0) then
    Exit;
  Sink := TByteSink.Create;
  try
    Sink.Fixed := True;
    Sink.Data := OutBuff;
    Sink.Capacity := OutCap;
    try
      if EncodeWav(InBuff, InSize, Level, Sink, hdr_size) then
        Result := Cardinal(Sink.Size);
    except
      Result := 0; { never let an exception escape into the archiver }
    end;
  finally
    Sink.Free;
  end;
end;

function FlacDecodeBuff(Decoder: TFlacDecoder; InBuff: PByte;
  InSize: Cardinal; OutBuff: PByte; OutCap: Cardinal): Cardinal;
var
  Sink: TPcmSink;
  Dec: TFlacDecoder;
begin
  Result := 0;
  if (InBuff = nil) or (InSize = 0) or (OutBuff = nil) or (OutCap = 0) then
    Exit;
  Dec := Decoder;
  if Dec = nil then
    Dec := TFlacDecoder.Create;
  Sink := TPcmSink.Create;
  try
    Sink.Fixed := True;
    Sink.Data := OutBuff;
    Sink.Capacity := OutCap;
    try
      if Dec.DecodeMemory(InBuff, InSize, Sink.OnDecoderWrite) and
        (Sink.Size > 0) then
        Result := Cardinal(Sink.Size);
    except
      Result := 0;
    end;
  finally
    Sink.Free;
    if Decoder = nil then
      Dec.Free;
  end;
end;

function DecompressWithFlac(InBuff: PByte; InSize: Cardinal; out OutBuff: PByte;
  out OutSize: Cardinal): Boolean;
var
  hdr_size, FlacDataSize: Cardinal;
  Decoder: TFlacDecoder;
  Sink: TPcmSink;
begin
  Result := False;
  OutBuff := nil;
  OutSize := 0;
  if InSize < SizeOf(Cardinal) then
    Exit;
  hdr_size := PCardinal(InBuff)^;
  if (hdr_size = 0) or (hdr_size >= InSize - SizeOf(Cardinal)) then
    Exit;
  FlacDataSize := InSize - SizeOf(Cardinal) - hdr_size;

  Sink := TPcmSink.Create;
  Decoder := TFlacDecoder.Create;
  try
    Sink.Capacity := NativeInt(FlacDataSize) * 2 + 65536;
    GetMem(Sink.Data, Sink.Capacity);
    if not Decoder.DecodeMemory(InBuff + SizeOf(Cardinal) + hdr_size, FlacDataSize,
      Sink.OnDecoderWrite) or (Sink.Size = 0) then
      Exit;
    OutSize := hdr_size + Cardinal(Sink.Size);
    GetMem(OutBuff, OutSize);
    { header back, first dword - 1 }
    Move((InBuff + SizeOf(Cardinal))^, OutBuff^, hdr_size);
    Dec(PInteger(OutBuff)^);
    Move(Sink.Data^, (OutBuff + hdr_size)^, Sink.Size);
    Result := True;
  finally
    Decoder.Free;
    Sink.Free;
  end;
end;

end.


unit OggPreC;

{ OggPre through the C objects -- Delphi Win64 / Win32 binding, no DLL.

  Links the C port of OggPre (oggpre_all.obj, or the 19 separate objects)
  into the executable and exposes the same names the Pascal units do, so a
  unit that used "OggPre, OggPre.Wwise" can use "OggPreC" instead:

    EncodeOgg / DecodeOpre               TBytes interface, raise EOggPreError
    oggpre_bound / _encode / _decode     raw-memory interface (same contract)
    IsOggPreArchive, LooksLikeOgg, LooksLikeWem
    WemStarts / WemExtent / WemParse     Wwise media scanning (TWemInfo)

  The archives are the Pascal units' archives byte for byte: the C build
  decodes archives made by the Pascal build and the other way round.

  The objects need malloc, calloc, realloc, free, memcpy, memmove, memset,
  memcmp, plus _fltused (Win64, cl / clang-cl objects) or __divdi3 /
  __udivdi3 (Win32, gcc object: 64-bit division helpers).  This unit
  supplies them on Delphi's memory manager.  Define OGGPRE_USE_CRTL to take
  the C runtime ones from System.Win.Crtl instead (if another unit of yours
  already does, and the linker reports duplicates); the two Win32 division
  helpers are always supplied here.

  Win64: build the objects with BUILD.txt (cl or clang-cl, /GS- /Zl).
  Win32: one object, obj\win32\oggpre_all.o, built with MinGW-w64 gcc from
    a file that #includes every .c of src (oggpre_all.c):
      i686-w64-mingw32-gcc -c -O2 -fno-stack-protector -msse2 -mfpmath=sse
        -mstackrealign oggpre_all.c -o oggpre_all.o
    -msse2 -mfpmath=sse: double math rounds exactly as on x64, so both
    targets write the same archives (checked: identical on Vorbis and Opus).
    -mstackrealign: Win32 callers only guarantee a 4-byte aligned stack.
  Win32 C symbols carry a leading underscore, hence _PU below.

  Public domain / CC0. }

interface

uses
  System.SysUtils, System.Classes;

{$IFNDEF MSWINDOWS}
  {$MESSAGE ERROR 'OggPreC links Windows C objects; use the Pascal OggPre units on other targets'}
{$ENDIF}

const
  OGGPRE_OK         =  0;
  OGGPRE_ERR_INPUT  = -1;   { nil / empty input, or not an archive }
  OGGPRE_ERR_ENCODE = -2;   { no encoding produced }
  OGGPRE_ERR_DECODE = -3;   { corrupt archive, size or checksum mismatch }
  OGGPRE_ERR_OUTBUF = -4;   { caller buffer too small (see out_len) }
  OGGPRE_ERR_ALLOC  = -5;   { out of memory }
  OGGPRE_ERR_NOMEM  = OGGPRE_ERR_ALLOC;

  OGGPRE_F_VERIFY   = $01;  { decode each result and compare before returning it }
  OGGPRE_F_OGP3     = $02;  { write the original OGP3 format }

type
  EOggPreError = class(Exception);

  TOggPreFormat = (ofAuto, ofOGP3);

  { the C library's oggpre_wem_info, field for field }
  POggPreWemInfoC = ^TOggPreWemInfoC;
  TOggPreWemInfoC = record
    channels: Integer;
    rate: Cardinal;
    samples: Cardinal;
    mod_packets: Integer;
    exp0, exp1: Integer;
    setup_off, setup_len: NativeUInt;
    audio_off: NativeUInt;
    data_end: NativeUInt;
  end;

  { as OggPre.Wwise.TWemInfo }
  TWemInfo = record
    Channels: Integer;
    Rate: Cardinal;
    Samples: Cardinal;
    ModPackets: Boolean;
    Exp0, Exp1: Integer;
    SetupOff, SetupLen: NativeInt;
    AudioOff: NativeInt;
    DataEnd: NativeInt;
  end;

{ ---- the C API ---- }
function oggpre_bound(in_len: NativeUInt): NativeUInt; cdecl;
function oggpre_encode(inp: Pointer; in_len: NativeUInt; outp: Pointer; out_cap: NativeUInt;
  out_len: PNativeUInt; effort: Integer): Integer; cdecl;
function oggpre_encode_ex(inp: Pointer; in_len: NativeUInt; outp: Pointer; out_cap: NativeUInt;
  out_len: PNativeUInt; effort, flags: Integer): Integer; cdecl;
function oggpre_decode(inp: Pointer; in_len: NativeUInt; outp: Pointer; out_cap: NativeUInt;
  out_len: PNativeUInt): Integer; cdecl;
function oggpre_encode_alloc(inp: Pointer; in_len: NativeUInt; out_len: PNativeUInt;
  effort: Integer): Pointer; cdecl;
function oggpre_decode_alloc(inp: Pointer; in_len: NativeUInt; out_len: PNativeUInt): Pointer; cdecl;
function oggpre_encode_alloc_ex(inp: Pointer; in_len: NativeUInt; outp: PPointer; out_len: PNativeUInt;
  effort, flags: Integer): Integer; cdecl;
function oggpre_decode_alloc_ex(inp: Pointer; in_len: NativeUInt; outp: PPointer;
  out_len: PNativeUInt): Integer; cdecl;
procedure oggpre_free(p: Pointer); cdecl;
function oggpre_decoded_size(inp: Pointer; in_len: NativeUInt): NativeUInt; cdecl;
function oggpre_is_archive(p: Pointer; n: NativeUInt): Integer; cdecl;
function oggpre_looks_like_ogg(p: Pointer; n: NativeUInt): Integer; cdecl;
function oggpre_looks_like_wem(p: Pointer; n: NativeUInt): Integer; cdecl;
function oggpre_wem_starts(p: Pointer; n: NativeUInt): Integer; cdecl;
function oggpre_wem_extent(p: Pointer; n: NativeUInt): NativeUInt; cdecl;
function oggpre_wem_parse(p: Pointer; n: NativeUInt; info: POggPreWemInfoC): Integer; cdecl;
function oggpre_strerror(code: Integer): PAnsiChar; cdecl;

{ Untyped-pointer wrappers kept from the old binding unit. }
function oggpre_pencode(inp: Pointer; in_len: NativeUInt; outp: Pointer;
  out_cap: NativeUInt; out_len: PNativeUInt; effort: Integer): Integer;
function oggpre_pdecode(inp: Pointer; in_len: NativeUInt; outp: Pointer;
  out_cap: NativeUInt; out_len: PNativeUInt): Integer;

{ ---- as the Pascal OggPre unit ---- }
function EncodeOgg(const Src: TBytes; Effort: Integer = 0; Format: TOggPreFormat = ofAuto;
  Verify: Boolean = False): TBytes;
function DecodeOpre(const Src: TBytes): TBytes;
procedure EncodeOggStream(Src, Dst: TStream; Effort: Integer = 0; Format: TOggPreFormat = ofAuto;
  Verify: Boolean = False);
procedure DecodeOpreStream(Src, Dst: TStream);
function IsOggPreArchive(P: PByte; N: NativeUInt): Boolean;
function LooksLikeOgg(P: PByte; N: NativeUInt): Boolean;
function LooksLikeWem(P: PByte; N: NativeUInt): Boolean;

{ ---- as OggPre.Wwise ---- }
function WemStarts(P: PByte; N: NativeInt): Boolean;
function WemExtent(P: PByte; N: NativeInt): NativeInt;
function WemParse(P: PByte; N: NativeInt; out W: TWemInfo; out Why: string): Boolean;

implementation

{$IFDEF OGGPRE_USE_CRTL}
uses
  System.Win.Crtl;
{$ENDIF}

{$IFDEF WIN64}
{$IFDEF OGGPRE_SEPARATE_OBJS}
  {$L obj\op_common.obj}      {$L obj\op_tables.obj}      {$L obj\op_cm.obj}
  {$L obj\op_bytecm.obj}      {$L obj\op_vorbis.obj}      {$L obj\op_model3.obj}
  {$L obj\op_model4.obj}      {$L obj\op_vorbisdb.obj}    {$L obj\op_setupdata.obj}
  {$L obj\op_setupref.obj}    {$L obj\op_container.obj}   {$L obj\op_codec_vorbis.obj}
  {$L obj\op_wem.obj}         {$L obj\op_opus_tables.obj} {$L obj\op_opus_ec.obj}
  {$L obj\op_opus_parse.obj}  {$L obj\op_opus_model.obj}  {$L obj\op_codec_opus.obj}
  {$L obj\oggpre_api.obj}
{$ELSE}
  {$L oggpre_all_win64.obj}
{$ENDIF}
{$ELSE}
  {$L oggpre_all_win32.obj}
{$ENDIF}

const
{$IFDEF WIN64}
  _PU = '';
{$ELSE}
  _PU = '_';     { Win32: C symbols have a leading underscore }
{$ENDIF}

{ ---- the C API, resolved from the object ---- }
function oggpre_bound; external name _PU + 'oggpre_bound';
function oggpre_encode; external name _PU + 'oggpre_encode';
function oggpre_encode_ex; external name _PU + 'oggpre_encode_ex';
function oggpre_decode; external name _PU + 'oggpre_decode';
function oggpre_encode_alloc; external name _PU + 'oggpre_encode_alloc';
function oggpre_decode_alloc; external name _PU + 'oggpre_decode_alloc';
function oggpre_encode_alloc_ex; external name _PU + 'oggpre_encode_alloc_ex';
function oggpre_decode_alloc_ex; external name _PU + 'oggpre_decode_alloc_ex';
procedure oggpre_free; external name _PU + 'oggpre_free';
function oggpre_decoded_size; external name _PU + 'oggpre_decoded_size';
function oggpre_is_archive; external name _PU + 'oggpre_is_archive';
function oggpre_looks_like_ogg; external name _PU + 'oggpre_looks_like_ogg';
function oggpre_looks_like_wem; external name _PU + 'oggpre_looks_like_wem';
function oggpre_wem_starts; external name _PU + 'oggpre_wem_starts';
function oggpre_wem_extent; external name _PU + 'oggpre_wem_extent';
function oggpre_wem_parse; external name _PU + 'oggpre_wem_parse';
function oggpre_strerror; external name _PU + 'oggpre_strerror';

{$IFNDEF OGGPRE_USE_CRTL}

{ ---- the C runtime the objects need, on Delphi's memory manager ----
  GetMemory/ReallocMemory/FreeMemory return nil on failure instead of
  raising: an exception must never unwind through the C frames. }

{$IFDEF WIN64}
function malloc(Size: NativeUInt): Pointer; cdecl;
begin
  Result := GetMemory(NativeInt(Size));
end;

function calloc(Count, Size: NativeUInt): Pointer; cdecl;
var T: NativeUInt;
begin
  Result := nil;
  if (Size <> 0) and (Count > NativeUInt(High(NativeInt)) div Size) then Exit;
  T := Count * Size;
  Result := GetMemory(NativeInt(T));
  if Result <> nil then FillChar(Result^, T, 0);
end;

function realloc(P: Pointer; Size: NativeUInt): Pointer; cdecl;
begin
  Result := ReallocMemory(P, NativeInt(Size));
end;

procedure free(P: Pointer); cdecl;
begin
  if P <> nil then FreeMemory(P);
end;

function memcpy(Dst, Src: Pointer; N: NativeUInt): Pointer; cdecl;
begin
  Move(Src^, Dst^, N);
  Result := Dst;
end;

function memmove(Dst, Src: Pointer; N: NativeUInt): Pointer; cdecl;
begin
  Move(Src^, Dst^, N);
  Result := Dst;
end;

function memset(Dst: Pointer; C: Integer; N: NativeUInt): Pointer; cdecl;
begin
  FillChar(Dst^, N, Byte(C));
  Result := Dst;
end;

function memcmp(A, B: Pointer; N: NativeUInt): Integer; cdecl;
var PA, PB: PByte;
begin
  PA := A; PB := B;
  while N > 0 do begin
    if PA^ <> PB^ then Exit(Integer(PA^) - Integer(PB^));
    Inc(PA); Inc(PB); Dec(N);
  end;
  Result := 0;
end;

{ referenced by every object that uses floating point; never called }
procedure _fltused;
begin
end;
{$ELSE}
{ Win32 names: the C symbols carry a leading underscore }
function _malloc(Size: NativeUInt): Pointer; cdecl;
begin
  Result := GetMemory(NativeInt(Size));
end;

function _calloc(Count, Size: NativeUInt): Pointer; cdecl;
var T: NativeUInt;
begin
  Result := nil;
  if (Size <> 0) and (Count > NativeUInt(High(NativeInt)) div Size) then Exit;
  T := Count * Size;
  Result := GetMemory(NativeInt(T));
  if Result <> nil then FillChar(Result^, T, 0);
end;

function _realloc(P: Pointer; Size: NativeUInt): Pointer; cdecl;
begin
  Result := ReallocMemory(P, NativeInt(Size));
end;

procedure _free(P: Pointer); cdecl;
begin
  if P <> nil then FreeMemory(P);
end;

function _memcpy(Dst, Src: Pointer; N: NativeUInt): Pointer; cdecl;
begin
  Move(Src^, Dst^, N);
  Result := Dst;
end;

function _memmove(Dst, Src: Pointer; N: NativeUInt): Pointer; cdecl;
begin
  Move(Src^, Dst^, N);
  Result := Dst;
end;

function _memset(Dst: Pointer; C: Integer; N: NativeUInt): Pointer; cdecl;
begin
  FillChar(Dst^, N, Byte(C));
  Result := Dst;
end;

function _memcmp(A, B: Pointer; N: NativeUInt): Integer; cdecl;
var PA, PB: PByte;
begin
  PA := A; PB := B;
  while N > 0 do begin
    if PA^ <> PB^ then Exit(Integer(PA^) - Integer(PB^));
    Inc(PA); Inc(PB); Dec(N);
  end;
  Result := 0;
end;

{$ENDIF}
{$ENDIF}

{$IFNDEF WIN64}
{ ---- gcc's 64-bit division helpers (the Win32 object calls them for int64
  / and %; a 32-bit CPU has no 64-bit divide). Delphi's div does the work. }
function ___divdi3(A, B: Int64): Int64; cdecl;
begin
  Result := A div B;
end;

function ___udivdi3(A, B: UInt64): UInt64; cdecl;
begin
  Result := A div B;
end;
{$ENDIF}

{ ---- wrappers ---- }

function oggpre_pencode(inp: Pointer; in_len: NativeUInt; outp: Pointer;
  out_cap: NativeUInt; out_len: PNativeUInt; effort: Integer): Integer;
begin
  Result := oggpre_encode(inp, in_len, outp, out_cap, out_len, effort);
end;

function oggpre_pdecode(inp: Pointer; in_len: NativeUInt; outp: Pointer;
  out_cap: NativeUInt; out_len: PNativeUInt): Integer;
begin
  Result := oggpre_decode(inp, in_len, outp, out_cap, out_len);
end;

procedure Check(Code: Integer);
begin
  if Code <> OGGPRE_OK then
    raise EOggPreError.Create('oggpre: ' + string(AnsiString(oggpre_strerror(Code))));
end;

function TakeResult(P: Pointer; N: NativeUInt): TBytes;
begin
  try
    SetLength(Result, N);
    if N > 0 then Move(P^, Result[0], N);
  finally
    oggpre_free(P);
  end;
end;

function EncodeOgg(const Src: TBytes; Effort: Integer; Format: TOggPreFormat; Verify: Boolean): TBytes;
var P: Pointer; N: NativeUInt; Flags: Integer;
begin
  if Length(Src) = 0 then raise EOggPreError.Create('empty input');
  Flags := 0;
  if Verify then Flags := Flags or OGGPRE_F_VERIFY;
  if Format = ofOGP3 then Flags := Flags or OGGPRE_F_OGP3;
  P := nil; N := 0;
  Check(oggpre_encode_alloc_ex(@Src[0], Length(Src), @P, @N, Effort, Flags));
  Result := TakeResult(P, N);
end;

function DecodeOpre(const Src: TBytes): TBytes;
var P: Pointer; N: NativeUInt;
begin
  if Length(Src) < 4 then raise EOggPreError.Create('empty input');
  if oggpre_is_archive(@Src[0], Length(Src)) = 0 then raise EOggPreError.Create('not an oggpre archive');
  P := nil; N := 0;
  Check(oggpre_decode_alloc_ex(@Src[0], Length(Src), @P, @N));
  Result := TakeResult(P, N);
end;

function ReadRest(Src: TStream): TBytes;
var N: Int64;
begin
  N := Src.Size - Src.Position;
  if N < 0 then N := 0;
  SetLength(Result, N);
  if N > 0 then Src.ReadBuffer(Result[0], N);
end;

procedure EncodeOggStream(Src, Dst: TStream; Effort: Integer; Format: TOggPreFormat; Verify: Boolean);
var R: TBytes;
begin
  R := EncodeOgg(ReadRest(Src), Effort, Format, Verify);
  if Length(R) > 0 then Dst.WriteBuffer(R[0], Length(R));
end;

procedure DecodeOpreStream(Src, Dst: TStream);
var R: TBytes;
begin
  R := DecodeOpre(ReadRest(Src));
  if Length(R) > 0 then Dst.WriteBuffer(R[0], Length(R));
end;

function IsOggPreArchive(P: PByte; N: NativeUInt): Boolean;
begin
  Result := oggpre_is_archive(P, N) <> 0;
end;

function LooksLikeOgg(P: PByte; N: NativeUInt): Boolean;
begin
  Result := oggpre_looks_like_ogg(P, N) <> 0;
end;

function LooksLikeWem(P: PByte; N: NativeUInt): Boolean;
begin
  Result := oggpre_looks_like_wem(P, N) <> 0;
end;

function WemStarts(P: PByte; N: NativeInt): Boolean;
begin
  Result := (N > 0) and (oggpre_wem_starts(P, NativeUInt(N)) <> 0);
end;

function WemExtent(P: PByte; N: NativeInt): NativeInt;
begin
  if N <= 0 then Exit(0);
  Result := NativeInt(oggpre_wem_extent(P, NativeUInt(N)));
end;

function WemParse(P: PByte; N: NativeInt; out W: TWemInfo; out Why: string): Boolean;
var C: TOggPreWemInfoC;
begin
  FillChar(W, SizeOf(W), 0);
  Why := '';
  FillChar(C, SizeOf(C), 0);
  Result := (N > 0) and (oggpre_wem_parse(P, NativeUInt(N), @C) <> 0);
  if not Result then begin
    Why := 'not a Wwise Vorbis medium';
    Exit;
  end;
  W.Channels := C.channels;
  W.Rate := C.rate;
  W.Samples := C.samples;
  W.ModPackets := C.mod_packets <> 0;
  W.Exp0 := C.exp0;
  W.Exp1 := C.exp1;
  W.SetupOff := NativeInt(C.setup_off);
  W.SetupLen := NativeInt(C.setup_len);
  W.AudioOff := NativeInt(C.audio_off);
  W.DataEnd := NativeInt(C.data_end);
end;

end.

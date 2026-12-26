unit FlacCommon;

{ Native Pascal FLAC - shared definitions.
  Port of the parts of libFLAC 1.5.0 (Xiph.Org, BSD licence) that the
  encoder and decoder have in common: format constants, CRC tables and
  the bit-math helpers. }

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}
{$POINTERMATH ON}
{$Q-}{$R-}

interface

const
  FLAC_MAX_CHANNELS = 8;
  FLAC_MAX_FIXED_ORDER = 4;
  FLAC_MAX_LPC_ORDER = 32;
  FLAC_MIN_BLOCK_SIZE = 16;
  FLAC_MAX_BLOCK_SIZE = 65535;
  FLAC_MIN_BITS_PER_SAMPLE = 4;
  FLAC_MAX_BITS_PER_SAMPLE = 32;
  FLAC_MAX_SAMPLE_RATE = 1048575;
  FLAC_MIN_QLP_COEFF_PRECISION = 5;
  FLAC_MAX_QLP_COEFF_PRECISION = 15;
  FLAC_MAX_RICE_PARTITION_ORDER = 15;
  FLAC_SUBSET_MAX_RICE_PARTITION_ORDER = 8;
  FLAC_SUBSET_MAX_BLOCK_SIZE_48000HZ = 4608;
  FLAC_SUBSET_MAX_LPC_ORDER_48000HZ = 12;

  RICE_PARAMETER_LEN = 4;
  RICE2_PARAMETER_LEN = 5;
  RICE_ESCAPE_PARAMETER = 15;
  RICE2_ESCAPE_PARAMETER = 31;
  RICE_RAW_LEN = 5;
  RICE_ORDER_LEN = 4;
  ENTROPY_TYPE_LEN = 2;
  QLP_COEFF_PRECISION_LEN = 4;
  QLP_SHIFT_LEN = 5;
  SUBFRAME_HEADER_LEN = 8; { zero pad + type + wasted flag }
  MAX_EXTRA_RESIDUAL_BPS = 4;

  CHANNEL_ASSIGNMENT_INDEPENDENT = 0;
  CHANNEL_ASSIGNMENT_LEFT_SIDE = 1;
  CHANNEL_ASSIGNMENT_RIGHT_SIDE = 2;
  CHANNEL_ASSIGNMENT_MID_SIDE = 3;

  METADATA_TYPE_STREAMINFO = 0;
  METADATA_TYPE_VORBIS_COMMENT = 4;

  { libFLAC writes this into the VORBIS_COMMENT block; keeping it identical
    is what makes the output byte-for-byte equal to Flac.dll 1.5.0 }
  FLAC_VENDOR_STRING: AnsiString = 'reference libFLAC 1.5.0 20250211';

type
  TInt32Array = array [0 .. MaxInt div 8] of Integer;
  PInt32Array = ^TInt32Array;
  TInt64Array = array [0 .. MaxInt div 16] of Int64;
  PInt64Array = ^TInt64Array;

var
  CRC8Table: array [0 .. 255] of Byte;
  CRC16Table: array [0 .. 255] of Word;

function CRC8(Data: PByte; Len: NativeInt): Byte;
function CRC16(Data: PByte; Len: NativeInt; Crc: Word = 0): Word;

{ arithmetic (sign-propagating) right shifts; Pascal 'shr' is logical }
function Sar32(X: Integer; N: Cardinal): Integer; inline;
function Sar64(X: Int64; N: Cardinal): Int64; inline;

function ILog2(V: Cardinal): Cardinal; { floor(log2(v)), v > 0 }
function ILog2_64(V: UInt64): Cardinal;
function SILog2(V: Int64): Cardinal;
function CountLeadingZeros64(V: UInt64): Cardinal; { V <> 0 }

{ worst-case size estimates used by both coder sides to pick 32/64-bit maths }
function LpcMaxPredictionValueBeforeShift(Bps: Cardinal; Qlp: PInteger;
  Order: Cardinal): UInt64;
function LpcMaxPredictionBeforeShiftBps(Bps: Cardinal; Qlp: PInteger;
  Order: Cardinal): Cardinal;
function LpcMaxResidualBps(Bps: Cardinal; Qlp: PInteger; Order: Cardinal;
  Shift: Integer): Cardinal;

implementation

{ branchless: the sign of predicted samples is random, so an 'if X < 0'
  here costs a mispredicted branch per sample }
function Sar32(X: Integer; N: Cardinal): Integer;
{$IFDEF FPC}
begin
  Result := SarLongint(X, N);
end;
{$ELSE}
var
  M: Integer;
begin
  M := -Integer(Cardinal(X) shr 31); { 0 or -1 }
  Result := Integer(Cardinal(X xor M) shr N) xor M;
end;
{$ENDIF}

function Sar64(X: Int64; N: Cardinal): Int64;
{$IFDEF FPC}
begin
  Result := SarInt64(X, N);
end;
{$ELSE}
var
  M: Int64;
begin
  M := -Int64(UInt64(X) shr 63); { 0 or -1 }
  Result := Int64(UInt64(X xor M) shr N) xor M;
end;
{$ENDIF}

function ILog2(V: Cardinal): Cardinal;
begin
  Result := 0;
  if V >= $10000 then begin V := V shr 16; Inc(Result, 16); end;
  if V >= $100 then begin V := V shr 8; Inc(Result, 8); end;
  if V >= $10 then begin V := V shr 4; Inc(Result, 4); end;
  if V >= $4 then begin V := V shr 2; Inc(Result, 2); end;
  if V >= $2 then Inc(Result);
end;

function ILog2_64(V: UInt64): Cardinal;
begin
  if (V shr 32) <> 0 then
    Result := ILog2(Cardinal(V shr 32)) + 32
  else
    Result := ILog2(Cardinal(V));
end;

function CountLeadingZeros64(V: UInt64): Cardinal;
begin
  Result := 63 - ILog2_64(V);
end;

function SILog2(V: Int64): Cardinal;
begin
  if V = 0 then
    Exit(0);
  if V = -1 then
    Exit(2);
  if V < 0 then
    V := -(V + 1);
  Result := ILog2_64(UInt64(V)) + 2;
end;

function LpcMaxPredictionValueBeforeShift(Bps: Cardinal; Qlp: PInteger;
  Order: Cardinal): UInt64;
var
  I: Cardinal;
  AbsSum: Cardinal;
begin
  AbsSum := 0;
  for I := 0 to Order - 1 do
    AbsSum := AbsSum + Cardinal(Abs(Qlp[I]));
  Result := (UInt64(1) shl (Bps - 1)) * AbsSum;
end;

function LpcMaxPredictionBeforeShiftBps(Bps: Cardinal; Qlp: PInteger;
  Order: Cardinal): Cardinal;
begin
  Result := SILog2(Int64(LpcMaxPredictionValueBeforeShift(Bps, Qlp, Order)));
end;

function LpcMaxResidualBps(Bps: Cardinal; Qlp: PInteger; Order: Cardinal;
  Shift: Integer): Cardinal;
var
  MaxAbs, AfterShift: UInt64;
begin
  MaxAbs := UInt64(1) shl (Bps - 1);
  AfterShift := UInt64(-Sar64(-Int64(LpcMaxPredictionValueBeforeShift(Bps,
    Qlp, Order)), Shift));
  Result := SILog2(Int64(MaxAbs + AfterShift));
end;

function CRC8(Data: PByte; Len: NativeInt): Byte;
var
  I: NativeInt;
begin
  Result := 0;
  for I := 0 to Len - 1 do
    Result := CRC8Table[Result xor Data[I]];
end;

function CRC16(Data: PByte; Len: NativeInt; Crc: Word): Word;
var
  I: NativeInt;
begin
  Result := Crc;
  for I := 0 to Len - 1 do
    Result := Word((Result shl 8) xor CRC16Table[(Result shr 8) xor Data[I]]);
end;

procedure InitTables;
var
  I, J: Integer;
  C8: Byte;
  C16: Word;
begin
  for I := 0 to 255 do
  begin
    C8 := I;
    for J := 0 to 7 do
      if (C8 and $80) <> 0 then
        C8 := Byte((C8 shl 1) xor $07)
      else
        C8 := Byte(C8 shl 1);
    CRC8Table[I] := C8;
    C16 := Word(I shl 8);
    for J := 0 to 7 do
      if (C16 and $8000) <> 0 then
        C16 := Word((C16 shl 1) xor $8005)
      else
        C16 := Word(C16 shl 1);
    CRC16Table[I] := C16;
  end;
end;

initialization

InitTables;

end.

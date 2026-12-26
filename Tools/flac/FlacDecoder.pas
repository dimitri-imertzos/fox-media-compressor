unit FlacDecoder;

{ Native Pascal FLAC decoder (no DLL).
  Decodes any valid native FLAC stream: all subframe types, RICE/RICE2
  residuals including escape partitions, wasted bits, left/right/mid-side
  decorrelation, 4..32 bits per sample (33-bit side channel), fixed or
  variable block size.  Metadata blocks are skipped, STREAMINFO is parsed.

  Unlike libFLAC (which reports bad frames through an error callback and
  carries on), this decoder stops and returns False on the first
  CRC mismatch or malformed frame - the safer choice inside an archiver. }

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}
{$POINTERMATH ON}
{$Q-}{$R-}

interface

uses
{$IFDEF FPC}
  SysUtils,
{$ELSE}
  System.SysUtils,
{$ENDIF}
  FlacCommon;

type
  TFlacStreamInfo = record
    MinBlockSize, MaxBlockSize: Cardinal;
    MinFrameSize, MaxFrameSize: Cardinal;
    SampleRate, Channels, BitsPerSample: Cardinal;
    TotalSamples: UInt64;
    MD5: array [0 .. 15] of Byte;
  end;

  TFlacFrameInfo = record
    BlockSize: Cardinal;
    SampleRate: Cardinal;
    Channels: Cardinal;
    ChannelAssignment: Cardinal;
    BitsPerSample: Cardinal;
    SampleNumber: UInt64; { first sample of the frame }
    FrameNumber: Cardinal; { only meaningful for fixed-blocksize streams }
  end;

  TFlacChannelBuffers = array [0 .. FLAC_MAX_CHANNELS - 1] of PInt32Array;

  { Return the number of bytes placed in Buffer (0 = end of stream). }
  TFlacDecoderReadEvent = function(var Buffer; Count: Integer): Integer of object;
  { Called once per decoded frame.  Buffers[c][0..BlockSize-1] hold the
    signed samples of channel c.  Return False to abort decoding. }
  TFlacDecoderWriteEvent = function(const Frame: TFlacFrameInfo;
    const Buffers: TFlacChannelBuffers): Boolean of object;

  EFlacDecode = class(Exception);

  TFlacDecoder = class
  private
    { bit reader }
    FData: PByte;
    FLen: NativeInt; { valid bytes at FData }
    FBitPos: NativeInt; { read position in bits from FData }
    FAnchor: NativeInt; { byte offset that must stay in the buffer }
    FEof: Boolean; { no more bytes can be obtained }
    FBuf: TBytes; { own buffer in streaming mode }
    FReader: TFlacDecoderReadEvent;
    FWriter: TFlacDecoderWriteEvent;
    { stream state }
    FStreamInfo: TFlacStreamInfo;
    FHasStreamInfo: Boolean;
    FFixedBlockSize: Cardinal;
    FFramesDecoded: Cardinal;
    FSamplesDecoded: UInt64;
    FLastError: string;
    FOutput: array [0 .. FLAC_MAX_CHANNELS - 1] of array of Integer;
    FSide64: array of Int64;
    FSideInUse: Boolean;
    FTemp: array of Integer;
    FFrame: TFlacFrameInfo;

    procedure Fail(const Msg: string);
    function Refill(BitsNeeded: NativeInt; Soft: Boolean = False): Boolean;
    procedure Ensure(Bits: NativeInt); inline;
    function ReadBits(N: Cardinal): Cardinal; { 0..32 }
    function ReadBits64(N: Cardinal): UInt64; { 0..64 }
    function ReadSigned(N: Cardinal): Integer; { 1..32 }
    function ReadSigned64(N: Cardinal): Int64; { 1..64 }
    function ReadUnary: Cardinal;
    procedure SkipBytes(Count: NativeInt);
    procedure ReadRiceBlock(Dest: PInteger; Count: Cardinal; Param: Cardinal);
    function ReadUTF8_32(var Value: Cardinal): Boolean;
    function ReadUTF8_64(var Value: UInt64): Boolean;

    procedure ReadMetadata;
    procedure ReadStreamInfo;
    function ReadFrame: Boolean; { False = clean end of stream }
    procedure ReadSubframe(Channel, Bps: Cardinal);
    procedure ReadResidual(Dest: PInteger; PredictorOrder, PartitionOrder: Cardinal;
      Extended: Boolean);
    procedure UndoChannelCoding;
    function Run: Boolean;
  public
    function DecodeStream(Reader: TFlacDecoderReadEvent;
      Writer: TFlacDecoderWriteEvent): Boolean;
    function DecodeMemory(Data: Pointer; Size: NativeInt;
      Writer: TFlacDecoderWriteEvent): Boolean;
    property StreamInfo: TFlacStreamInfo read FStreamInfo;
    property HasStreamInfo: Boolean read FHasStreamInfo;
    property SamplesDecoded: UInt64 read FSamplesDecoded;
    property LastError: string read FLastError;
  end;

implementation

{ ---------- helpers ---------- }

function LoadBE64(P: PByte): UInt64; inline;
begin
  Result := (UInt64(P[0]) shl 56) or (UInt64(P[1]) shl 48) or
    (UInt64(P[2]) shl 40) or (UInt64(P[3]) shl 32) or
    (UInt64(P[4]) shl 24) or (UInt64(P[5]) shl 16) or
    (UInt64(P[6]) shl 8) or UInt64(P[7]);
end;

{ ---------- bit reader ---------- }

procedure TFlacDecoder.Fail(const Msg: string);
begin
  raise EFlacDecode.Create(Msg);
end;

function TFlacDecoder.Refill(BitsNeeded: NativeInt; Soft: Boolean): Boolean;
var
  Keep, Got, Need: NativeInt;
begin
  { called when FBitPos + BitsNeeded > FLen * 8 }
  Result := True;
  while FBitPos + BitsNeeded > FLen * 8 do
  begin
    if FEof then
    begin
      if Soft then
        Exit(False);
      Fail('unexpected end of FLAC stream');
    end;
    { drop everything before the anchor / current byte }
    Keep := FBitPos shr 3;
    if FAnchor < Keep then
      Keep := FAnchor;
    if Keep > 0 then
    begin
      if FLen - Keep > 0 then
        Move(FBuf[Keep], FBuf[0], FLen - Keep);
      Dec(FLen, Keep);
      Dec(FBitPos, Keep * 8);
      Dec(FAnchor, Keep);
    end;
    Need := (FBitPos + BitsNeeded + 7) shr 3;
    if Need < FLen + 65536 then
      Need := FLen + 65536;
    if Length(FBuf) < Need then
      SetLength(FBuf, Need);
    FData := @FBuf[0];
    Got := FReader(FBuf[FLen], Length(FBuf) - FLen);
    if Got <= 0 then
      FEof := True
    else
      Inc(FLen, Got);
  end;
end;

procedure TFlacDecoder.Ensure(Bits: NativeInt);
begin
  if FBitPos + Bits > FLen * 8 then
    Refill(Bits);
end;

function TFlacDecoder.ReadBits(N: Cardinal): Cardinal;
var
  BytePos: NativeInt;
  W: UInt64;
  I: Cardinal;
begin
  if N = 0 then
    Exit(0);
  Ensure(N);
  BytePos := FBitPos shr 3;
  if BytePos + 8 <= FLen then
    W := LoadBE64(FData + BytePos)
  else
  begin
    W := 0;
    for I := 0 to 7 do
      if BytePos + I < FLen then
        W := W or (UInt64(FData[BytePos + I]) shl (56 - 8 * I));
  end;
  W := W shl (FBitPos and 7); { at least 57 valid bits now }
  Result := Cardinal(W shr (64 - N));
  Inc(FBitPos, N);
end;

function TFlacDecoder.ReadBits64(N: Cardinal): UInt64;
begin
  if N <= 32 then
    Result := ReadBits(N)
  else
  begin
    Result := UInt64(ReadBits(N - 32)) shl 32;
    Result := Result or ReadBits(32);
  end;
end;

function TFlacDecoder.ReadSigned(N: Cardinal): Integer;
var
  U: Cardinal;
begin
  U := ReadBits(N);
  if N < 32 then
    Result := Sar32(Integer(U shl (32 - N)), 32 - N)
  else
    Result := Integer(U);
end;

function TFlacDecoder.ReadSigned64(N: Cardinal): Int64;
var
  U: UInt64;
begin
  U := ReadBits64(N);
  if N < 64 then
    Result := Sar64(Int64(U shl (64 - N)), 64 - N)
  else
    Result := Int64(U);
end;

function TFlacDecoder.ReadUnary: Cardinal;
var
  BytePos: NativeInt;
  W: UInt64;
  Avail, Z: Cardinal;
begin
  Result := 0;
  while True do
  begin
    Ensure(1);
    BytePos := FBitPos shr 3;
    if BytePos + 8 <= FLen then
    begin
      W := LoadBE64(FData + BytePos) shl (FBitPos and 7);
      Avail := 64 - (FBitPos and 7);
      if W <> 0 then
      begin
        Z := CountLeadingZeros64(W); { Z < Avail since W only has valid bits }
        Inc(Result, Z);
        Inc(FBitPos, Z + 1);
        Exit;
      end;
      Inc(Result, Avail);
      Inc(FBitPos, Avail);
    end
    else
    begin
      if ReadBits(1) = 1 then
        Exit;
      Inc(Result);
    end;
  end;
end;

procedure TFlacDecoder.SkipBytes(Count: NativeInt);
var
  Step: NativeInt;
begin
  { byte aligned skip; anchor follows so big blocks don't pile up }
  while Count > 0 do
  begin
    Step := Count;
    if Step > 1 shl 20 then
      Step := 1 shl 20;
    FAnchor := FBitPos shr 3;
    Ensure(Step * 8);
    Inc(FBitPos, Step * 8);
    Dec(Count, Step);
  end;
end;

procedure TFlacDecoder.ReadRiceBlock(Dest: PInteger; Count: Cardinal;
  Param: Cardinal);
var
  I: Cardinal;
  BytePos: NativeInt;
  W: UInt64;
  Z, Msbs, Lsbs, X: Cardinal;
  Limit: Cardinal;
begin
  Limit := $FFFFFFFF shr Param;
  I := 0;
  while I < Count do
  begin
    BytePos := FBitPos shr 3;
    if BytePos + 8 <= FLen then
    begin
      W := LoadBE64(FData + BytePos) shl (FBitPos and 7);
      { 57+ valid bits; fast path if unary + stop bit + lsbs fit }
      if W <> 0 then
      begin
        Z := CountLeadingZeros64(W);
        if Z + 1 + Param <= 57 then
        begin
          if (Param > 0) and (Z > Limit) then
            Fail('invalid rice code');
          if Param > 0 then
            Lsbs := Cardinal((W shl (Z + 1)) shr (64 - Param))
          else
            Lsbs := 0;
          Inc(FBitPos, Z + 1 + Param);
          X := (Z shl Param) or Lsbs;
          Dest[I] := Integer(X shr 1) xor -Integer(X and 1);
          Inc(I);
          Continue;
        end;
      end;
    end;
    { slow path: long unary run or near the end of the buffer }
    Msbs := ReadUnary;
    if (Param > 0) and (Msbs > Limit) then
      Fail('invalid rice code');
    Lsbs := ReadBits(Param);
    X := (Msbs shl Param) or Lsbs;
    Dest[I] := Integer(X shr 1) xor -Integer(X and 1);
    Inc(I);
  end;
end;

function TFlacDecoder.ReadUTF8_32(var Value: Cardinal): Boolean;
var
  X, V: Cardinal;
  I: Integer;
begin
  Result := False;
  X := ReadBits(8);
  if (X and $80) = 0 then
  begin
    V := X;
    I := 0;
  end
  else if ((X and $C0) <> 0) and ((X and $20) = 0) then
  begin
    V := X and $1F;
    I := 1;
  end
  else if ((X and $E0) <> 0) and ((X and $10) = 0) then
  begin
    V := X and $0F;
    I := 2;
  end
  else if ((X and $F0) <> 0) and ((X and $08) = 0) then
  begin
    V := X and $07;
    I := 3;
  end
  else if ((X and $F8) <> 0) and ((X and $04) = 0) then
  begin
    V := X and $03;
    I := 4;
  end
  else if ((X and $FC) <> 0) and ((X and $02) = 0) then
  begin
    V := X and $01;
    I := 5;
  end
  else
    Exit;
  while I > 0 do
  begin
    X := ReadBits(8);
    if (X and $C0) <> $80 then
      Exit;
    V := (V shl 6) or (X and $3F);
    Dec(I);
  end;
  Value := V;
  Result := True;
end;

function TFlacDecoder.ReadUTF8_64(var Value: UInt64): Boolean;
var
  X: Cardinal;
  V: UInt64;
  I: Integer;
begin
  Result := False;
  X := ReadBits(8);
  if (X and $80) = 0 then
  begin
    V := X;
    I := 0;
  end
  else if ((X and $C0) <> 0) and ((X and $20) = 0) then
  begin
    V := X and $1F;
    I := 1;
  end
  else if ((X and $E0) <> 0) and ((X and $10) = 0) then
  begin
    V := X and $0F;
    I := 2;
  end
  else if ((X and $F0) <> 0) and ((X and $08) = 0) then
  begin
    V := X and $07;
    I := 3;
  end
  else if ((X and $F8) <> 0) and ((X and $04) = 0) then
  begin
    V := X and $03;
    I := 4;
  end
  else if ((X and $FC) <> 0) and ((X and $02) = 0) then
  begin
    V := X and $01;
    I := 5;
  end
  else if ((X and $FE) <> 0) and ((X and $01) = 0) then
  begin
    V := 0;
    I := 6;
  end
  else
    Exit;
  while I > 0 do
  begin
    X := ReadBits(8);
    if (X and $C0) <> $80 then
      Exit;
    V := (V shl 6) or (X and $3F);
    Dec(I);
  end;
  Value := V;
  Result := True;
end;

{ ---------- metadata ---------- }

procedure TFlacDecoder.ReadStreamInfo;
var
  I: Integer;
begin
  FStreamInfo.MinBlockSize := ReadBits(16);
  FStreamInfo.MaxBlockSize := ReadBits(16);
  FStreamInfo.MinFrameSize := ReadBits(24);
  FStreamInfo.MaxFrameSize := ReadBits(24);
  FStreamInfo.SampleRate := ReadBits(20);
  FStreamInfo.Channels := ReadBits(3) + 1;
  FStreamInfo.BitsPerSample := ReadBits(5) + 1;
  FStreamInfo.TotalSamples := ReadBits64(36);
  for I := 0 to 15 do
    FStreamInfo.MD5[I] := ReadBits(8);
  FHasStreamInfo := True;
end;

procedure TFlacDecoder.ReadMetadata;
var
  IsLast: Boolean;
  BlockType, Len: Cardinal;
begin
  if (ReadBits(8) <> Ord('f')) or (ReadBits(8) <> Ord('L')) or
    (ReadBits(8) <> Ord('a')) or (ReadBits(8) <> Ord('C')) then
    Fail('not a FLAC stream');
  repeat
    FAnchor := FBitPos shr 3;
    IsLast := ReadBits(1) = 1;
    BlockType := ReadBits(7);
    Len := ReadBits(24);
    if (BlockType = METADATA_TYPE_STREAMINFO) and (Len = 34) and
      not FHasStreamInfo then
      ReadStreamInfo
    else if BlockType = 127 then
      Fail('invalid metadata block type')
    else
      SkipBytes(Len);
  until IsLast;
end;

{ ---------- frames ---------- }

procedure TFlacDecoder.ReadResidual(Dest: PInteger; PredictorOrder,
  PartitionOrder: Cardinal; Extended: Boolean);
var
  Partitions, PartitionSamples, Partition, N, Param, RawBits: Cardinal;
  I: Integer;
  PLen, PEsc: Cardinal;
begin
  Partitions := 1 shl PartitionOrder;
  PartitionSamples := FFrame.BlockSize shr PartitionOrder;
  if Extended then
  begin
    PLen := RICE2_PARAMETER_LEN;
    PEsc := RICE2_ESCAPE_PARAMETER;
  end
  else
  begin
    PLen := RICE_PARAMETER_LEN;
    PEsc := RICE_ESCAPE_PARAMETER;
  end;
  for Partition := 0 to Partitions - 1 do
  begin
    if Partition = 0 then
      N := PartitionSamples - PredictorOrder
    else
      N := PartitionSamples;
    Param := ReadBits(PLen);
    if Param < PEsc then
      ReadRiceBlock(Dest, N, Param)
    else
    begin
      RawBits := ReadBits(RICE_RAW_LEN);
      if RawBits = 0 then
      begin
        for I := 0 to Integer(N) - 1 do
          Dest[I] := 0;
      end
      else
        for I := 0 to Integer(N) - 1 do
          Dest[I] := ReadSigned(RawBits);
    end;
    Inc(Dest, N);
  end;
end;

procedure RestoreFixed32(Data: PInteger; Len, Order: Cardinal);
var
  I: Integer;
begin
  { residual is already in Data[0..Len-1]; history at negative indices }
  case Order of
    1:
      for I := 0 to Integer(Len) - 1 do
        Data[I] := Data[I] + Data[I - 1];
    2:
      for I := 0 to Integer(Len) - 1 do
        Data[I] := Data[I] + 2 * Data[I - 1] - Data[I - 2];
    3:
      for I := 0 to Integer(Len) - 1 do
        Data[I] := Data[I] + 3 * Data[I - 1] - 3 * Data[I - 2] + Data[I - 3];
    4:
      for I := 0 to Integer(Len) - 1 do
        Data[I] := Data[I] + 4 * Data[I - 1] - 6 * Data[I - 2] + 4 *
          Data[I - 3] - Data[I - 4];
  end;
end;

procedure RestoreFixedWide(Data: PInteger; Len, Order: Cardinal);
var
  I: Integer;
begin
  case Order of
    1:
      for I := 0 to Integer(Len) - 1 do
        Data[I] := Integer(Int64(Data[I]) + Data[I - 1]);
    2:
      for I := 0 to Integer(Len) - 1 do
        Data[I] := Integer(Int64(Data[I]) + 2 * Int64(Data[I - 1]) -
          Data[I - 2]);
    3:
      for I := 0 to Integer(Len) - 1 do
        Data[I] := Integer(Int64(Data[I]) + 3 * Int64(Data[I - 1]) - 3 *
          Int64(Data[I - 2]) + Data[I - 3]);
    4:
      for I := 0 to Integer(Len) - 1 do
        Data[I] := Integer(Int64(Data[I]) + 4 * Int64(Data[I - 1]) - 6 *
          Int64(Data[I - 2]) + 4 * Int64(Data[I - 3]) - Data[I - 4]);
  end;
end;

procedure RestoreFixed33(Res: PInteger; Data: PInt64; Len, Order: Cardinal);
var
  I: Integer;
begin
  case Order of
    0:
      for I := 0 to Integer(Len) - 1 do
        Data[I] := Res[I];
    1:
      for I := 0 to Integer(Len) - 1 do
        Data[I] := Res[I] + Data[I - 1];
    2:
      for I := 0 to Integer(Len) - 1 do
        Data[I] := Res[I] + 2 * Data[I - 1] - Data[I - 2];
    3:
      for I := 0 to Integer(Len) - 1 do
        Data[I] := Res[I] + 3 * Data[I - 1] - 3 * Data[I - 2] + Data[I - 3];
    4:
      for I := 0 to Integer(Len) - 1 do
        Data[I] := Res[I] + 4 * Data[I - 1] - 6 * Data[I - 2] + 4 * Data[I - 3]
          - Data[I - 4];
  end;
end;

procedure RestoreLpc32(Data: PInteger; Len: Cardinal; Qlp: PInteger;
  Order: Cardinal; Shift: Integer);
var
  I, J: Integer;
  Sum: Integer;
  H: PInteger;
begin
  for I := 0 to Integer(Len) - 1 do
  begin
    Sum := 0;
    H := Data + I;
    for J := 0 to Integer(Order) - 1 do
      Sum := Sum + Qlp[J] * H[-1 - J];
    Data[I] := Data[I] + Sar32(Sum, Shift);
  end;
end;

procedure RestoreLpcWide(Data: PInteger; Len: Cardinal; Qlp: PInteger;
  Order: Cardinal; Shift: Integer);
var
  I, J: Integer;
  Sum: Int64;
  H: PInteger;
begin
  for I := 0 to Integer(Len) - 1 do
  begin
    Sum := 0;
    H := Data + I;
    for J := 0 to Integer(Order) - 1 do
      Sum := Sum + Int64(Qlp[J]) * H[-1 - J];
    Data[I] := Integer(Data[I] + Sar64(Sum, Shift));
  end;
end;

procedure RestoreLpc33(Res: PInteger; Data: PInt64; Len: Cardinal; Qlp: PInteger;
  Order: Cardinal; Shift: Integer);
var
  I, J: Integer;
  Sum: Int64;
  H: PInt64;
begin
  for I := 0 to Integer(Len) - 1 do
  begin
    Sum := 0;
    H := Data + I;
    for J := 0 to Integer(Order) - 1 do
      Sum := Sum + Int64(Qlp[J]) * H[-1 - J];
    Data[I] := Res[I] + Sar64(Sum, Shift);
  end;
end;

procedure TFlacDecoder.ReadSubframe(Channel, Bps: Cardinal);
var
  X, Wasted, Order, Precision, PartitionOrder, EcmType: Cardinal;
  I: Integer;
  Shift: Integer;
  Out32: PInteger;
  V64: Int64;
  Qlp: array [0 .. FLAC_MAX_LPC_ORDER - 1] of Integer;
  Bs: Cardinal;
begin
  Bs := FFrame.BlockSize;
  Out32 := @FOutput[Channel][0];
  X := ReadBits(8);
  Wasted := 0;
  if (X and 1) <> 0 then
  begin
    Wasted := ReadUnary + 1;
    if Wasted >= Bps then
      Fail('invalid wasted bits');
    Dec(Bps, Wasted);
  end;
  X := X and $FE;
  if (X and $80) <> 0 then
    Fail('lost sync (subframe padding)');

  if X = 0 then
  begin { CONSTANT }
    V64 := ReadSigned64(Bps);
    if Bps <= 32 then
      for I := 0 to Integer(Bs) - 1 do
        Out32[I] := Integer(V64)
    else
    begin
      FSideInUse := True;
      for I := 0 to Integer(Bs) - 1 do
        FSide64[I] := V64;
    end;
  end
  else if X = 2 then
  begin { VERBATIM }
    if Bps < 33 then
      for I := 0 to Integer(Bs) - 1 do
        Out32[I] := ReadSigned(Bps)
    else
    begin
      FSideInUse := True;
      for I := 0 to Integer(Bs) - 1 do
        FSide64[I] := ReadSigned64(Bps);
    end;
  end
  else if (X < 16) or ((X > 24) and (X < 64)) then
    Fail('reserved subframe type')
  else
  begin { FIXED or LPC }
    if X <= 24 then
      Order := (X shr 1) and 7
    else
      Order := ((X shr 1) and 31) + 1;
    if Bs <= Order then
      Fail('predictor order exceeds block size');
    { warm-up }
    if Bps <= 32 then
    begin
      for I := 0 to Integer(Order) - 1 do
        Out32[I] := ReadSigned(Bps);
    end
    else
    begin
      FSideInUse := True;
      for I := 0 to Integer(Order) - 1 do
        FSide64[I] := ReadSigned64(Bps);
    end;
    Precision := 0;
    Shift := 0;
    if X >= 64 then
    begin
      Precision := ReadBits(QLP_COEFF_PRECISION_LEN);
      if Precision = 15 then
        Fail('invalid qlp precision');
      Inc(Precision);
      Shift := ReadSigned(QLP_SHIFT_LEN);
      if Shift < 0 then
        Fail('negative qlp shift');
      for I := 0 to Integer(Order) - 1 do
        Qlp[I] := ReadSigned(Precision);
    end;
    EcmType := ReadBits(ENTROPY_TYPE_LEN);
    if EcmType > 1 then
      Fail('reserved residual coding method');
    PartitionOrder := ReadBits(RICE_ORDER_LEN);
    if ((Bs shr PartitionOrder) < Order) or
      ((Bs and ((Cardinal(1) shl PartitionOrder) - 1)) <> 0) then
      Fail('invalid partition order');
    if Bps <= 32 then
    begin
      ReadResidual(Out32 + Order, Order, PartitionOrder, EcmType = 1);
      if X <= 24 then
      begin
        if Order > 0 then
          if Bps + Order <= 32 then
            RestoreFixed32(Out32 + Order, Bs - Order, Order)
          else
            RestoreFixedWide(Out32 + Order, Bs - Order, Order);
      end
      else
      begin
        if (LpcMaxResidualBps(Bps, @Qlp[0], Order, Shift) <= 32) and
          (LpcMaxPredictionBeforeShiftBps(Bps, @Qlp[0], Order) <= 32) then
          RestoreLpc32(Out32 + Order, Bs - Order, @Qlp[0], Order, Shift)
        else
          RestoreLpcWide(Out32 + Order, Bs - Order, @Qlp[0], Order, Shift);
      end;
    end
    else
    begin
      ReadResidual(@FTemp[0], Order, PartitionOrder, EcmType = 1);
      if X <= 24 then
        RestoreFixed33(@FTemp[0], @FSide64[Order], Bs - Order, Order)
      else
        RestoreLpc33(@FTemp[0], @FSide64[Order], Bs - Order, @Qlp[0], Order,
          Shift);
    end;
  end;

  if Wasted > 0 then
  begin
    if Bps + Wasted < 33 then
    begin
      for I := 0 to Integer(Bs) - 1 do
        Out32[I] := Integer(Cardinal(Out32[I]) shl Wasted);
    end
    else
    begin
      FSideInUse := True;
      for I := 0 to Integer(Bs) - 1 do
        FSide64[I] := Int64(UInt64(Int64(Out32[I])) shl Wasted);
    end;
  end;
end;

procedure TFlacDecoder.UndoChannelCoding;
var
  I: Integer;
  L, R: PInteger;
  Mid, Side: Integer;
  Mid64: Int64;
begin
  L := @FOutput[0][0];
  R := @FOutput[1][0];
  case FFrame.ChannelAssignment of
    CHANNEL_ASSIGNMENT_LEFT_SIDE:
      if FSideInUse then
        for I := 0 to Integer(FFrame.BlockSize) - 1 do
          R[I] := Integer(L[I] - FSide64[I])
      else
        for I := 0 to Integer(FFrame.BlockSize) - 1 do
          R[I] := L[I] - R[I];
    CHANNEL_ASSIGNMENT_RIGHT_SIDE:
      if FSideInUse then
        for I := 0 to Integer(FFrame.BlockSize) - 1 do
          L[I] := Integer(R[I] + FSide64[I])
      else
        for I := 0 to Integer(FFrame.BlockSize) - 1 do
          L[I] := L[I] + R[I];
    CHANNEL_ASSIGNMENT_MID_SIDE:
      if FSideInUse then
        for I := 0 to Integer(FFrame.BlockSize) - 1 do
        begin
          Mid64 := Int64(UInt64(Int64(L[I])) shl 1) or (FSide64[I] and 1);
          L[I] := Integer(Sar64(Mid64 + FSide64[I], 1));
          R[I] := Integer(Sar64(Mid64 - FSide64[I], 1));
        end
      else
        for I := 0 to Integer(FFrame.BlockSize) - 1 do
        begin
          Mid := L[I];
          Side := R[I];
          Mid := Integer(Cardinal(Mid) shl 1) or (Side and 1);
          L[I] := Sar32(Mid + Side, 1);
          R[I] := Sar32(Mid - Side, 1);
        end;
  end;
end;

function TFlacDecoder.ReadFrame: Boolean;
var
  Hdr: array [0 .. 15] of Byte;
  HdrLen: Integer;
  B, X, BlockHint, RateHint, Ch, Bps, Lo, Crc: Cardinal;
  Num32: Cardinal;
  Num64: UInt64;
  Bufs: TFlacChannelBuffers;
  I, Shiftbits: Integer;
  LowLim, HighLim: Integer;
  VariableBlocking: Boolean;
begin
  Result := False;
  { clean end of stream? }
  FAnchor := FBitPos shr 3;
  if (FBitPos + 8 > FLen * 8) and not Refill(8, True) then
    Exit;

  FAnchor := FBitPos shr 3; { frame start; kept valid across refills }
  HdrLen := 0;
  for I := 0 to 3 do
  begin
    Hdr[HdrLen] := ReadBits(8);
    Inc(HdrLen);
  end;
  if (Hdr[0] <> $FF) or ((Hdr[1] and $FC) <> $F8) then
    Fail('lost frame sync');
  if (Hdr[1] and $02) <> 0 then
    Fail('reserved bit set in frame header');
  if (Hdr[2] = $FF) or (Hdr[3] = $FF) then
    Fail('bad frame header');
  VariableBlocking := (Hdr[1] and $01) <> 0;

  BlockHint := 0;
  B := Hdr[2] shr 4;
  case B of
    0:
      Fail('reserved block size');
    1:
      FFrame.BlockSize := 192;
    2 .. 5:
      FFrame.BlockSize := 576 shl (B - 2);
    6, 7:
      BlockHint := B;
  else
    FFrame.BlockSize := 256 shl (B - 8);
  end;

  RateHint := 0;
  B := Hdr[2] and $0F;
  case B of
    0:
      if FHasStreamInfo then
        FFrame.SampleRate := FStreamInfo.SampleRate
      else
        Fail('sample rate requires STREAMINFO');
    1: FFrame.SampleRate := 88200;
    2: FFrame.SampleRate := 176400;
    3: FFrame.SampleRate := 192000;
    4: FFrame.SampleRate := 8000;
    5: FFrame.SampleRate := 16000;
    6: FFrame.SampleRate := 22050;
    7: FFrame.SampleRate := 24000;
    8: FFrame.SampleRate := 32000;
    9: FFrame.SampleRate := 44100;
    10: FFrame.SampleRate := 48000;
    11: FFrame.SampleRate := 96000;
    12, 13, 14:
      RateHint := B;
  else
    Fail('invalid sample rate code');
  end;

  X := Hdr[3] shr 4;
  if (X and 8) <> 0 then
  begin
    FFrame.Channels := 2;
    case X and 7 of
      0: FFrame.ChannelAssignment := CHANNEL_ASSIGNMENT_LEFT_SIDE;
      1: FFrame.ChannelAssignment := CHANNEL_ASSIGNMENT_RIGHT_SIDE;
      2: FFrame.ChannelAssignment := CHANNEL_ASSIGNMENT_MID_SIDE;
    else
      Fail('reserved channel assignment');
    end;
  end
  else
  begin
    FFrame.Channels := X + 1;
    FFrame.ChannelAssignment := CHANNEL_ASSIGNMENT_INDEPENDENT;
  end;

  case (Hdr[3] and $0E) shr 1 of
    0:
      if FHasStreamInfo then
        FFrame.BitsPerSample := FStreamInfo.BitsPerSample
      else
        Fail('bits per sample requires STREAMINFO');
    1: FFrame.BitsPerSample := 8;
    2: FFrame.BitsPerSample := 12;
    4: FFrame.BitsPerSample := 16;
    5: FFrame.BitsPerSample := 20;
    6: FFrame.BitsPerSample := 24;
    7: FFrame.BitsPerSample := 32;
  else
    Fail('reserved bits per sample');
  end;
  if (Hdr[3] and $01) <> 0 then
    Fail('reserved bit set in frame header');

  if VariableBlocking or (FHasStreamInfo and
    (FStreamInfo.MinBlockSize <> FStreamInfo.MaxBlockSize)) then
  begin
    if not ReadUTF8_64(Num64) then
      Fail('bad sample number');
    VariableBlocking := True;
    FFrame.SampleNumber := Num64;
    FFrame.FrameNumber := 0;
  end
  else
  begin
    if not ReadUTF8_32(Num32) then
      Fail('bad frame number');
    FFrame.FrameNumber := Num32;
  end;

  if BlockHint <> 0 then
  begin
    Lo := ReadBits(8);
    if BlockHint = 7 then
      Lo := (Lo shl 8) or ReadBits(8);
    FFrame.BlockSize := Lo + 1;
    if FFrame.BlockSize > 65535 then
      Fail('invalid block size');
  end;
  if RateHint <> 0 then
  begin
    Lo := ReadBits(8);
    if RateHint <> 12 then
      Lo := (Lo shl 8) or ReadBits(8);
    case RateHint of
      12: FFrame.SampleRate := Lo * 1000;
      13: FFrame.SampleRate := Lo;
    else
      FFrame.SampleRate := Lo * 10;
    end;
  end;

  { header CRC-8 over all header bytes read so far }
  Crc := ReadBits(8);
  if CRC8(FData + FAnchor, (FBitPos shr 3) - 1 - FAnchor) <> Crc then
    Fail('frame header CRC mismatch');

  if not VariableBlocking then
  begin
    if FFixedBlockSize <> 0 then
      FFrame.SampleNumber := UInt64(FFixedBlockSize) * FFrame.FrameNumber
    else if FHasStreamInfo then
      FFrame.SampleNumber := UInt64(FStreamInfo.MinBlockSize) *
        FFrame.FrameNumber
    else
      FFrame.SampleNumber := UInt64(FFrame.BlockSize) * FFrame.FrameNumber;
  end;

  { buffers }
  if Length(FOutput[0]) < Integer(FFrame.BlockSize) then
  begin
    for I := 0 to FLAC_MAX_CHANNELS - 1 do
      SetLength(FOutput[I], FFrame.BlockSize);
    SetLength(FSide64, FFrame.BlockSize);
    SetLength(FTemp, FFrame.BlockSize);
  end;
  FSideInUse := False;

  for Ch := 0 to FFrame.Channels - 1 do
  begin
    Bps := FFrame.BitsPerSample;
    case FFrame.ChannelAssignment of
      CHANNEL_ASSIGNMENT_LEFT_SIDE, CHANNEL_ASSIGNMENT_MID_SIDE:
        if Ch = 1 then
          Inc(Bps);
      CHANNEL_ASSIGNMENT_RIGHT_SIDE:
        if Ch = 0 then
          Inc(Bps);
    end;
    ReadSubframe(Ch, Bps);
  end;

  { zero padding to byte boundary }
  if (FBitPos and 7) <> 0 then
    if ReadBits(8 - (FBitPos and 7)) <> 0 then
      Fail('non-zero frame padding');

  Lo := CRC16(FData + FAnchor, (FBitPos shr 3) - FAnchor);
  if ReadBits(16) <> Lo then
    Fail('frame CRC mismatch');

  UndoChannelCoding;

  { decoded samples must fit the declared bits per sample }
  Shiftbits := 32 - Integer(FFrame.BitsPerSample);
  LowLim := Sar32(Low(Integer), Shiftbits);
  HighLim := High(Integer) shr Shiftbits;
  for Ch := 0 to FFrame.Channels - 1 do
    for I := 0 to Integer(FFrame.BlockSize) - 1 do
      if (FOutput[Ch][I] < LowLim) or (FOutput[Ch][I] > HighLim) then
        Fail('decoded sample out of range');

  if (not VariableBlocking) and (FFixedBlockSize = 0) and
    (FFrame.FrameNumber = 0) then
    FFixedBlockSize := FFrame.BlockSize;

  Inc(FFramesDecoded);
  Inc(FSamplesDecoded, FFrame.BlockSize);
  FAnchor := FBitPos shr 3;

  if Assigned(FWriter) then
  begin
    for I := 0 to FLAC_MAX_CHANNELS - 1 do
      if I < Integer(FFrame.Channels) then
        Bufs[I] := @FOutput[I][0]
      else
        Bufs[I] := nil;
    if not FWriter(FFrame, Bufs) then
      Fail('decoding aborted by write callback');
  end;
  Result := True;
end;

function TFlacDecoder.Run: Boolean;
begin
  FHasStreamInfo := False;
  FFixedBlockSize := 0;
  FFramesDecoded := 0;
  FSamplesDecoded := 0;
  FLastError := '';
  FAnchor := 0;
  FBitPos := 0;
  try
    ReadMetadata;
    while ReadFrame do
      ;
    Result := True;
  except
    on E: EFlacDecode do
    begin
      FLastError := E.Message;
      Result := False;
    end;
    on E: Exception do
    begin
      FLastError := E.ClassName + ': ' + E.Message;
      Result := False;
    end;
  end;
end;

function TFlacDecoder.DecodeStream(Reader: TFlacDecoderReadEvent;
  Writer: TFlacDecoderWriteEvent): Boolean;
begin
  FReader := Reader;
  FWriter := Writer;
  SetLength(FBuf, 65536);
  FData := @FBuf[0];
  FLen := 0;
  FEof := False;
  Result := Run;
  FReader := nil;
  SetLength(FBuf, 0);
end;

function TFlacDecoder.DecodeMemory(Data: Pointer; Size: NativeInt;
  Writer: TFlacDecoderWriteEvent): Boolean;
begin
  FReader := nil;
  FWriter := Writer;
  FData := Data;
  FLen := Size;
  FEof := True;
  Result := Run;
end;

end.

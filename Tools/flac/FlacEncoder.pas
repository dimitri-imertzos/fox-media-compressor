unit FlacEncoder;

{ Native Pascal FLAC encoder (no DLL).
  A faithful port of the libFLAC 1.5.0 stream encoder for compression
  levels 0..8: same window functions, autocorrelation, Levinson-Durbin
  recursion, coefficient quantisation, order guessing, Rice parameter
  estimation and partition search, same STREAMINFO/VORBIS_COMMENT header.

  Exactness: output is byte-identical to libFLAC 1.5.0 built with strict
  IEEE floating point and a correctly rounded cosf (verified on Win32-style
  x87 and on SSE2).  Release builds of libFLAC are compiled with
  -fassociative-math / /fp:fast and use the C runtime's cosf, so their
  output varies slightly between compilers and CPUs; against such a build
  expect a few frames per file to differ (sizes within ~0.05%).  Both are
  equally valid FLAC and decode to the same samples.

  Not ported (never used by levels 0..8): exhaustive model search, qlp
  precision search, escape coding, custom apodization strings, seek
  tables, user metadata, Ogg, multithreading, MD5 (libFLAC can only
  store the MD5 when it gets a seek callback, which this usage lacks). }

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}
{$POINTERMATH ON}
{$Q-}{$R-}
{$IFNDEF FPC}
  {$IFDEF CPUX64}
    { evaluate Single expressions in single precision, as C does }
    {$EXCESSPRECISION OFF}
  {$ENDIF}
{$ENDIF}

interface

uses
{$IFDEF FPC}
  SysUtils,
{$ELSE}
  System.SysUtils,
{$ENDIF}
  FlacCommon;

type
  { Bytes = size of Buffer.  Samples = 0 for metadata, else block size.
    Return False to abort encoding. }
  TFlacEncoderWriteEvent = function(const Buffer; Bytes: NativeInt;
    Samples, CurrentFrame: Cardinal): Boolean of object;

  TRiceContents = record
    Params: array of Cardinal;
  end;

  PRiceContents = ^TRiceContents;

  TSubframeType = (sfConstant, sfVerbatim, sfFixed, sfLpc);

  TEncSubframe = record
    SType: TSubframeType;
    WastedBits: Cardinal;
    ConstValue: Int64;
    Verb32: PInteger;
    Verb64: PInt64;
    VerbIs64: Boolean;
    Order: Cardinal;
    Warmup: array [0 .. FLAC_MAX_LPC_ORDER - 1] of Int64;
    QlpPrecision: Cardinal;
    QuantLevel: Integer;
    Qlp: array [0 .. FLAC_MAX_LPC_ORDER - 1] of Integer;
    Rice2: Boolean;
    PartitionOrder: Cardinal;
    Contents: PRiceContents;
    Residual: PInteger;
  end;

  PEncSubframe = ^TEncSubframe;
  TSubframePair = array [0 .. 1] of TEncSubframe;
  PSubframePair = ^TSubframePair;
  TRicePair = array [0 .. 1] of TRiceContents;
  PRicePair = ^TRicePair;
  TIntBuf = array of Integer;
  TResPair = array [0 .. 1] of TIntBuf;
  PResPair = ^TResPair;

  TApodizationType = (apTukey, apSubdivideTukey);

  TApodization = record
    AType: TApodizationType;
    P: Single;
    Parts: Integer;
  end;

  TFlacBitWriter = class
  private
    FBuf: TBytes;
    FBytes: NativeInt;
    FAcc: UInt64;
    FBits: Cardinal;
    procedure Grow(Extra: NativeInt);
  public
    constructor Create;
    procedure Clear;
    procedure WriteBits(Value: Cardinal; N: Cardinal); inline; { N <= 32 }
    procedure WriteBits64(Value: UInt64; N: Cardinal); { N <= 64 }
    procedure WriteZeroes(N: Cardinal);
    procedure WriteUnary(Value: Cardinal);
    procedure WriteRawInt32(Value: Integer; N: Cardinal);
    procedure WriteRawInt64(Value: Int64; N: Cardinal);
    procedure WriteLE32(Value: Cardinal);
    procedure WriteBytes(P: PByte; Count: NativeInt);
    procedure WriteRiceSignedBlock(Vals: PInteger; Count, Param: Cardinal);
    procedure WriteUTF8_32(Value: Cardinal);
    procedure ZeroPadToByte;
    procedure FlushBytes; { move whole bytes out of the accumulator }
    function ByteAligned: Boolean;
    property Data: TBytes read FBuf;
    property ByteCount: NativeInt read FBytes;
  end;

  TFlacEncoder = class
  private
    { configuration }
    FChannels, FBitsPerSample, FSampleRate: Cardinal;
    FLevel: Cardinal;
    FBlockSizeCfg: Cardinal;
    FStreamableSubset: Boolean;
    FTotalSamplesEstimate: UInt64;
    { derived settings }
    FBlockSize: Cardinal;
    FDoMidSide, FLooseMidSide: Boolean;
    FMaxLpcOrder, FQlpPrecision: Cardinal;
    FMinPartOrder, FMaxPartOrder: Cardinal;
    FApod: array of TApodization;
    { state }
    FInitialized, FFailed: Boolean;
    FLastError: string;
    FWriter: TFlacEncoderWriteEvent;
    FCurrentSample, FCurrentFrame: Cardinal;
    FInputCapacity: Cardinal;
    FBW: TFlacBitWriter;
    { buffers }
    FSignal: array [0 .. FLAC_MAX_CHANNELS - 1] of TIntBuf;
    FSignalMS: array [0 .. 1] of TIntBuf;
    FSignal33: array of Int64;
    FWindows: array of array of Single;
    FWindowed: array of Single;
    FResidual: array [0 .. FLAC_MAX_CHANNELS - 1] of TResPair;
    FResidualMS: array [0 .. 1] of TResPair;
    FSub: array [0 .. FLAC_MAX_CHANNELS - 1] of TSubframePair;
    FSubMS: array [0 .. 1] of TSubframePair;
    FRice: array [0 .. FLAC_MAX_CHANNELS - 1] of TRicePair;
    FRiceMS: array [0 .. 1] of TRicePair;
    FRiceExtra: TRicePair;
    FAbsSums: array of UInt64;
    FLpCoeff: array [0 .. FLAC_MAX_LPC_ORDER - 1, 0 .. FLAC_MAX_LPC_ORDER - 1] of Single;
    FSubBps: array [0 .. FLAC_MAX_CHANNELS - 1] of Cardinal;
    FSubBpsMS: array [0 .. 1] of Cardinal;
    FBest: array [0 .. FLAC_MAX_CHANNELS - 1] of Cardinal;
    FBestMS: array [0 .. 1] of Cardinal;
    FBestBits: array [0 .. FLAC_MAX_CHANNELS - 1] of Cardinal;
    FBestBitsMS: array [0 .. 1] of Cardinal;

    procedure SetError(const Msg: string);
    procedure ApplyLevel;
    procedure ResizeBuffers(NewBlockSize: Cardinal);
    function WriteBitBuffer(Samples: Cardinal): Boolean;
    procedure WriteMetadata;
    function ProcessFrame: Boolean;
    procedure ProcessSubframes;
    procedure ProcessSubframe(MinPO, MaxPO, SubBps: Cardinal; Sig32: PInteger;
      Sig64: PInt64; Subs: PSubframePair; Rice: PRicePair; Res: PResPair;
      out BestIdx, BestBits: Cardinal);
    function EvaluateFixed(Sig32: PInteger; Sig64: PInt64; Residual: PInteger;
      BlockSize, SubBps, Order, RiceLimit, MinPO, MaxPO: Cardinal;
      Sub: PEncSubframe; Rice: PRiceContents): Cardinal;
    function EvaluateLpc(Sig32: PInteger; Sig64: PInt64; Residual: PInteger;
      LpCoeff: PSingle; BlockSize, SubBps, Order, Precision, RiceLimit, MinPO,
      MaxPO: Cardinal; Sub: PEncSubframe; Rice: PRiceContents): Cardinal;
    function FindBestPartitionOrder(Residual: PInteger; ResidualSamples,
      PredictorOrder, RiceLimit, MinPO, MaxPO, Bps: Cardinal;
      Sub: PEncSubframe): Cardinal;
    procedure AddSubframe(BlockSize, SubBps: Cardinal; Sub: PEncSubframe);
    procedure AddFrameHeader(ChannelAssignment: Cardinal);
  public
    constructor Create;
    destructor Destroy; override;
    { Validates settings and writes the stream header (fLaC, STREAMINFO,
      VORBIS_COMMENT) through Writer.  False = invalid settings. }
    function Init(Writer: TFlacEncoderWriteEvent): Boolean;
    { Samples = sample frames; Buffer holds Samples*Channels interleaved
      values, each within the signed range of BitsPerSample. }
    function ProcessInterleaved(Buffer: PInteger; Samples: Cardinal): Boolean;
    { Encodes the last (partial) block.  The encoder can't be reused. }
    function Finish: Boolean;

    property Channels: Cardinal read FChannels write FChannels;
    property BitsPerSample: Cardinal read FBitsPerSample write FBitsPerSample;
    property SampleRate: Cardinal read FSampleRate write FSampleRate;
    { 0..8, values above 8 are treated as 8 (libFLAC default is 5) }
    property CompressionLevel: Cardinal read FLevel write FLevel;
    { 0 = libFLAC default (4096, or 1152 for levels 0-2) }
    property BlockSize: Cardinal read FBlockSizeCfg write FBlockSizeCfg;
    property StreamableSubset: Boolean read FStreamableSubset write FStreamableSubset;
    property TotalSamplesEstimate: UInt64 read FTotalSamplesEstimate
      write FTotalSamplesEstimate;
    property LastError: string read FLastError;
  end;

implementation

{$IFNDEF FPC}
uses
  System.Math;
{$ELSE}
uses
  Math;
{$ENDIF}


const
  M_PI: Double = 3.14159265358979323846;
  M_LN2: Double = 0.69314718055994530942;
  OVERREAD = 1;

type
  TCompressionLevel = record
    MidSide, Loose: Boolean;
    MaxLpcOrder: Cardinal;
    MaxPartitionOrder: Cardinal;
    Apod: TApodizationType;
    Parts: Integer;
  end;

const
  { min partition order, qlp precision, escape/exhaustive/qlp search and
    rice search distance are 0/false for every level }
  CompressionLevels: array [0 .. 8] of TCompressionLevel = (
    (MidSide: False; Loose: False; MaxLpcOrder: 0; MaxPartitionOrder: 3; Apod: apTukey; Parts: 0),
    (MidSide: True; Loose: True; MaxLpcOrder: 0; MaxPartitionOrder: 3; Apod: apTukey; Parts: 0),
    (MidSide: True; Loose: False; MaxLpcOrder: 0; MaxPartitionOrder: 3; Apod: apTukey; Parts: 0),
    (MidSide: False; Loose: False; MaxLpcOrder: 6; MaxPartitionOrder: 4; Apod: apTukey; Parts: 0),
    (MidSide: True; Loose: True; MaxLpcOrder: 8; MaxPartitionOrder: 4; Apod: apTukey; Parts: 0),
    (MidSide: True; Loose: False; MaxLpcOrder: 8; MaxPartitionOrder: 5; Apod: apTukey; Parts: 0),
    (MidSide: True; Loose: False; MaxLpcOrder: 8; MaxPartitionOrder: 6; Apod: apSubdivideTukey; Parts: 2),
    (MidSide: True; Loose: False; MaxLpcOrder: 12; MaxPartitionOrder: 6; Apod: apSubdivideTukey; Parts: 2),
    (MidSide: True; Loose: False; MaxLpcOrder: 12; MaxPartitionOrder: 6; Apod: apSubdivideTukey; Parts: 3));

{ ========================================================================
  floating point helpers - written so Delphi Win32 (x87), Win64 (SSE) and
  FPC give the same results as the C code compiled for SSE2
  ======================================================================== }

{$IF defined(CPUX86) or defined(CPU386) or defined(CPUI386)}
  {$DEFINE FLAC_X87}
{$IFEND}

type
  { Puts the FPU into the state libFLAC's C code assumes - round to
    nearest, all exceptions masked, and on x87 (Delphi Win32) every
    operation rounded to double instead of 64-bit extended - and restores
    the caller's state afterwards.  FPU state is per thread. }
  TFpuGuard = record
    OldMask: TFPUExceptionMask;
    OldRound: TFPURoundingMode;
{$IFDEF FLAC_X87}
    OldPrecision: TFPUPrecisionMode;
{$ENDIF}
    procedure Enter;
    procedure Leave;
  end;

procedure TFpuGuard.Enter;
begin
  OldMask := GetExceptionMask;
  OldRound := GetRoundMode;
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow,
    exUnderflow, exPrecision]);
  if OldRound <> rmNearest then
    SetRoundMode(rmNearest);
{$IFDEF FLAC_X87}
  OldPrecision := GetPrecisionMode;
  if OldPrecision <> pmDouble then
    SetPrecisionMode(pmDouble);
{$ENDIF}
end;

procedure TFpuGuard.Leave;
begin
{$IFDEF FLAC_X87}
  if OldPrecision <> pmDouble then
    SetPrecisionMode(OldPrecision);
{$ENDIF}
  if OldRound <> rmNearest then
    SetRoundMode(OldRound);
  SetExceptionMask(OldMask);
end;

{ C lround(): round half away from zero }
function CLround(X: Double): Integer;
var
  T: Int64;
  F, DT: Double;
begin
  T := Trunc(X);
  DT := T;
  F := X - DT; { exact }
  if X >= 0 then
  begin
    if F >= 0.5 then
      Inc(T);
  end
  else if F <= -0.5 then
    Dec(T);
  Result := Integer(T);
end;

{ exponent part of C frexp() for a finite X > 0 }
function FrexpExponent(X: Double): Integer;
var
  Bits: UInt64;
  E: Integer;
begin
  Move(X, Bits, 8);
  E := Integer((Bits shr 52) and $7FF);
  if E = 0 then
  begin
    { subnormal: scale up by 2^64 }
    X := X * 18446744073709551616.0;
    Move(X, Bits, 8);
    E := Integer((Bits shr 52) and $7FF) - 64;
  end;
  Result := E - 1022;
end;

{ C cosf(): argument rounded to float, result correctly rounded }
function CosF(X: Single): Single;
var
  D: Double;
begin
  D := X;
  D := Cos(D);
  Result := D;
end;

{ ========================================================================
  window, LPC and fixed predictor maths (lpc.c, fixed.c, window.c)
  ======================================================================== }

procedure WindowTukey(W: PSingle; L: Integer; P: Single);
var
  Np, N: Integer;
  T, LF: Single;
  Arg: Single;
  C, H: Single;
  D, DN, DNp: Double;
begin
  if P <= 0.0 then
  begin
    for N := 0 to L - 1 do
      W[N] := 1.0;
  end
  else if P >= 1.0 then
  begin
    { hann: (float)(0.5f - 0.5f * cosf(2.0f * M_PI * n / N)) }
    DNp := L - 1;
    for N := 0 to L - 1 do
    begin
      DN := N;
      D := 2.0 * M_PI;
      D := D * DN;
      D := D / DNp;
      Arg := D;
      C := CosF(Arg);
      H := 0.5 * C;
      W[N] := 0.5 - H;
    end;
  end
  else
  begin
    { Np = (int32)(p / 2.0f * L) - 1, in float }
    LF := L;
    T := P / 2.0;
    T := T * LF;
    Np := Trunc(T) - 1;
    for N := 0 to L - 1 do
      W[N] := 1.0;
    if Np > 0 then
    begin
      DNp := Np;
      for N := 0 to Np do
      begin
        { (float)(0.5f - 0.5f * cosf(M_PI * n / Np)) }
        DN := N;
        D := M_PI * DN;
        D := D / DNp;
        Arg := D;
        C := CosF(Arg);
        H := 0.5 * C;
        W[N] := 0.5 - H;
        DN := N + Np;
        D := M_PI * DN;
        D := D / DNp;
        Arg := D;
        C := CosF(Arg);
        H := 0.5 * C;
        W[L - Np - 1 + N] := 0.5 - H;
      end;
    end;
  end;
end;

procedure LpcWindowData(Inp: PInteger; Win, Outp: PSingle; Len: Cardinal);
var
  I: Cardinal;
  S: Single;
begin
  for I := 0 to Len - 1 do
  begin
    S := Inp[I];
    Outp[I] := S * Win[I];
  end;
end;

procedure LpcWindowDataWide(Inp: PInt64; Win, Outp: PSingle; Len: Cardinal);
var
  I: Cardinal;
  S: Single;
begin
  for I := 0 to Len - 1 do
  begin
    S := Inp[I];
    Outp[I] := S * Win[I];
  end;
end;

procedure LpcWindowDataPartial(Inp: PInteger; Inp64: PInt64; Win, Outp: PSingle;
  DataLen, PartSize, DataShift: Cardinal);
var
  I, J: Cardinal;
  S: Single;
begin
  if PartSize + DataShift < DataLen then
  begin
    I := 0;
    while I < PartSize do
    begin
      if Inp64 = nil then
        S := Inp[DataShift + I]
      else
        S := Inp64[DataShift + I];
      Outp[I] := S * Win[I];
      Inc(I);
    end;
    if DataLen - PartSize - DataShift < I then
      I := DataLen - PartSize - DataShift;
    J := DataLen - PartSize;
    while J < DataLen do
    begin
      if Inp64 = nil then
        S := Inp[DataShift + I]
      else
        S := Inp64[DataShift + I];
      Outp[I] := S * Win[J];
      Inc(I);
      Inc(J);
    end;
    if I < DataLen then
      Outp[I] := 0.0;
  end;
end;

{ FLAC__lpc_compute_autocorrelation (plain C version, strict IEEE).
  Each lag is an independent sum whose terms are added in increasing
  sample order, exactly like the C loops; computing four lags at a time in
  separate accumulators does not change any result. }
procedure LpcAutocorrelation(Data: PSingle; DataLen, Lag: Cardinal;
  Autoc: PDouble);
var
  J, S, N, Last: Integer;
  A0, A1, A2, A3, D: Double;
  P: PSingle;
begin
  N := Integer(DataLen);
  J := 0;
  while J < Integer(Lag) do
  begin
    if J + 3 < Integer(Lag) then
    begin
      A0 := 0.0; A1 := 0.0; A2 := 0.0; A3 := 0.0;
      Last := N - 1 - (J + 3); { common range for all four lags }
      P := Data + J;
      for S := 0 to Last do
      begin
        D := Data[S];
        A0 := A0 + D * P[S];
        A1 := A1 + D * P[S + 1];
        A2 := A2 + D * P[S + 2];
        A3 := A3 + D * P[S + 3];
      end;
      { remaining (larger) sample indices, still in increasing order }
      for S := Last + 1 to N - 1 - J do
      begin
        D := Data[S];
        A0 := A0 + D * P[S];
        if S <= N - 2 - J then
          A1 := A1 + D * P[S + 1];
        if S <= N - 3 - J then
          A2 := A2 + D * P[S + 2];
      end;
      Autoc[J] := A0;
      Autoc[J + 1] := A1;
      Autoc[J + 2] := A2;
      Autoc[J + 3] := A3;
      Inc(J, 4);
    end
    else
    begin
      A0 := 0.0;
      for S := 0 to N - 1 - J do
      begin
        D := Data[S];
        A0 := A0 + D * Data[S + J];
      end;
      Autoc[J] := A0;
      Inc(J);
    end;
  end;
end;

type
  TLpCoeffRows = array [0 .. FLAC_MAX_LPC_ORDER - 1, 0 .. FLAC_MAX_LPC_ORDER - 1] of Single;
  PLpCoeffRows = ^TLpCoeffRows;

procedure LpcComputeLpCoefficients(Autoc: PDouble; var MaxOrder: Cardinal;
  LpCoeff: PLpCoeffRows; Error: PDouble);
var
  I, J: Integer;
  R, Err, Tmp: Double;
  Lpc: array [0 .. FLAC_MAX_LPC_ORDER - 1] of Double;
begin
  FillChar(Lpc, SizeOf(Lpc), 0);
  Err := Autoc[0];
  for I := 0 to Integer(MaxOrder) - 1 do
  begin
    R := -Autoc[I + 1];
    for J := 0 to I - 1 do
      R := R - Lpc[J] * Autoc[I - J];
    R := R / Err;
    Lpc[I] := R;
    J := 0;
    while J < (I shr 1) do
    begin
      Tmp := Lpc[J];
      Lpc[J] := Lpc[J] + R * Lpc[I - 1 - J];
      Lpc[I - 1 - J] := Lpc[I - 1 - J] + R * Tmp;
      Inc(J);
    end;
    if (I and 1) <> 0 then
      Lpc[J] := Lpc[J] + Lpc[J] * R;
    Err := Err * (1.0 - R * R);
    for J := 0 to I do
      LpCoeff[I][J] := -Lpc[J];
    Error[I] := Err;
    if Err = 0.0 then
    begin
      MaxOrder := I + 1;
      Exit;
    end;
  end;
end;

function LpcQuantizeCoefficients(LpCoeff: PSingle; Order, Precision: Cardinal;
  Qlp: PInteger; out Shift: Integer): Integer;
var
  I: Integer;
  CMax, D, Err: Double;
  QMax, QMin, Q: Integer;
  Log2CMax, NShift: Integer;
  T: Single;
  Scale: Single;
begin
  Dec(Precision);
  QMax := 1 shl Precision;
  QMin := -QMax;
  Dec(QMax);
  CMax := 0.0;
  for I := 0 to Integer(Order) - 1 do
  begin
    D := LpCoeff[I];
    D := Abs(D);
    if D > CMax then
      CMax := D;
  end;
  if CMax <= 0.0 then
    Exit(2);
  Log2CMax := FrexpExponent(CMax) - 1;
  Shift := Integer(Precision) - Log2CMax - 1;
  if Shift > 15 then
    Shift := 15
  else if Shift < -16 then
    Exit(1);

  Err := 0.0;
  if Shift >= 0 then
  begin
    Scale := 1 shl Shift;
    for I := 0 to Integer(Order) - 1 do
    begin
      T := LpCoeff[I] * Scale;
      Err := Err + T;
      Q := CLround(Err);
      if Q > QMax then
        Q := QMax
      else if Q < QMin then
        Q := QMin;
      Err := Err - Q;
      Qlp[I] := Q;
    end;
  end
  else
  begin
    NShift := -Shift;
    Scale := 1 shl NShift;
    for I := 0 to Integer(Order) - 1 do
    begin
      T := LpCoeff[I] / Scale;
      Err := Err + T;
      Q := CLround(Err);
      if Q > QMax then
        Q := QMax
      else if Q < QMin then
        Q := QMin;
      Err := Err - Q;
      Qlp[I] := Q;
    end;
    Shift := 0;
  end;
  Result := 0;
end;

procedure LpcResidual32(Data: PInteger; Len: Cardinal; Qlp: PInteger;
  Order: Cardinal; Shift: Integer; Res: PInteger);
{ int32 arithmetic wraps modulo 2^32, so the summation order is free:
  unrolled for the usual orders, like libFLAC's own C version }
var
  I, J: Integer;
  Sum: Integer;
  H: PInteger;
  Q0, Q1, Q2, Q3, Q4, Q5, Q6, Q7, Q8, Q9, Q10, Q11: Integer;
begin
  if Order <= 12 then
  begin
    Q0 := Qlp[0]; Q1 := Qlp[1]; Q2 := Qlp[2]; Q3 := Qlp[3];
    Q4 := Qlp[4]; Q5 := Qlp[5]; Q6 := Qlp[6]; Q7 := Qlp[7];
    Q8 := Qlp[8]; Q9 := Qlp[9]; Q10 := Qlp[10]; Q11 := Qlp[11];
    H := Data;
    case Order of
      12:
        for I := 0 to Integer(Len) - 1 do
        begin
          Sum := Q0 * H[-1] + Q1 * H[-2] + Q2 * H[-3] + Q3 * H[-4] + Q4 * H[-5] +
            Q5 * H[-6] + Q6 * H[-7] + Q7 * H[-8] + Q8 * H[-9] + Q9 * H[-10] +
            Q10 * H[-11] + Q11 * H[-12];
          Res[I] := H[0] - Sar32(Sum, Shift);
          Inc(H);
        end;
      11:
        for I := 0 to Integer(Len) - 1 do
        begin
          Sum := Q0 * H[-1] + Q1 * H[-2] + Q2 * H[-3] + Q3 * H[-4] + Q4 * H[-5] +
            Q5 * H[-6] + Q6 * H[-7] + Q7 * H[-8] + Q8 * H[-9] + Q9 * H[-10] +
            Q10 * H[-11];
          Res[I] := H[0] - Sar32(Sum, Shift);
          Inc(H);
        end;
      10:
        for I := 0 to Integer(Len) - 1 do
        begin
          Sum := Q0 * H[-1] + Q1 * H[-2] + Q2 * H[-3] + Q3 * H[-4] + Q4 * H[-5] +
            Q5 * H[-6] + Q6 * H[-7] + Q7 * H[-8] + Q8 * H[-9] + Q9 * H[-10];
          Res[I] := H[0] - Sar32(Sum, Shift);
          Inc(H);
        end;
      9:
        for I := 0 to Integer(Len) - 1 do
        begin
          Sum := Q0 * H[-1] + Q1 * H[-2] + Q2 * H[-3] + Q3 * H[-4] + Q4 * H[-5] +
            Q5 * H[-6] + Q6 * H[-7] + Q7 * H[-8] + Q8 * H[-9];
          Res[I] := H[0] - Sar32(Sum, Shift);
          Inc(H);
        end;
      8:
        for I := 0 to Integer(Len) - 1 do
        begin
          Sum := Q0 * H[-1] + Q1 * H[-2] + Q2 * H[-3] + Q3 * H[-4] + Q4 * H[-5] +
            Q5 * H[-6] + Q6 * H[-7] + Q7 * H[-8];
          Res[I] := H[0] - Sar32(Sum, Shift);
          Inc(H);
        end;
      7:
        for I := 0 to Integer(Len) - 1 do
        begin
          Sum := Q0 * H[-1] + Q1 * H[-2] + Q2 * H[-3] + Q3 * H[-4] + Q4 * H[-5] +
            Q5 * H[-6] + Q6 * H[-7];
          Res[I] := H[0] - Sar32(Sum, Shift);
          Inc(H);
        end;
      6:
        for I := 0 to Integer(Len) - 1 do
        begin
          Sum := Q0 * H[-1] + Q1 * H[-2] + Q2 * H[-3] + Q3 * H[-4] + Q4 * H[-5] +
            Q5 * H[-6];
          Res[I] := H[0] - Sar32(Sum, Shift);
          Inc(H);
        end;
      5:
        for I := 0 to Integer(Len) - 1 do
        begin
          Sum := Q0 * H[-1] + Q1 * H[-2] + Q2 * H[-3] + Q3 * H[-4] + Q4 * H[-5];
          Res[I] := H[0] - Sar32(Sum, Shift);
          Inc(H);
        end;
      4:
        for I := 0 to Integer(Len) - 1 do
        begin
          Sum := Q0 * H[-1] + Q1 * H[-2] + Q2 * H[-3] + Q3 * H[-4];
          Res[I] := H[0] - Sar32(Sum, Shift);
          Inc(H);
        end;
      3:
        for I := 0 to Integer(Len) - 1 do
        begin
          Sum := Q0 * H[-1] + Q1 * H[-2] + Q2 * H[-3];
          Res[I] := H[0] - Sar32(Sum, Shift);
          Inc(H);
        end;
      2:
        for I := 0 to Integer(Len) - 1 do
        begin
          Sum := Q0 * H[-1] + Q1 * H[-2];
          Res[I] := H[0] - Sar32(Sum, Shift);
          Inc(H);
        end;
    else
      for I := 0 to Integer(Len) - 1 do
      begin
        Sum := Q0 * H[-1];
        Res[I] := H[0] - Sar32(Sum, Shift);
        Inc(H);
      end;
    end;
  end
  else
    for I := 0 to Integer(Len) - 1 do
    begin
      Sum := 0;
      H := Data + I;
      for J := 0 to Integer(Order) - 1 do
        Sum := Integer(Sum + Qlp[J] * H[-1 - J]);
      Res[I] := Integer(Data[I] - Sar32(Sum, Shift));
    end;
end;

procedure LpcResidualWide(Data: PInteger; Len: Cardinal; Qlp: PInteger;
  Order: Cardinal; Shift: Integer; Res: PInteger);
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
    Res[I] := Integer(Data[I] - Sar64(Sum, Shift));
  end;
end;

function LpcResidualLimit(Data: PInteger; Data64: PInt64; Len: Cardinal;
  Qlp: PInteger; Order: Cardinal; Shift: Integer; Res: PInteger): Boolean;
var
  I, J: Integer;
  Sum, R: Int64;
begin
  for I := 0 to Integer(Len) - 1 do
  begin
    Sum := 0;
    if Data64 = nil then
    begin
      for J := 0 to Integer(Order) - 1 do
        Sum := Sum + Int64(Qlp[J]) * Data[I - 1 - J];
      R := Data[I] - Sar64(Sum, Shift);
    end
    else
    begin
      for J := 0 to Integer(Order) - 1 do
        Sum := Sum + Int64(Qlp[J]) * Data64[I - 1 - J];
      R := Data64[I] - Sar64(Sum, Shift);
    end;
    if (R <= Low(Integer)) or (R > High(Integer)) then
      Exit(False);
    Res[I] := Integer(R);
  end;
  Result := True;
end;

function LpcExpectedBitsWithScale(LpcError, ErrorScale: Double): Double;
var
  D, L: Double;
begin
  if LpcError > 0.0 then
  begin
    { (double)0.5 * log(error_scale * lpc_error) / M_LN2, all in double }
    D := ErrorScale * LpcError;
    L := Ln(D);
    D := 0.5 * L;
    Result := D / M_LN2;
    if Result < 0.0 then
      Result := 0.0;
  end
  else if LpcError < 0.0 then
    Result := 1E32
  else
    Result := 0.0;
end;

function LpcExpectedBits(LpcError: Double; TotalSamples: Cardinal): Double;
var
  ErrorScale, DT: Double;
begin
  DT := TotalSamples;
  ErrorScale := 0.5 / DT;
  Result := LpcExpectedBitsWithScale(LpcError, ErrorScale);
end;

function LpcComputeBestOrder(LpcError: PDouble; MaxOrder, TotalSamples,
  OverheadBitsPerOrder: Cardinal): Cardinal;
var
  Indx, Order, BestIndex: Cardinal;
  Bits, BestBits, ErrorScale, DT, DOv: Double;
begin
  DT := TotalSamples;
  ErrorScale := 0.5 / DT;
  BestIndex := 0;
  BestBits := 4294967295.0;
  Order := 1;
  for Indx := 0 to MaxOrder - 1 do
  begin
    DT := TotalSamples - Order;
    DOv := Order * OverheadBitsPerOrder;
    Bits := LpcExpectedBitsWithScale(LpcError[Indx], ErrorScale);
    Bits := Bits * DT;
    Bits := Bits + DOv;
    if Bits < BestBits then
    begin
      BestIndex := Indx;
      BestBits := Bits;
    end;
    Inc(Order);
  end;
  Result := BestIndex + 1;
end;

function ResidualBitsPerSample(TotalError: UInt64; DataLen: Cardinal): Single;
var
  D, E, L: Double;
begin
  if TotalError > 0 then
  begin
    { (float)(log(M_LN2 * (double)err / (double)len) / M_LN2) }
    E := TotalError;
    D := M_LN2 * E;
    E := DataLen;
    D := D / E;
    L := Ln(D);
    D := L / M_LN2;
    Result := D;
  end
  else
    Result := 0.0;
end;

function LocalAbs(X: Integer): Cardinal; inline;
begin
  if X < 0 then
    Result := Cardinal(-X)
  else
    Result := Cardinal(X);
end;

function LocalAbs64(X: Int64): UInt64; inline;
begin
  if X < 0 then
    Result := UInt64(-X)
  else
    Result := UInt64(X);
end;

function MinU64(A, B: UInt64): UInt64; inline;
begin
  if A < B then
    Result := A
  else
    Result := B;
end;

function PickFixedOrder(T0, T1, T2, T3, T4: UInt64): Cardinal;
begin
  if T0 <= MinU64(MinU64(MinU64(T1, T2), T3), T4) then
    Result := 0
  else if T1 <= MinU64(MinU64(T2, T3), T4) then
    Result := 1
  else if T2 <= MinU64(T3, T4) then
    Result := 2
  else if T3 <= T4 then
    Result := 3
  else
    Result := 4;
end;

function FixedBestPredictor(Data: PInteger; DataLen: Cardinal;
  Rbps: PSingle): Cardinal;
var
  T0, T1, T2, T3, T4: Cardinal;
  I: Integer;
begin
  T0 := 0; T1 := 0; T2 := 0; T3 := 0; T4 := 0;
  for I := 0 to Integer(DataLen) - 1 do
  begin
    T0 := T0 + LocalAbs(Data[I]);
    T1 := T1 + LocalAbs(Integer(Data[I] - Data[I - 1]));
    T2 := T2 + LocalAbs(Integer(Data[I] - 2 * Data[I - 1] + Data[I - 2]));
    T3 := T3 + LocalAbs(Integer(Data[I] - 3 * Data[I - 1] + 3 * Data[I - 2] -
      Data[I - 3]));
    T4 := T4 + LocalAbs(Integer(Data[I] - 4 * Data[I - 1] + 6 * Data[I - 2] -
      4 * Data[I - 3] + Data[I - 4]));
  end;
  Result := PickFixedOrder(T0, T1, T2, T3, T4);
  Rbps[0] := ResidualBitsPerSample(T0, DataLen);
  Rbps[1] := ResidualBitsPerSample(T1, DataLen);
  Rbps[2] := ResidualBitsPerSample(T2, DataLen);
  Rbps[3] := ResidualBitsPerSample(T3, DataLen);
  Rbps[4] := ResidualBitsPerSample(T4, DataLen);
end;

function FixedBestPredictorWide(Data: PInteger; DataLen: Cardinal;
  Rbps: PSingle): Cardinal;
var
  T0, T1, T2, T3, T4: UInt64;
  I: Integer;
begin
  T0 := 0; T1 := 0; T2 := 0; T3 := 0; T4 := 0;
  for I := 0 to Integer(DataLen) - 1 do
  begin
    T0 := T0 + LocalAbs(Data[I]);
    T1 := T1 + LocalAbs(Integer(Data[I] - Data[I - 1]));
    T2 := T2 + LocalAbs(Integer(Data[I] - 2 * Data[I - 1] + Data[I - 2]));
    T3 := T3 + LocalAbs(Integer(Data[I] - 3 * Data[I - 1] + 3 * Data[I - 2] -
      Data[I - 3]));
    T4 := T4 + LocalAbs(Integer(Data[I] - 4 * Data[I - 1] + 6 * Data[I - 2] -
      4 * Data[I - 3] + Data[I - 4]));
  end;
  Result := PickFixedOrder(T0, T1, T2, T3, T4);
  Rbps[0] := ResidualBitsPerSample(T0, DataLen);
  Rbps[1] := ResidualBitsPerSample(T1, DataLen);
  Rbps[2] := ResidualBitsPerSample(T2, DataLen);
  Rbps[3] := ResidualBitsPerSample(T3, DataLen);
  Rbps[4] := ResidualBitsPerSample(T4, DataLen);
end;

{ fixed_compute_best_predictor_limit_residual(_33bit) }
function FixedBestPredictorLimit(Data: PInteger; Data64: PInt64;
  DataLen: Cardinal; Rbps: PSingle): Cardinal;
var
  T: array [0 .. 4] of UInt64;
  E: array [0 .. 4] of UInt64;
  Valid: array [0 .. 4] of Boolean;
  Smallest: UInt64;
  I, K: Integer;
  D0, D1, D2, D3, D4: Int64;
begin
  for K := 0 to 4 do
  begin
    T[K] := 0;
    Valid[K] := True;
  end;
  for I := -4 to Integer(DataLen) - 1 do
  begin
    if Data64 = nil then
    begin
      D0 := Data[I];
      if I > -4 then D1 := Data[I - 1] else D1 := 0;
      if I > -3 then D2 := Data[I - 2] else D2 := 0;
      if I > -2 then D3 := Data[I - 3] else D3 := 0;
      if I > -1 then D4 := Data[I - 4] else D4 := 0;
    end
    else
    begin
      D0 := Data64[I];
      if I > -4 then D1 := Data64[I - 1] else D1 := 0;
      if I > -3 then D2 := Data64[I - 2] else D2 := 0;
      if I > -2 then D3 := Data64[I - 3] else D3 := 0;
      if I > -1 then D4 := Data64[I - 4] else D4 := 0;
    end;
    E[0] := LocalAbs64(D0);
    if I > -4 then E[1] := LocalAbs64(D0 - D1) else E[1] := 0;
    if I > -3 then E[2] := LocalAbs64(D0 - 2 * D1 + D2) else E[2] := 0;
    if I > -2 then E[3] := LocalAbs64(D0 - 3 * D1 + 3 * D2 - D3) else E[3] := 0;
    if I > -1 then E[4] := LocalAbs64(D0 - 4 * D1 + 6 * D2 - 4 * D3 + D4) else E[4] := 0;
    for K := 0 to 4 do
    begin
      T[K] := T[K] + E[K];
      if E[K] > UInt64(High(Integer)) then
        Valid[K] := False;
    end;
  end;
  Smallest := High(UInt64);
  Result := 0;
  for K := 0 to 4 do
    if Valid[K] and (T[K] < Smallest) then
    begin
      Result := K;
      Smallest := T[K];
      Rbps[K] := ResidualBitsPerSample(T[K], DataLen);
    end
    else
      Rbps[K] := 34.0;
end;

procedure FixedResidual32(Data: PInteger; Len, Order: Cardinal; Res: PInteger);
var
  I: Integer;
begin
  case Order of
    0:
      Move(Data^, Res^, Len * SizeOf(Integer));
    1:
      for I := 0 to Integer(Len) - 1 do
        Res[I] := Integer(Data[I] - Data[I - 1]);
    2:
      for I := 0 to Integer(Len) - 1 do
        Res[I] := Integer(Data[I] - 2 * Data[I - 1] + Data[I - 2]);
    3:
      for I := 0 to Integer(Len) - 1 do
        Res[I] := Integer(Data[I] - 3 * Data[I - 1] + 3 * Data[I - 2] - Data[I - 3]);
    4:
      for I := 0 to Integer(Len) - 1 do
        Res[I] := Integer(Data[I] - 4 * Data[I - 1] + 6 * Data[I - 2] - 4 *
          Data[I - 3] + Data[I - 4]);
  end;
end;

procedure FixedResidualWide(Data: PInteger; Len, Order: Cardinal; Res: PInteger);
var
  I: Integer;
begin
  case Order of
    0:
      Move(Data^, Res^, Len * SizeOf(Integer));
    1:
      for I := 0 to Integer(Len) - 1 do
        Res[I] := Integer(Int64(Data[I]) - Data[I - 1]);
    2:
      for I := 0 to Integer(Len) - 1 do
        Res[I] := Integer(Int64(Data[I]) - 2 * Int64(Data[I - 1]) + Data[I - 2]);
    3:
      for I := 0 to Integer(Len) - 1 do
        Res[I] := Integer(Int64(Data[I]) - 3 * Int64(Data[I - 1]) + 3 *
          Int64(Data[I - 2]) - Data[I - 3]);
    4:
      for I := 0 to Integer(Len) - 1 do
        Res[I] := Integer(Int64(Data[I]) - 4 * Int64(Data[I - 1]) + 6 *
          Int64(Data[I - 2]) - 4 * Int64(Data[I - 3]) + Data[I - 4]);
  end;
end;

procedure FixedResidual33(Data: PInt64; Len, Order: Cardinal; Res: PInteger);
var
  I: Integer;
begin
  case Order of
    0:
      for I := 0 to Integer(Len) - 1 do
        Res[I] := Integer(Data[I]);
    1:
      for I := 0 to Integer(Len) - 1 do
        Res[I] := Integer(Data[I] - Data[I - 1]);
    2:
      for I := 0 to Integer(Len) - 1 do
        Res[I] := Integer(Data[I] - 2 * Data[I - 1] + Data[I - 2]);
    3:
      for I := 0 to Integer(Len) - 1 do
        Res[I] := Integer(Data[I] - 3 * Data[I - 1] + 3 * Data[I - 2] - Data[I - 3]);
    4:
      for I := 0 to Integer(Len) - 1 do
        Res[I] := Integer(Data[I] - 4 * Data[I - 1] + 6 * Data[I - 2] - 4 *
          Data[I - 3] + Data[I - 4]);
  end;
end;

function GetWastedBits(Signal: PInteger; Samples: Cardinal): Cardinal;
var
  I: Cardinal;
  X: Integer;
begin
  X := 0;
  I := 0;
  while (I < Samples) and ((X and 1) = 0) do
  begin
    X := X or Signal[I];
    Inc(I);
  end;
  Result := 0;
  if X <> 0 then
    while (X and 1) = 0 do
    begin
      X := Sar32(X, 1);
      Inc(Result);
    end;
  if Result > 0 then
    for I := 0 to Samples - 1 do
      Signal[I] := Sar32(Signal[I], Result);
end;

function GetWastedBitsWide(Wide: PInt64; Signal: PInteger;
  Samples: Cardinal): Cardinal;
var
  I: Cardinal;
  X: Int64;
begin
  X := 0;
  I := 0;
  while (I < Samples) and ((X and 1) = 0) do
  begin
    X := X or Wide[I];
    Inc(I);
  end;
  if X = 0 then
    Result := 1
  else
  begin
    Result := 0;
    while (X and 1) = 0 do
    begin
      X := Sar64(X, 1);
      Inc(Result);
    end;
  end;
  if Result > 0 then
    for I := 0 to Samples - 1 do
      Signal[I] := Integer(Sar64(Wide[I], Result));
end;

function MaxRicePartitionOrderFromBlocksize(BlockSize: Cardinal): Cardinal;
begin
  Result := 0;
  while (BlockSize and 1) = 0 do
  begin
    Inc(Result);
    BlockSize := BlockSize shr 1;
  end;
  if Result > FLAC_MAX_RICE_PARTITION_ORDER then
    Result := FLAC_MAX_RICE_PARTITION_ORDER;
end;

function MaxRicePartitionOrderLimited(Limit, BlockSize,
  PredictorOrder: Cardinal): Cardinal;
begin
  Result := Limit;
  while (Result > 0) and ((BlockSize shr Result) <= PredictorOrder) do
    Dec(Result);
end;

procedure PrecomputePartitionSums(Res: PInteger; Sums: PUInt64;
  ResidualSamples, PredictorOrder, MinPO, MaxPO, Bps: Cardinal);
var
  DefaultPartitionSamples, Partitions, Threshold: Cardinal;
  Partition, ResidualSample, EndS: Cardinal;
  Sum32: Cardinal;
  Sum64: UInt64;
  FromP, ToP, I: Cardinal;
  PO: Integer;
begin
  DefaultPartitionSamples := (ResidualSamples + PredictorOrder) shr MaxPO;
  Partitions := Cardinal(1) shl MaxPO;
  Threshold := 32 - ILog2(DefaultPartitionSamples);
  ResidualSample := 0;
  EndS := Cardinal(0) - PredictorOrder;
  if Bps + MAX_EXTRA_RESIDUAL_BPS < Threshold then
  begin
    for Partition := 0 to Partitions - 1 do
    begin
      Sum32 := 0;
      EndS := EndS + DefaultPartitionSamples;
      while ResidualSample < EndS do
      begin
        Sum32 := Sum32 + Cardinal(Abs(Res[ResidualSample]));
        Inc(ResidualSample);
      end;
      Sums[Partition] := Sum32;
    end;
  end
  else
  begin
    for Partition := 0 to Partitions - 1 do
    begin
      Sum64 := 0;
      EndS := EndS + DefaultPartitionSamples;
      while ResidualSample < EndS do
      begin
        Sum64 := Sum64 + UInt64(Int64(Abs(Res[ResidualSample])));
        Inc(ResidualSample);
      end;
      Sums[Partition] := Sum64;
    end;
  end;
  { merge partitions for lower orders }
  FromP := 0;
  ToP := Partitions;
  PO := Integer(MaxPO) - 1;
  while PO >= Integer(MinPO) do
  begin
    Partitions := Partitions shr 1;
    for I := 0 to Partitions - 1 do
    begin
      Sums[ToP] := Sums[FromP] + Sums[FromP + 1];
      Inc(ToP);
      Inc(FromP, 2);
    end;
    Dec(PO);
  end;
end;

function CountRiceBits(RiceParameter, PartitionSamples: Cardinal;
  AbsSum: UInt64): Cardinal; inline;
var
  V: UInt64;
begin
  V := UInt64(Cardinal(RICE_PARAMETER_LEN + (1 + RiceParameter) *
    PartitionSamples));
  if RiceParameter > 0 then
    V := V + (AbsSum shr (RiceParameter - 1))
  else
    V := V + (AbsSum shl 1);
  V := V - (PartitionSamples shr 1);
  if V > $FFFFFFFF then
    Result := $FFFFFFFF
  else
    Result := Cardinal(V);
end;

function SetPartitionedRice(Sums: PUInt64; ResidualSamples, PredictorOrder,
  RiceLimit, PartitionOrder: Cardinal; var Contents: TRiceContents;
  out Bits: Cardinal): Boolean;
var
  RiceParameter, PartitionBits, BestPartitionBits, BestRiceParameter: Cardinal;
  BitsAcc, Partition, Partitions: Cardinal;
  PartitionSamples, PartitionSamplesBase: Cardinal;
  Divisor, DivisorBase: Cardinal;
  Mean, Q: UInt64;
begin
  BestRiceParameter := 0;
  BitsAcc := ENTROPY_TYPE_LEN + RICE_ORDER_LEN;
  Partitions := Cardinal(1) shl PartitionOrder;
  PartitionSamplesBase := (ResidualSamples + PredictorOrder) shr PartitionOrder;
  DivisorBase := $40000 div PartitionSamplesBase;
  for Partition := 0 to Partitions - 1 do
  begin
    PartitionSamples := PartitionSamplesBase;
    if Partition > 0 then
      Divisor := DivisorBase
    else
    begin
      if PartitionSamples <= PredictorOrder then
        Exit(False);
      Dec(PartitionSamples, PredictorOrder);
      Divisor := $40000 div PartitionSamples;
    end;
    Mean := Sums[Partition];
    if Mean >= 2 then
      Q := ((Mean - 1) * Divisor) shr 18
    else
      Q := 0;
    if Q = 0 then
      RiceParameter := 0
    else
      RiceParameter := ILog2_64(Q) + 1;
    if RiceParameter >= RiceLimit then
      RiceParameter := RiceLimit - 1;
    BestPartitionBits := $FFFFFFFF;
    PartitionBits := CountRiceBits(RiceParameter, PartitionSamples, Mean);
    if PartitionBits < BestPartitionBits then
    begin
      BestRiceParameter := RiceParameter;
      BestPartitionBits := PartitionBits;
    end;
    Contents.Params[Partition] := BestRiceParameter;
    if BestPartitionBits < $FFFFFFFF - BitsAcc then
      Inc(BitsAcc, BestPartitionBits)
    else
      BitsAcc := $FFFFFFFF;
  end;
  Bits := BitsAcc;
  Result := True;
end;

{ ========================================================================
  TFlacBitWriter
  ======================================================================== }

constructor TFlacBitWriter.Create;
begin
  inherited Create;
  SetLength(FBuf, 65536);
end;

procedure TFlacBitWriter.Clear;
begin
  FBytes := 0;
  FAcc := 0;
  FBits := 0;
end;

procedure TFlacBitWriter.Grow(Extra: NativeInt);
var
  N: NativeInt;
begin
  N := Length(FBuf) * 2;
  if N < FBytes + Extra then
    N := FBytes + Extra;
  SetLength(FBuf, N);
end;

procedure TFlacBitWriter.WriteBits(Value: Cardinal; N: Cardinal);
var
  X: Cardinal;
begin
  if N = 0 then
    Exit;
  if N < 32 then
    Value := Value and ((Cardinal(1) shl N) - 1);
  FAcc := (FAcc shl N) or Value;
  Inc(FBits, N);
  if FBits >= 32 then
  begin
    Dec(FBits, 32);
    X := Cardinal(FAcc shr FBits);
    if FBytes + 4 > Length(FBuf) then
      Grow(4);
    FBuf[FBytes] := Byte(X shr 24);
    FBuf[FBytes + 1] := Byte(X shr 16);
    FBuf[FBytes + 2] := Byte(X shr 8);
    FBuf[FBytes + 3] := Byte(X);
    Inc(FBytes, 4);
  end;
end;

procedure TFlacBitWriter.WriteBits64(Value: UInt64; N: Cardinal);
begin
  if N > 32 then
  begin
    WriteBits(Cardinal(Value shr 32), N - 32);
    WriteBits(Cardinal(Value), 32);
  end
  else
    WriteBits(Cardinal(Value), N);
end;

procedure TFlacBitWriter.WriteZeroes(N: Cardinal);
begin
  while N > 32 do
  begin
    WriteBits(0, 32);
    Dec(N, 32);
  end;
  WriteBits(0, N);
end;

procedure TFlacBitWriter.WriteUnary(Value: Cardinal);
begin
  if Value < 32 then
    WriteBits(1, Value + 1)
  else
  begin
    WriteZeroes(Value);
    WriteBits(1, 1);
  end;
end;

procedure TFlacBitWriter.WriteRawInt32(Value: Integer; N: Cardinal);
begin
  WriteBits(Cardinal(Value), N);
end;

procedure TFlacBitWriter.WriteRawInt64(Value: Int64; N: Cardinal);
begin
  WriteBits64(UInt64(Value), N);
end;

procedure TFlacBitWriter.WriteLE32(Value: Cardinal);
begin
  WriteBits(Value and $FF, 8);
  WriteBits((Value shr 8) and $FF, 8);
  WriteBits((Value shr 16) and $FF, 8);
  WriteBits(Value shr 24, 8);
end;

procedure TFlacBitWriter.WriteBytes(P: PByte; Count: NativeInt);
var
  I: NativeInt;
begin
  for I := 0 to Count - 1 do
    WriteBits(P[I], 8);
end;

procedure TFlacBitWriter.WriteRiceSignedBlock(Vals: PInteger;
  Count, Param: Cardinal);
var
  I: Integer;
  U, Msbs, Total, Mask: Cardinal;
  V: Integer;
begin
  Mask := (Cardinal(1) shl Param) - 1;
  for I := 0 to Integer(Count) - 1 do
  begin
    V := Vals[I];
    U := Cardinal(V shl 1) xor Cardinal(Sar32(V, 31));
    Msbs := U shr Param;
    Total := Msbs + 1 + Param;
    if Total <= 32 then
      WriteBits((Cardinal(1) shl Param) or (U and Mask), Total)
    else
    begin
      WriteZeroes(Msbs);
      WriteBits((Cardinal(1) shl Param) or (U and Mask), Param + 1);
    end;
  end;
end;

procedure TFlacBitWriter.WriteUTF8_32(Value: Cardinal);
begin
  if Value < $80 then
    WriteBits(Value, 8)
  else if Value < $800 then
  begin
    WriteBits($C0 or (Value shr 6), 8);
    WriteBits($80 or (Value and $3F), 8);
  end
  else if Value < $10000 then
  begin
    WriteBits($E0 or (Value shr 12), 8);
    WriteBits($80 or ((Value shr 6) and $3F), 8);
    WriteBits($80 or (Value and $3F), 8);
  end
  else if Value < $200000 then
  begin
    WriteBits($F0 or (Value shr 18), 8);
    WriteBits($80 or ((Value shr 12) and $3F), 8);
    WriteBits($80 or ((Value shr 6) and $3F), 8);
    WriteBits($80 or (Value and $3F), 8);
  end
  else if Value < $4000000 then
  begin
    WriteBits($F8 or (Value shr 24), 8);
    WriteBits($80 or ((Value shr 18) and $3F), 8);
    WriteBits($80 or ((Value shr 12) and $3F), 8);
    WriteBits($80 or ((Value shr 6) and $3F), 8);
    WriteBits($80 or (Value and $3F), 8);
  end
  else
  begin
    WriteBits($FC or (Value shr 30), 8);
    WriteBits($80 or ((Value shr 24) and $3F), 8);
    WriteBits($80 or ((Value shr 18) and $3F), 8);
    WriteBits($80 or ((Value shr 12) and $3F), 8);
    WriteBits($80 or ((Value shr 6) and $3F), 8);
    WriteBits($80 or (Value and $3F), 8);
  end;
end;

procedure TFlacBitWriter.ZeroPadToByte;
begin
  if (FBits and 7) <> 0 then
    WriteBits(0, 8 - (FBits and 7));
end;

function TFlacBitWriter.ByteAligned: Boolean;
begin
  Result := (FBits and 7) = 0;
end;

procedure TFlacBitWriter.FlushBytes;
begin
  while FBits >= 8 do
  begin
    Dec(FBits, 8);
    if FBytes + 1 > Length(FBuf) then
      Grow(1);
    FBuf[FBytes] := Byte(FAcc shr FBits);
    Inc(FBytes);
  end;
end;

{ ========================================================================
  TFlacEncoder
  ======================================================================== }

constructor TFlacEncoder.Create;
begin
  inherited Create;
  FChannels := 2;
  FBitsPerSample := 16;
  FSampleRate := 44100;
  FLevel := 5;
  FBlockSizeCfg := 0;
  FStreamableSubset := True;
  FBW := TFlacBitWriter.Create;
end;

destructor TFlacEncoder.Destroy;
begin
  FBW.Free;
  inherited Destroy;
end;

procedure TFlacEncoder.SetError(const Msg: string);
begin
  if not FFailed then
    FLastError := Msg;
  FFailed := True;
end;

procedure TFlacEncoder.ApplyLevel;
var
  L: Cardinal;
  P, PartsF: Single;
begin
  L := FLevel;
  if L > 8 then
    L := 8;
  FDoMidSide := CompressionLevels[L].MidSide;
  FLooseMidSide := CompressionLevels[L].Loose;
  FMaxLpcOrder := CompressionLevels[L].MaxLpcOrder;
  FMinPartOrder := 0;
  FMaxPartOrder := CompressionLevels[L].MaxPartitionOrder;
  SetLength(FApod, 1);
  FApod[0].AType := CompressionLevels[L].Apod;
  FApod[0].Parts := CompressionLevels[L].Parts;
  if FApod[0].AType = apTukey then
    FApod[0].P := 0.5
  else
  begin
    { libFLAC: (float)0.5 / parts, in float }
    P := 0.5;
    PartsF := FApod[0].Parts;
    FApod[0].P := P / PartsF;
  end;
end;

procedure TFlacEncoder.ResizeBuffers(NewBlockSize: Cardinal);
var
  I, J, Ch: Integer;
  RiceSize: Integer;
begin
  if NewBlockSize > FInputCapacity then
  begin
    if FMaxLpcOrder > 0 then
    begin
      SetLength(FWindows, Length(FApod));
      for I := 0 to High(FApod) do
        SetLength(FWindows[I], NewBlockSize);
      SetLength(FWindowed, NewBlockSize);
    end;
    for Ch := 0 to Integer(FChannels) - 1 do
    begin
      SetLength(FSignal[Ch], NewBlockSize + OVERREAD);
      for J := 0 to 1 do
        SetLength(FResidual[Ch][J], NewBlockSize);
    end;
    for Ch := 0 to 1 do
    begin
      SetLength(FSignalMS[Ch], NewBlockSize + OVERREAD);
      for J := 0 to 1 do
        SetLength(FResidualMS[Ch][J], NewBlockSize);
    end;
    SetLength(FSignal33, NewBlockSize + OVERREAD);
    RiceSize := 1 shl FMaxPartOrder;
    for Ch := 0 to FLAC_MAX_CHANNELS - 1 do
      for J := 0 to 1 do
        SetLength(FRice[Ch][J].Params, RiceSize);
    for Ch := 0 to 1 do
      for J := 0 to 1 do
        SetLength(FRiceMS[Ch][J].Params, RiceSize);
    for J := 0 to 1 do
      SetLength(FRiceExtra[J].Params, RiceSize);
    SetLength(FAbsSums, NewBlockSize * 2 + 64);
    FInputCapacity := NewBlockSize;
  end;
  if (FMaxLpcOrder > 0) and (NewBlockSize > 1) then
    for I := 0 to High(FApod) do
      WindowTukey(@FWindows[I][0], NewBlockSize, FApod[I].P);
end;

function TFlacEncoder.WriteBitBuffer(Samples: Cardinal): Boolean;
begin
  FBW.FlushBytes;
  Result := FWriter(FBW.FBuf[0], FBW.FBytes, Samples, FCurrentFrame);
  FBW.Clear;
  if not Result then
    SetError('write callback failed');
end;

procedure TFlacEncoder.WriteMetadata;
var
  VendorLen: Cardinal;
  I: Integer;
begin
  { stream sync }
  FBW.WriteBits($664C6143, 32); { 'fLaC' }
  WriteBitBuffer(0);
  { STREAMINFO, not last: a VORBIS_COMMENT always follows }
  FBW.WriteBits(0, 1);
  FBW.WriteBits(METADATA_TYPE_STREAMINFO, 7);
  FBW.WriteBits(34, 24);
  FBW.WriteBits(FBlockSize, 16);
  FBW.WriteBits(FBlockSize, 16);
  FBW.WriteBits(0, 24); { min frame size: unknown }
  FBW.WriteBits(0, 24); { max frame size: unknown }
  FBW.WriteBits(FSampleRate, 20);
  FBW.WriteBits(FChannels - 1, 3);
  FBW.WriteBits(FBitsPerSample - 1, 5);
  if FTotalSamplesEstimate >= (UInt64(1) shl 36) then
    FBW.WriteBits64(0, 36)
  else
    FBW.WriteBits64(FTotalSamplesEstimate, 36);
  for I := 0 to 15 do
    FBW.WriteBits(0, 8); { MD5 unknown }
  WriteBitBuffer(0);
  { empty VORBIS_COMMENT carrying the vendor string, last block }
  VendorLen := Length(FLAC_VENDOR_STRING);
  FBW.WriteBits(1, 1);
  FBW.WriteBits(METADATA_TYPE_VORBIS_COMMENT, 7);
  FBW.WriteBits(8 + VendorLen, 24);
  FBW.WriteLE32(VendorLen);
  FBW.WriteBytes(PByte(PAnsiChar(FLAC_VENDOR_STRING)), VendorLen);
  FBW.WriteLE32(0);
  WriteBitBuffer(0);
end;

function TFlacEncoder.Init(Writer: TFlacEncoderWriteEvent): Boolean;
var
  Fpu: TFpuGuard;
begin
  Result := False;
  if FInitialized then
  begin
    FLastError := 'already initialized';
    Exit;
  end;
  if not Assigned(Writer) then
  begin
    FLastError := 'invalid callbacks';
    Exit;
  end;
  ApplyLevel;
  if (FChannels = 0) or (FChannels > FLAC_MAX_CHANNELS) then
  begin
    FLastError := 'invalid number of channels';
    Exit;
  end;
  if FChannels <> 2 then
  begin
    FDoMidSide := False;
    FLooseMidSide := False;
  end
  else if not FDoMidSide then
    FLooseMidSide := False;
  if (FBitsPerSample < FLAC_MIN_BITS_PER_SAMPLE) or
    (FBitsPerSample > FLAC_MAX_BITS_PER_SAMPLE) then
  begin
    FLastError := 'invalid bits per sample';
    Exit;
  end;
  if FSampleRate > FLAC_MAX_SAMPLE_RATE then
  begin
    FLastError := 'invalid sample rate';
    Exit;
  end;
  FBlockSize := FBlockSizeCfg;
  if FBlockSize = 0 then
    if FMaxLpcOrder = 0 then
      FBlockSize := 1152
    else
      FBlockSize := 4096;
  if (FBlockSize < FLAC_MIN_BLOCK_SIZE) or (FBlockSize > FLAC_MAX_BLOCK_SIZE) then
  begin
    FLastError := 'invalid block size';
    Exit;
  end;
  if FBlockSize < FMaxLpcOrder then
  begin
    FLastError := 'block size too small for lpc order';
    Exit;
  end;
  { qlp coefficient precision (libFLAC's guess when left at 0) }
  if FBitsPerSample < 16 then
  begin
    FQlpPrecision := 2 + FBitsPerSample div 2;
    if FQlpPrecision < FLAC_MIN_QLP_COEFF_PRECISION then
      FQlpPrecision := FLAC_MIN_QLP_COEFF_PRECISION;
  end
  else if FBitsPerSample = 16 then
  begin
    if FBlockSize <= 192 then FQlpPrecision := 7
    else if FBlockSize <= 384 then FQlpPrecision := 8
    else if FBlockSize <= 576 then FQlpPrecision := 9
    else if FBlockSize <= 1152 then FQlpPrecision := 10
    else if FBlockSize <= 2304 then FQlpPrecision := 11
    else if FBlockSize <= 4608 then FQlpPrecision := 12
    else FQlpPrecision := 13;
  end
  else
  begin
    if FBlockSize <= 384 then
      FQlpPrecision := FLAC_MAX_QLP_COEFF_PRECISION - 2
    else if FBlockSize <= 1152 then
      FQlpPrecision := FLAC_MAX_QLP_COEFF_PRECISION - 1
    else
      FQlpPrecision := FLAC_MAX_QLP_COEFF_PRECISION;
  end;
  if FStreamableSubset then
  begin
    if (FBlockSize > 16384) or ((FSampleRate <= 48000) and (FBlockSize > 4608)) or
      (FSampleRate >= 655360) or ((FSampleRate >= 65536) and
      (FSampleRate mod 10 <> 0)) or
      not (FBitsPerSample in [8, 12, 16, 20, 24, 32]) or
      (FMaxPartOrder > FLAC_SUBSET_MAX_RICE_PARTITION_ORDER) or
      ((FSampleRate <= 48000) and ((FBlockSize > FLAC_SUBSET_MAX_BLOCK_SIZE_48000HZ)
      or (FMaxLpcOrder > FLAC_SUBSET_MAX_LPC_ORDER_48000HZ))) then
    begin
      FLastError := 'settings not in the streamable subset';
      Exit;
    end;
  end;
  if FMaxPartOrder >= 16 then
    FMaxPartOrder := 15;
  if FMinPartOrder >= FMaxPartOrder then
    FMinPartOrder := FMaxPartOrder;

  FWriter := Writer;
  FCurrentSample := 0;
  FCurrentFrame := 0;
  FInputCapacity := 0;
  FFailed := False;
  FLastError := '';
  Fpu.Enter;
  try
    ResizeBuffers(FBlockSize);
  finally
    Fpu.Leave;
  end;
  FBW.Clear;
  FInitialized := True;
  WriteMetadata;
  Result := not FFailed;
end;

function TFlacEncoder.ProcessInterleaved(Buffer: PInteger;
  Samples: Cardinal): Boolean;
var
  I, J, K, Ch: Cardinal;
  SampleMax, SampleMin, V: Integer;
  Fpu: TFpuGuard;
begin
  Result := False;
  if (not FInitialized) or FFailed then
    Exit;
  SampleMax := High(Integer) shr (32 - FBitsPerSample);
  SampleMin := Sar32(Low(Integer), 32 - FBitsPerSample);
  J := 0;
  K := 0;
  Fpu.Enter;
  try
    repeat
      I := FCurrentSample;
      while (I <= FBlockSize) and (J < Samples) do
      begin
        for Ch := 0 to FChannels - 1 do
        begin
          V := Buffer[K];
          if (V < SampleMin) or (V > SampleMax) then
          begin
            SetError('sample value out of range');
            Exit;
          end;
          FSignal[Ch][I] := V;
          Inc(K);
        end;
        Inc(I);
        Inc(J);
      end;
      FCurrentSample := I;
      { a full block plus one look-ahead sample: process the block }
      if I > FBlockSize then
      begin
        if not ProcessFrame then
          Exit;
        for Ch := 0 to FChannels - 1 do
          FSignal[Ch][0] := FSignal[Ch][FBlockSize];
        FCurrentSample := 1;
      end;
    until J >= Samples;
  finally
    Fpu.Leave;
  end;
  Result := True;
end;

function TFlacEncoder.Finish: Boolean;
var
  Fpu: TFpuGuard;
begin
  Result := False;
  if not FInitialized then
    Exit;
  FInitialized := False;
  if FFailed then
    Exit;
  if FCurrentSample <> 0 then
  begin
    Fpu.Enter;
    try
      FBlockSize := FCurrentSample;
      ResizeBuffers(FBlockSize);
      if not ProcessFrame then
        Exit;
    finally
      Fpu.Leave;
    end;
  end;
  Result := not FFailed;
end;

function TFlacEncoder.ProcessFrame: Boolean;
var
  Crc: Word;
begin
  Result := False;
  ProcessSubframes;
  if FFailed then
    Exit;
  FBW.ZeroPadToByte;
  FBW.FlushBytes;
  Crc := CRC16(@FBW.FBuf[0], FBW.FBytes);
  FBW.WriteBits(Crc, 16);
  if not WriteBitBuffer(FBlockSize) then
    Exit;
  FCurrentSample := 0;
  Inc(FCurrentFrame);
  Result := True;
end;

procedure TFlacEncoder.AddFrameHeader(ChannelAssignment: Cardinal);
var
  U, BlockHint, RateHint: Cardinal;
  Crc: Byte;
begin
  FBW.WriteBits($3FFE, 14); { sync }
  FBW.WriteBits(0, 1); { reserved }
  FBW.WriteBits(0, 1); { fixed block size }
  BlockHint := 0;
  case FBlockSize of
    192: U := 1;
    576: U := 2;
    1152: U := 3;
    2304: U := 4;
    4608: U := 5;
    256: U := 8;
    512: U := 9;
    1024: U := 10;
    2048: U := 11;
    4096: U := 12;
    8192: U := 13;
    16384: U := 14;
    32768: U := 15;
  else
    if FBlockSize <= $100 then
      U := 6
    else
      U := 7;
    BlockHint := U;
  end;
  FBW.WriteBits(U, 4);
  RateHint := 0;
  case FSampleRate of
    88200: U := 1;
    176400: U := 2;
    192000: U := 3;
    8000: U := 4;
    16000: U := 5;
    22050: U := 6;
    24000: U := 7;
    32000: U := 8;
    44100: U := 9;
    48000: U := 10;
    96000: U := 11;
  else
    if (FSampleRate <= 255000) and (FSampleRate mod 1000 = 0) then
      U := 12
    else if (FSampleRate <= 655350) and (FSampleRate mod 10 = 0) then
      U := 14
    else if FSampleRate <= $FFFF then
      U := 13
    else
      U := 0;
    RateHint := U;
  end;
  FBW.WriteBits(U, 4);
  case ChannelAssignment of
    CHANNEL_ASSIGNMENT_LEFT_SIDE: U := 8;
    CHANNEL_ASSIGNMENT_RIGHT_SIDE: U := 9;
    CHANNEL_ASSIGNMENT_MID_SIDE: U := 10;
  else
    U := FChannels - 1;
  end;
  FBW.WriteBits(U, 4);
  case FBitsPerSample of
    8: U := 1;
    12: U := 2;
    16: U := 4;
    20: U := 5;
    24: U := 6;
    32: U := 7;
  else
    U := 0;
  end;
  FBW.WriteBits(U, 3);
  FBW.WriteBits(0, 1);
  FBW.WriteUTF8_32(FCurrentFrame);
  if BlockHint <> 0 then
    if BlockHint = 6 then
      FBW.WriteBits(FBlockSize - 1, 8)
    else
      FBW.WriteBits(FBlockSize - 1, 16);
  case RateHint of
    12: FBW.WriteBits(FSampleRate div 1000, 8);
    13: FBW.WriteBits(FSampleRate, 16);
    14: FBW.WriteBits(FSampleRate div 10, 16);
  end;
  FBW.FlushBytes;
  Crc := CRC8(@FBW.FBuf[0], FBW.FBytes);
  FBW.WriteBits(Crc, 8);
end;

procedure TFlacEncoder.ProcessSubframes;
var
  MinPO, MaxPO, Ch, W, I: Cardinal;
  DoIndependent, DoMidSide: Boolean;
  ChannelAssignment: Cardinal;
  SumAbsLR, SumAbsMS: UInt64;
  PL, PR: Integer;
  PL64, PR64: Int64;
  Bits: array [0 .. 3] of Cardinal;
  MinBits: Cardinal;
  CA: Integer;
  LeftSub, RightSub: PEncSubframe;
  LeftBps, RightBps: Cardinal;
  S0, S1: PInteger;
  Sig: PInteger;
  Sig64: PInt64;
begin
  MaxPO := MaxRicePartitionOrderFromBlocksize(FBlockSize);
  if MaxPO > FMaxPartOrder then
    MaxPO := FMaxPartOrder;
  MinPO := FMinPartOrder;
  if MinPO > MaxPO then
    MinPO := MaxPO;
  ChannelAssignment := CHANNEL_ASSIGNMENT_INDEPENDENT;

  if FDoMidSide then
  begin
    if FLooseMidSide then
    begin
      SumAbsLR := 0;
      SumAbsMS := 0;
      S0 := @FSignal[0][0];
      S1 := @FSignal[1][0];
      if FBitsPerSample < 25 then
      begin
        for I := 1 to FBlockSize - 1 do
        begin
          PL := Integer(S0[I] - S0[I - 1]);
          PR := Integer(S1[I] - S1[I - 1]);
          SumAbsLR := SumAbsLR + Cardinal(Abs(PL)) + Cardinal(Abs(PR));
          SumAbsMS := SumAbsMS + Cardinal(Abs(Sar32(Integer(PL + PR), 1))) +
            Cardinal(Abs(Integer(PL - PR)));
        end;
      end
      else
      begin
        for I := 1 to FBlockSize - 1 do
        begin
          PL64 := Int64(S0[I]) - S0[I - 1];
          PR64 := Int64(S1[I]) - S1[I - 1];
          SumAbsLR := SumAbsLR + LocalAbs64(PL64) + LocalAbs64(PR64);
          SumAbsMS := SumAbsMS + LocalAbs64(Sar64(PL64 + PR64, 1)) +
            LocalAbs64(PL64 - PR64);
        end;
      end;
      if SumAbsLR < SumAbsMS then
      begin
        DoIndependent := True;
        DoMidSide := False;
        ChannelAssignment := CHANNEL_ASSIGNMENT_INDEPENDENT;
      end
      else
      begin
        DoIndependent := False;
        DoMidSide := True;
        ChannelAssignment := CHANNEL_ASSIGNMENT_MID_SIDE;
      end;
    end
    else
    begin
      DoIndependent := True;
      DoMidSide := True;
    end;
  end
  else
  begin
    DoIndependent := True;
    DoMidSide := False;
  end;

  if DoMidSide then
  begin
    S0 := @FSignal[0][0];
    S1 := @FSignal[1][0];
    if FBitsPerSample < 32 then
      for I := 0 to FBlockSize - 1 do
      begin
        FSignalMS[1][I] := Integer(S0[I] - S1[I]);
        FSignalMS[0][I] := Sar32(Integer(S0[I] + S1[I]), 1);
      end
    else
      for I := 0 to FBlockSize do
      begin
        FSignal33[I] := Int64(S0[I]) - S1[I];
        FSignalMS[0][I] := Integer(Sar64(Int64(S0[I]) + S1[I], 1));
      end;
  end;

  { wasted bits; effective bps per subframe }
  if DoIndependent then
    for Ch := 0 to FChannels - 1 do
    begin
      W := GetWastedBits(@FSignal[Ch][0], FBlockSize);
      if W > FBitsPerSample then
        W := FBitsPerSample;
      FSub[Ch][0].WastedBits := W;
      FSub[Ch][1].WastedBits := W;
      FSubBps[Ch] := FBitsPerSample - W;
    end;
  if DoMidSide then
    for Ch := 0 to 1 do
    begin
      if (FBitsPerSample < 32) or (Ch = 0) then
        W := GetWastedBits(@FSignalMS[Ch][0], FBlockSize)
      else
        W := GetWastedBitsWide(@FSignal33[0], @FSignalMS[Ch][0], FBlockSize);
      if W > FBitsPerSample then
        W := FBitsPerSample;
      FSubMS[Ch][0].WastedBits := W;
      FSubMS[Ch][1].WastedBits := W;
      FSubBpsMS[Ch] := FBitsPerSample - W + Ord(Ch = 1);
    end;

  if DoIndependent then
    for Ch := 0 to FChannels - 1 do
      ProcessSubframe(MinPO, MaxPO, FSubBps[Ch], @FSignal[Ch][0], nil,
        @FSub[Ch], @FRice[Ch], @FResidual[Ch], FBest[Ch], FBestBits[Ch]);

  if DoMidSide then
    for Ch := 0 to 1 do
    begin
      if FSubBpsMS[Ch] <= 32 then
      begin
        Sig := @FSignalMS[Ch][0];
        Sig64 := nil;
      end
      else
      begin
        Sig := nil;
        Sig64 := @FSignal33[0];
      end;
      ProcessSubframe(MinPO, MaxPO, FSubBpsMS[Ch], Sig, Sig64, @FSubMS[Ch],
        @FRiceMS[Ch], @FResidualMS[Ch], FBestMS[Ch], FBestBitsMS[Ch]);
    end;

  { compose the frame }
  if (DoIndependent and DoMidSide) or FLooseMidSide then
  begin
    if not FLooseMidSide then
    begin
      Bits[CHANNEL_ASSIGNMENT_INDEPENDENT] := FBestBits[0] + FBestBits[1];
      Bits[CHANNEL_ASSIGNMENT_LEFT_SIDE] := FBestBits[0] + FBestBitsMS[1];
      Bits[CHANNEL_ASSIGNMENT_RIGHT_SIDE] := FBestBits[1] + FBestBitsMS[1];
      Bits[CHANNEL_ASSIGNMENT_MID_SIDE] := FBestBitsMS[0] + FBestBitsMS[1];
      ChannelAssignment := CHANNEL_ASSIGNMENT_INDEPENDENT;
      MinBits := Bits[ChannelAssignment];
      for CA := 1 to 3 do
        if Bits[CA] < MinBits then
        begin
          MinBits := Bits[CA];
          ChannelAssignment := CA;
        end;
    end;
    AddFrameHeader(ChannelAssignment);
    case ChannelAssignment of
      CHANNEL_ASSIGNMENT_LEFT_SIDE:
        begin
          LeftSub := @FSub[0][FBest[0]];
          RightSub := @FSubMS[1][FBestMS[1]];
          LeftBps := FSubBps[0];
          RightBps := FSubBpsMS[1];
        end;
      CHANNEL_ASSIGNMENT_RIGHT_SIDE:
        begin
          LeftSub := @FSubMS[1][FBestMS[1]];
          RightSub := @FSub[1][FBest[1]];
          LeftBps := FSubBpsMS[1];
          RightBps := FSubBps[1];
        end;
      CHANNEL_ASSIGNMENT_MID_SIDE:
        begin
          LeftSub := @FSubMS[0][FBestMS[0]];
          RightSub := @FSubMS[1][FBestMS[1]];
          LeftBps := FSubBpsMS[0];
          RightBps := FSubBpsMS[1];
        end;
    else
      begin
        LeftSub := @FSub[0][FBest[0]];
        RightSub := @FSub[1][FBest[1]];
        LeftBps := FSubBps[0];
        RightBps := FSubBps[1];
      end;
    end;
    AddSubframe(FBlockSize, LeftBps, LeftSub);
    AddSubframe(FBlockSize, RightBps, RightSub);
  end
  else
  begin
    AddFrameHeader(CHANNEL_ASSIGNMENT_INDEPENDENT);
    for Ch := 0 to FChannels - 1 do
      AddSubframe(FBlockSize, FSubBps[Ch], @FSub[Ch][FBest[Ch]]);
  end;
end;

type
  TApplyApodState = record
    A, B, C: Cardinal;
    AutocRoot: array [0 .. FLAC_MAX_LPC_ORDER] of Double;
    Autoc: array [0 .. FLAC_MAX_LPC_ORDER] of Double;
  end;

procedure SetNextSubdivideTukey(Parts: Integer; var Apodizations,
  CurrentDepth, CurrentPart: Cardinal);
begin
  if CurrentDepth = 2 then
  begin
    if CurrentPart = 0 then
      CurrentPart := 2
    else
    begin
      CurrentPart := 0;
      Inc(CurrentDepth);
    end;
  end
  else if CurrentPart < (2 * CurrentDepth - 1) then
    Inc(CurrentPart)
  else
  begin
    CurrentPart := 0;
    Inc(CurrentDepth);
  end;
  if CurrentDepth > Cardinal(Parts) then
  begin
    Inc(Apodizations);
    CurrentDepth := 1;
    CurrentPart := 0;
  end;
end;

procedure TFlacEncoder.ProcessSubframe(MinPO, MaxPO, SubBps: Cardinal;
  Sig32: PInteger; Sig64: PInt64; Subs: PSubframePair; Rice: PRicePair;
  Res: PResPair; out BestIdx, BestBits: Cardinal);
var
  FixedRbps: array [0 .. FLAC_MAX_FIXED_ORDER] of Single;
  LpcError: array [0 .. FLAC_MAX_LPC_ORDER - 1] of Double;
  St: TApplyApodState;
  BlockSize, RiceLimit, Candidate, Best, BestB: Cardinal;
  GuessFixedOrder, FixedOrder, MinFixed, MaxFixed: Cardinal;
  MaxLpcOrder, MaxThis, GuessLpcOrder, LpcOrder: Cardinal;
  I: Cardinal;
  IsConstant: Boolean;
  LpcBits: Double;
  Cur: ^TApodization;
  Ok: Boolean;
  SubBpsF: Single;
begin
  BlockSize := FBlockSize;
  SubBpsF := SubBps;
  if FBitsPerSample > 16 then
    RiceLimit := RICE2_ESCAPE_PARAMETER
  else
    RiceLimit := RICE_ESCAPE_PARAMETER;

  { verbatim is the baseline }
  Best := 0;
  with Subs^[Best] do
  begin
    SType := sfVerbatim;
    VerbIs64 := SubBps > 32;
    Verb32 := Sig32;
    Verb64 := Sig64;
    BestB := SUBFRAME_HEADER_LEN + WastedBits + BlockSize * SubBps;
  end;

  if BlockSize > FLAC_MAX_FIXED_ORDER then
  begin
    IsConstant := False;
    if SubBps < 28 then
    begin
      if SubBps + ILog2((BlockSize - FLAC_MAX_FIXED_ORDER) * 17) < 32 then
        GuessFixedOrder := FixedBestPredictor(Sig32 + FLAC_MAX_FIXED_ORDER,
          BlockSize - FLAC_MAX_FIXED_ORDER, @FixedRbps[0])
      else
        GuessFixedOrder := FixedBestPredictorWide(Sig32 + FLAC_MAX_FIXED_ORDER,
          BlockSize - FLAC_MAX_FIXED_ORDER, @FixedRbps[0]);
    end
    else if SubBps <= 32 then
      GuessFixedOrder := FixedBestPredictorLimit(Sig32 + FLAC_MAX_FIXED_ORDER,
        nil, BlockSize - FLAC_MAX_FIXED_ORDER, @FixedRbps[0])
    else
      GuessFixedOrder := FixedBestPredictorLimit(nil,
        Sig64 + FLAC_MAX_FIXED_ORDER, BlockSize - FLAC_MAX_FIXED_ORDER,
        @FixedRbps[0]);

    { constant subframe? }
    if FixedRbps[1] = 0.0 then
    begin
      IsConstant := True;
      if SubBps <= 32 then
      begin
        for I := 1 to BlockSize - 1 do
          if Sig32[0] <> Sig32[I] then
          begin
            IsConstant := False;
            Break;
          end;
      end
      else
        for I := 1 to BlockSize - 1 do
          if Sig64[0] <> Sig64[I] then
          begin
            IsConstant := False;
            Break;
          end;
    end;

    if IsConstant then
    begin
      with Subs^[1 - Best] do
      begin
        SType := sfConstant;
        if SubBps <= 32 then
          ConstValue := Sig32[0]
        else
          ConstValue := Sig64[0];
        Candidate := SUBFRAME_HEADER_LEN + WastedBits + SubBps;
      end;
      if Candidate < BestB then
      begin
        Best := 1 - Best;
        BestB := Candidate;
      end;
    end
    else
    begin
      { fixed predictor (guessed order only) }
      MinFixed := GuessFixedOrder;
      MaxFixed := GuessFixedOrder;
      if MaxFixed >= BlockSize then
        MaxFixed := BlockSize - 1;
      for FixedOrder := MinFixed to MaxFixed do
      begin
        if FixedRbps[FixedOrder] >= SubBpsF then
          Continue;
        Candidate := EvaluateFixed(Sig32, Sig64, @Res^[1 - Best][0], BlockSize,
          SubBps, FixedOrder, RiceLimit, MinPO, MaxPO, @Subs^[1 - Best],
          @Rice^[1 - Best]);
        if Candidate < BestB then
        begin
          Best := 1 - Best;
          BestB := Candidate;
        end;
      end;

      { LPC }
      if FMaxLpcOrder > 0 then
      begin
        if FMaxLpcOrder >= BlockSize then
          MaxLpcOrder := BlockSize - 1
        else
          MaxLpcOrder := FMaxLpcOrder;
        if MaxLpcOrder > 0 then
        begin
          St.A := 0;
          St.B := 1;
          St.C := 0;
          while St.A < Cardinal(Length(FApod)) do
          begin
            MaxThis := MaxLpcOrder;
            { --- apply_apodization_ --- }
            Cur := @FApod[St.A];
            Ok := True;
            if St.B = 1 then
            begin
              if SubBps <= 32 then
                LpcWindowData(Sig32, @FWindows[St.A][0], @FWindowed[0], BlockSize)
              else
                LpcWindowDataWide(Sig64, @FWindows[St.A][0], @FWindowed[0],
                  BlockSize);
              LpcAutocorrelation(@FWindowed[0], BlockSize, MaxThis + 1,
                @St.Autoc[0]);
              if Cur^.AType = apSubdivideTukey then
              begin
                { libFLAC copies only MaxThis entries (not MaxThis+1) }
                Move(St.Autoc[0], St.AutocRoot[0], MaxThis * SizeOf(Double));
                Inc(St.B);
              end
              else
                Inc(St.A);
            end
            else
            begin
              if BlockSize div St.B <= FLAC_MAX_LPC_ORDER then
              begin
                SetNextSubdivideTukey(Cur^.Parts, St.A, St.B, St.C);
                Continue;
              end;
              if (St.C mod 2) = 0 then
              begin
                LpcWindowDataPartial(Sig32, Sig64, @FWindows[St.A][0],
                  @FWindowed[0], BlockSize, BlockSize div St.B div 2,
                  (St.C div 2 * BlockSize) div St.B);
                LpcAutocorrelation(@FWindowed[0], BlockSize div St.B,
                  MaxThis + 1, @St.Autoc[0]);
              end
              else
                for I := 0 to MaxThis - 1 do
                  St.Autoc[I] := St.AutocRoot[I] - St.Autoc[I];
              SetNextSubdivideTukey(Cur^.Parts, St.A, St.B, St.C);
            end;
            if St.Autoc[0] = 0.0 then
              Ok := False
            else
            begin
              LpcComputeLpCoefficients(@St.Autoc[0], MaxThis, @FLpCoeff,
                @LpcError[0]);
              GuessLpcOrder := LpcComputeBestOrder(@LpcError[0], MaxThis,
                BlockSize, SubBps + FQlpPrecision);
            end;
            if not Ok then
              Continue;
            { --- end apply_apodization_ --- }
            LpcOrder := GuessLpcOrder;
            LpcBits := LpcExpectedBits(LpcError[LpcOrder - 1],
              BlockSize - LpcOrder);
            if LpcBits >= SubBps then
              Continue;
            Candidate := EvaluateLpc(Sig32, Sig64, @Res^[1 - Best][0],
              @FLpCoeff[LpcOrder - 1][0], BlockSize, SubBps, LpcOrder,
              FQlpPrecision, RiceLimit, MinPO, MaxPO, @Subs^[1 - Best],
              @Rice^[1 - Best]);
            if (Candidate > 0) and (Candidate < BestB) then
            begin
              Best := 1 - Best;
              BestB := Candidate;
            end;
          end;
        end;
      end;
    end;
  end;

  if BestB = $FFFFFFFF then
  begin
    Best := 0;
    with Subs^[0] do
    begin
      SType := sfVerbatim;
      VerbIs64 := SubBps > 32;
      Verb32 := Sig32;
      Verb64 := Sig64;
      BestB := SUBFRAME_HEADER_LEN + WastedBits + BlockSize * SubBps;
    end;
  end;
  BestIdx := Best;
  BestBits := BestB;
end;

function TFlacEncoder.EvaluateFixed(Sig32: PInteger; Sig64: PInt64;
  Residual: PInteger; BlockSize, SubBps, Order, RiceLimit, MinPO,
  MaxPO: Cardinal; Sub: PEncSubframe; Rice: PRiceContents): Cardinal;
var
  ResidualSamples, ResidualBits: Cardinal;
  I: Integer;
begin
  ResidualSamples := BlockSize - Order;
  if SubBps + Order <= 32 then
    FixedResidual32(Sig32 + Order, ResidualSamples, Order, Residual)
  else if SubBps <= 32 then
    FixedResidualWide(Sig32 + Order, ResidualSamples, Order, Residual)
  else
    FixedResidual33(Sig64 + Order, ResidualSamples, Order, Residual);
  Sub^.SType := sfFixed;
  Sub^.Rice2 := False;
  Sub^.Contents := Rice;
  Sub^.Residual := Residual;
  ResidualBits := FindBestPartitionOrder(Residual, ResidualSamples, Order,
    RiceLimit, MinPO, MaxPO, SubBps, Sub);
  Sub^.Order := Order;
  for I := 0 to Integer(Order) - 1 do
    if SubBps <= 32 then
      Sub^.Warmup[I] := Sig32[I]
    else
      Sub^.Warmup[I] := Sig64[I];
  Result := SUBFRAME_HEADER_LEN + Sub^.WastedBits + Order * SubBps;
  if ResidualBits < $FFFFFFFF - Result then
    Inc(Result, ResidualBits)
  else
    Result := $FFFFFFFF;
end;

function TFlacEncoder.EvaluateLpc(Sig32: PInteger; Sig64: PInt64;
  Residual: PInteger; LpCoeff: PSingle; BlockSize, SubBps, Order, Precision,
  RiceLimit, MinPO, MaxPO: Cardinal; Sub: PEncSubframe;
  Rice: PRiceContents): Cardinal;
var
  Qlp: array [0 .. FLAC_MAX_LPC_ORDER - 1] of Integer;
  ResidualSamples, ResidualBits: Cardinal;
  I: Integer;
  Quantization: Integer;
begin
  ResidualSamples := BlockSize - Order;
  if SubBps <= 17 then
    if Precision > 32 - SubBps - ILog2(Order) then
      Precision := 32 - SubBps - ILog2(Order);
  FillChar(Qlp, SizeOf(Qlp), 0);
  if LpcQuantizeCoefficients(LpCoeff, Order, Precision, @Qlp[0],
    Quantization) <> 0 then
    Exit(0);
  if LpcMaxResidualBps(SubBps, @Qlp[0], Order, Quantization) > 32 then
  begin
    if SubBps <= 32 then
    begin
      if not LpcResidualLimit(Sig32 + Order, nil, ResidualSamples, @Qlp[0],
        Order, Quantization, Residual) then
        Exit(0);
    end
    else if not LpcResidualLimit(nil, Sig64 + Order, ResidualSamples, @Qlp[0],
      Order, Quantization, Residual) then
      Exit(0);
  end
  else if LpcMaxPredictionBeforeShiftBps(SubBps, @Qlp[0], Order) <= 32 then
    LpcResidual32(Sig32 + Order, ResidualSamples, @Qlp[0], Order,
      Quantization, Residual)
  else
    LpcResidualWide(Sig32 + Order, ResidualSamples, @Qlp[0], Order,
      Quantization, Residual);

  Sub^.SType := sfLpc;
  Sub^.Rice2 := False;
  Sub^.Contents := Rice;
  Sub^.Residual := Residual;
  ResidualBits := FindBestPartitionOrder(Residual, ResidualSamples, Order,
    RiceLimit, MinPO, MaxPO, SubBps, Sub);
  Sub^.Order := Order;
  Sub^.QlpPrecision := Precision;
  Sub^.QuantLevel := Quantization;
  Move(Qlp, Sub^.Qlp, SizeOf(Qlp));
  for I := 0 to Integer(Order) - 1 do
    if SubBps <= 32 then
      Sub^.Warmup[I] := Sig32[I]
    else
      Sub^.Warmup[I] := Sig64[I];
  Result := SUBFRAME_HEADER_LEN + Sub^.WastedBits + QLP_COEFF_PRECISION_LEN +
    QLP_SHIFT_LEN + Order * (Precision + SubBps);
  if ResidualBits < $FFFFFFFF - Result then
    Inc(Result, ResidualBits)
  else
    Result := $FFFFFFFF;
end;

function TFlacEncoder.FindBestPartitionOrder(Residual: PInteger;
  ResidualSamples, PredictorOrder, RiceLimit, MinPO, MaxPO, Bps: Cardinal;
  Sub: PEncSubframe): Cardinal;
var
  ResidualBits, BestResidualBits, BestIndex, BestPO, BlockSize, Sum, P: Cardinal;
  PO: Integer;
begin
  BestResidualBits := 0;
  BestIndex := 0;
  BestPO := 0;
  BlockSize := ResidualSamples + PredictorOrder;
  MaxPO := MaxRicePartitionOrderLimited(MaxPO, BlockSize, PredictorOrder);
  if MinPO > MaxPO then
    MinPO := MaxPO;
  PrecomputePartitionSums(Residual, @FAbsSums[0], ResidualSamples,
    PredictorOrder, MinPO, MaxPO, Bps);
  Sum := 0;
  PO := Integer(MaxPO);
  while PO >= Integer(MinPO) do
  begin
    if not SetPartitionedRice(@FAbsSums[Sum], ResidualSamples, PredictorOrder,
      RiceLimit, Cardinal(PO), FRiceExtra[1 - BestIndex], ResidualBits) then
      Break;
    Inc(Sum, Cardinal(1) shl PO);
    if (BestResidualBits = 0) or (ResidualBits < BestResidualBits) then
    begin
      BestResidualBits := ResidualBits;
      BestIndex := 1 - BestIndex;
      BestPO := Cardinal(PO);
    end;
    Dec(PO);
  end;
  Sub^.PartitionOrder := BestPO;
  Move(FRiceExtra[BestIndex].Params[0], Sub^.Contents^.Params[0],
    SizeOf(Cardinal) * (1 shl BestPO));
  for P := 0 to (Cardinal(1) shl BestPO) - 1 do
    if Sub^.Contents^.Params[P] >= RICE_ESCAPE_PARAMETER then
    begin
      Sub^.Rice2 := True;
      Break;
    end;
  Result := BestResidualBits;
end;

procedure TFlacEncoder.AddSubframe(BlockSize, SubBps: Cardinal;
  Sub: PEncSubframe);
var
  I: Integer;
  P, Partitions, PartitionSamples, DefaultSamples, K, KLast, PLen,
    ResidualSamples: Cardinal;
  Wflag: Cardinal;
begin
  if Sub^.WastedBits > 0 then
    Wflag := 1
  else
    Wflag := 0;
  case Sub^.SType of
    sfConstant:
      begin
        FBW.WriteBits($00 or Wflag, SUBFRAME_HEADER_LEN);
        if Wflag <> 0 then
          FBW.WriteUnary(Sub^.WastedBits - 1);
        FBW.WriteRawInt64(Sub^.ConstValue, SubBps);
      end;
    sfVerbatim:
      begin
        FBW.WriteBits($02 or Wflag, SUBFRAME_HEADER_LEN);
        if Wflag <> 0 then
          FBW.WriteUnary(Sub^.WastedBits - 1);
        if not Sub^.VerbIs64 then
          for I := 0 to Integer(BlockSize) - 1 do
            FBW.WriteRawInt32(Sub^.Verb32[I], SubBps)
        else
          for I := 0 to Integer(BlockSize) - 1 do
            FBW.WriteRawInt64(Sub^.Verb64[I], SubBps);
      end;
    sfFixed, sfLpc:
      begin
        if Sub^.SType = sfFixed then
          FBW.WriteBits($10 or (Sub^.Order shl 1) or Wflag, SUBFRAME_HEADER_LEN)
        else
          FBW.WriteBits($40 or ((Sub^.Order - 1) shl 1) or Wflag,
            SUBFRAME_HEADER_LEN);
        if Wflag <> 0 then
          FBW.WriteUnary(Sub^.WastedBits - 1);
        for I := 0 to Integer(Sub^.Order) - 1 do
          FBW.WriteRawInt64(Sub^.Warmup[I], SubBps);
        if Sub^.SType = sfLpc then
        begin
          FBW.WriteBits(Sub^.QlpPrecision - 1, QLP_COEFF_PRECISION_LEN);
          FBW.WriteRawInt32(Sub^.QuantLevel, QLP_SHIFT_LEN);
          for I := 0 to Integer(Sub^.Order) - 1 do
            FBW.WriteRawInt32(Sub^.Qlp[I], Sub^.QlpPrecision);
        end;
        { entropy coding method }
        FBW.WriteBits(Ord(Sub^.Rice2), ENTROPY_TYPE_LEN);
        FBW.WriteBits(Sub^.PartitionOrder, RICE_ORDER_LEN);
        if Sub^.Rice2 then
          PLen := RICE2_PARAMETER_LEN
        else
          PLen := RICE_PARAMETER_LEN;
        ResidualSamples := BlockSize - Sub^.Order;
        if Sub^.PartitionOrder = 0 then
        begin
          FBW.WriteBits(Sub^.Contents^.Params[0], PLen);
          FBW.WriteRiceSignedBlock(Sub^.Residual, ResidualSamples,
            Sub^.Contents^.Params[0]);
        end
        else
        begin
          Partitions := Cardinal(1) shl Sub^.PartitionOrder;
          DefaultSamples := (ResidualSamples + Sub^.Order) shr Sub^.PartitionOrder;
          K := 0;
          KLast := 0;
          for P := 0 to Partitions - 1 do
          begin
            PartitionSamples := DefaultSamples;
            if P = 0 then
              Dec(PartitionSamples, Sub^.Order);
            Inc(K, PartitionSamples);
            FBW.WriteBits(Sub^.Contents^.Params[P], PLen);
            FBW.WriteRiceSignedBlock(Sub^.Residual + KLast, K - KLast,
              Sub^.Contents^.Params[P]);
            KLast := K;
          end;
        end;
      end;
  end;
end;

end.

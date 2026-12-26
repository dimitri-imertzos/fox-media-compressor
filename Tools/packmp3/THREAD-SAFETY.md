# packMP3 native port — thread-safety refactor

## What changed

All the engine state that used to live in unit-level `var` blocks now lives in
one class, **`TPackMp3Ctx`**, declared in `PackMp3Engine.pas`. Forty-two
routines take it as their first parameter. Nothing mutable is shared between
calls any more, so N threads can each drive their own context on their own MP3
stream with no locking.

731 references were rewritten. The three files below are unchanged and need no
action: `AriCoder.pas`, `BitOps.pas`, `HuffMp3.pas`, plus the two table units
`HuffMp3Tbl.pas` and `PMp3Tbl.pas`. They were already state-free — plain
classes over read-only `const` tables.

### What moved into `TPackMp3Ctx`

| Was a global in | Fields |
|---|---|
| `PackMp3Engine` | `ErrorLevel`, `ErrorMessage` |
| `PackMp3Coders` | `firstframe`, `lastframe`, `g_nframes`, `g_nchannels`, `g_samplerate`, `g_bitrate`, `gg_context`, all 23 `i_*`, `main_data`, `main_data_size`, `data_before/after` (+ sizes), `mp3filesize`, `n_bad_first`, `unmute_data`, `unmute_data_size` |
| `PackMp3Reader` | `af_lastgranule`, `af_n` (the C statics of `mp3_append_frame`) |
| `PackMp3MainData` | `lame_pred`, `lame_str`, `lame_str_len`, `lame_bit`, `lame_alt_pred` (the C statics of `pmp_predict_lame_anc`) |
| `PackMp3Archive` | `pmp_archive_version` |

`PNA_BUF_SIZE` and `LAME_STR_SIZE` moved from `PackMp3MainData` to
`PackMp3Engine`, because they size fields of the context.

### One rename

packmp3.cpp calls its arithmetic-model context variable `ctx`. That name is now
the engine-state parameter, so the local became **`mctx`** (model context) in
the eight routines in `PackMp3Coders` that used it. Nothing else was touched.

## New API

```pascal
type
  TPackMp3 = class
    constructor Create;
    destructor  Destroy; override;
    function Compress  (InBuff: PByte; InSize: Cardinal;
                        out OutBuff: PByte; out OutSize: Cardinal): Boolean;
    function Decompress(InBuff: PByte; InSize: Cardinal;
                        out OutBuff: PByte; out OutSize: Cardinal): Boolean;
    function LastError: string;
    procedure Reset;
    property Ctx: TPackMp3Ctx read FCtx;   // i_bitrate, g_nframes, ...
  end;
```

One instance per thread (or per detected stream). Instances are independent;
a single instance must not be touched by two threads at once.

The old free functions still exist and still have their original signatures,
but they now build a private context per call, so they are reentrant:

```pascal
function CompressWithPackmp3  (InBuff; InSize; out OutBuff; out OutSize): Boolean; overload;
function CompressWithPackmp3  (InBuff; InSize; out OutBuff; out OutSize;
                               out ErrMsg: string): Boolean; overload;
function DecompressWithPackmp3(...): Boolean;  { same two shapes }
procedure FreePackmp3Buffer(var Buff: PByte);
function LastPackmp3Error: string;
```

`LastPackmp3Error` is backed by a thread-local `AnsiChar` buffer, not a global
string — a global would be a race the moment two threads failed at once, and a
`threadvar` of a managed type is never finalised when a thread dies. The
`ErrMsg` overloads are the more direct way to the same text.

Ownership is unchanged: both calls hand back a `GetMem` block that **you** must
release with `FreePackmp3Buffer`.

## A latent bug this uncovered

The 12-thread test failed at first — but only on threads reusing one instance,
and only from the *second* file onward. The one-shot path was clean.

`reset_buffers` is a faithful port of the C routine of that name, and the C
routine deliberately leaves the `i_*` / `g_*` analysis config, `gg_context`,
`unmute_data` and the `lame_*` predictor alone. `analyze_frames` narrows `i_*`
from `-1` downward, so a stale concrete value from the previous stream never
gets widened back — the second file gets compressed against the first file's
settings.

**This bug is in the pre-refactor code too.** Two sequential
`CompressWithPackmp3` calls in one process hit it. It was only ever masked
because the DLL was serialised behind `GPackLibLock` and, in practice, handled
one file per run.

Fix: the pipelines now call `ctx.Reset` (full clear) instead of
`reset_buffers` (partial, C-faithful, kept and documented as such). On the
cleanup path they call `ctx.Reset(True)`, which frees the frame chain but
preserves `ErrorLevel`/`ErrorMessage` so the caller can still read why a call
failed.

## PrecompMedia changes

- new `MP3Inst: TArray<TPackMp3>`, sized in `MediaInit`, created lazily on
  first use per `Instance`, freed in `MediaFree`
- `MediaProcess` / `MediaRestore` PACKMP3 branches call
  `MP3Inst[Instance].Compress` / `.Decompress`
- the `GPackLibLock` comments around the packMP3 branches are gone

packJPG (`pjglib`) still has a single global internal context. If it is ever
driven from more than one thread it needs its own lock — that comment was left
in place.

## Verification

Toolchain: FPC 3.2.2, `-Mdelphi`. Nine test MP3s generated with ffmpeg:
joint-stereo 128k, mono 64k, VBR, MPEG-2 22 kHz, full-stereo 320k, one with
ID3v2+ID3v1 tags, a 0.3 s file, MPEG-2.5 11 kHz mono, and one with 4 KB of
random bytes prepended and 2 KB appended.

1. **`tests/rt.pas`** — mp3 → pmp → mp3, byte-exact compare.
   All 9 pass, and every `.pmp` is **byte-identical to the pre-refactor
   build's output**. The refactor changed no behaviour.
2. **`tests/mt.pas`** — 12 threads × 8 rounds × 9 files = 864 compress+
   decompress cycles. Half the threads use the one-shot functions, half reuse
   a per-thread `TPackMp3`. Every archive is compared against the
   single-threaded reference; the error path is exercised concurrently too.
   Result: `THREAD SAFETY: OK`.
3. **`tests/apicheck.pas`** — compiles the exact call shapes PrecompMedia now
   uses, so the signatures and ownership rules are proven to line up.

Build and run:

```
fpc -Mdelphi -O1 rt.pas   &&  ./rt in.mp3 out.pmp
fpc -Mdelphi -O1 mt.pas   &&  ./mt        # expects ../mp3 and ../out_base
fpc -Mdelphi -O1 apicheck.pas
```

`mt.pas` needs `cthreads` on Unix (already in its uses clause) and the FCL
units for `SyncObjs`.

## Still outstanding

`PMP_COVERAGE` builds still use plain `cov_*` globals. That is a
single-threaded diagnostic build by design — do not define `PMP_COVERAGE` in a
multi-threaded build.

The updated C++ sources were not in the project, so nothing here reflects any
*logic* changes you may have made on that side. Upload the `.cpp`/`.h` files
and I can diff module by module.

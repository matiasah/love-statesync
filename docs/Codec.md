# Codec

> **Status: bounded scalar/array/struct codecs and compiler-local plan caching implemented.**
> Immutable scalar/enum/flag/quantized/nullable/array/struct and named-composition descriptors
> plus class-based positional plans exist. Arbitrary custom-type registration, profile-dependent
> caches, schema negotiation and larger message profiles remain target design.

The shared `core.Utf8.validate(value, maximumBytes)` primitive is implemented. It returns
`true` for bounded canonical Unicode scalar encoding or `false, reason` for invalid type,
over-limit bytes or malformed UTF-8. Overlong encodings, surrogates, truncation and scalars
above U+10FFFF fail; ASCII controls remain valid text bytes for higher layers to escape or
restrict. The byte limit is a validated nonnegative integer.
`Utf8.validateSlice(bytes, offset, length, maximumBytes)` applies the same validation
directly to a one-based range without allocating a substring. Invalid coordinates return
`invalid_offset` / `invalid_byte_length`; the limit applies to the slice, not its parent.
Empty slices, including the end position, are valid. A scalar truncated at the slice end
fails even when its missing continuation bytes occur immediately after the slice.

`codec.UnsignedLE.encode(value, width)` and `decode(bytes, offset, width)` implement
checked byte-aligned unsigned integers of one through six bytes (8–48 bits).
Encoding returns a standalone string or `nil, reason`; this explicit allocation boundary
is not a substitute for an allocation-qualified packet writer. Decoding returns
`value, nextOffset` or `nil, nil, reason`, never a partial cursor. Nonfinite, fractional,
negative and overflowing values fail instead of wrapping. Bootstrap uint32 and asymmetric
48-bit little-endian golden vectors are covered on the qualified runtimes. Primitive
dispatch, bounded arrays/structs, named compositions and compiled plans are described below;
arbitrary custom-type registration remains planned.

### Implemented standalone variable integers and IEEE scalars

`codec.Varint` provides `encodeUnsigned(value)` / `decodeUnsigned(bytes, offset)` for
unsigned 32-bit canonical LEB128, and `encodeSigned` / `decodeSigned` for signed 32-bit
zigzag LEB128. `skip(bytes, offset)` validates the same encoding and returns only the next
offset. Decoders inspect at most five bytes, reject overflow in byte five and redundant
high zero groups, and never read a sixth byte to discover failure. Golden examples:
300 is `AC 02`, unsigned 2^32−1 is `FF FF FF FF 0F`, signed −1 is `01`, and signed −2^31
uses the same bytes as unsigned 2^32−1. No integer wraps, coercion or precision loss.

`codec.Ieee754` provides `encode32(value)`, `encode64(value)`,
`decode32(bytes, offset)`, `decode64(bytes, offset)` and corresponding `skip32` / `skip64`.
These portable Lua arithmetic helpers need no FFI or LÖVE import. All bytes are
little-endian; binary64 is split into two exact 32-bit words rather than coerced through
an inexact 64-bit Lua integer. Normal/subnormal boundaries and finite extrema are covered.
Binary32 conversion uses IEEE nearest-even rounding, including subnormal ties and a carry
into the smallest normal. This differs deliberately from the separately specified
quantized fixed type's greater-value half-step rule.

Writers accept only finite Lua numbers, normalize negative zero (including binary32
underflow) to positive zero, and reject binary32 rounded overflow with `float32_overflow`.
Malformed Lua numbers/types return `invalid_float`. Readers reject exponent-all-ones
wire values as `non_finite_float` and negative-zero bytes as `negative_zero`; they never
silently canonicalize received noncanonical data. Skip performs the same checks as read.
IEEE 1.0 golden bytes are `00 00 80 3F` and `00 00 00 00 00 00 F0 3F`.

All scalar encoders return `bytes` or `nil, reason`. Decoders return `value, nextOffset`
or `nil, nil, reason`; skip returns `nextOffset` or `nil, reason`. Bad byte/offset input,
truncation, overflow or noncanonical data never publishes a partially consumed cursor.
Callers must enforce the enclosing message slice; standalone helpers see the supplied
string, not an outer message boundary. The reader below enforces enclosing slices.

The scalar unit fixtures include deterministic canonical-byte mutation/round-trip tests.
Separate native LÖVE fixtures compare 2,000 binary32/binary64 codeword pairs against actual
LuaJIT FFI interpretation and LÖVE packing, plus 2,000 finite double-to-float conversions.
They are native **reference checks**, separate from the byte-storage backends below.
Warmed scalar decoding has a fixed 10,000-cycle/4 KiB Lua-heap fixture;
this is not native/RSS, encoder-buffer allocation or dispatch-throughput qualification.
Each standalone encode creates its explicit final output string. Compiled message codecs
reuse immutable type dispatch; profile-specific vectors remain unimplemented.

Native readers must inspect integer exponent/significand bits **before** converting a
received FFI float/double into a Lua value. Checking `value == value` after the cast is too
late: the qualified LuaJIT hosts can interpret some raw NaN payloads as non-number Lua
values. The portable decoder rejects all-ones exponents before numeric reconstruction,
and native reference fixtures classify those words before exposing them through FFI.
An optimized backend must preserve this ordering, finite-only policy and negative-zero
rejection rather than trusting a raw native cast.

### Implemented reserved byte-storage backends

`codec.backend.ByteBackend` is a class-role base for reusable byte storage. Select
`PureBackend` or `FfiBackend` explicitly and construct through its inherited
`:new({ budget = budget, capacity = byteCount, logger = optionalParent })`.
The shared constructor reserves `items = capacity` and `bytes = capacity` before
allocating/initializing storage. Capacity is a positive integer no greater than the
262,144-byte (256 KiB) bootstrap ceiling; no implicit growth or per-write capacity admission.
Failure rolls back its reservation; if rollback fails, construction throws the fenced
backend owner for explicit cleanup retry. Each backend owns a dedicated logger and
borrows its supplied Budget/logging parent.

`PureBackend` preinitializes an array of shared single-byte strings. Its fixed 256-entry
alphabet is constructed once per Lua state, not per write. `FfiBackend` explicitly
requires LuaJIT FFI and allocates an owned zero-initialized `uint8_t` array. Selecting the
pure module does not import FFI or LÖVE. No automatic backend chooser exists yet;
capability detection and freezing belong to the still-planned codec host.

| Method | Contract |
| --- | --- |
| `writeByte(index, value)` | Returns `true`, or `false, reason` without mutation. Index is one-based; byte must be an integer 0–255. No intermediate string, cdata object, token or receipt per write. |
| `readByte(index)` | Returns a numeric byte, or `nil, reason`; no slicing or cursor progress. |
| `finish(length)` | Returns one immutable prefix snapshot, or `nil, reason`; zero length is valid. Existing snapshots survive buffer mutation/disposal. This is the explicit output-string boundary. |
| `getCapacity()` | Reads the fixed byte capacity without progress. |
| `dispose()` | Idempotently drops owned storage and releases its accounting/logger; does not dispose borrowed parents. Cleanup failure raises `backend_disposal_failed` and retains remaining ownership for retry. Recursive cleanup or disposal during allocation raises `backend_in_use`. |

Malformed positions, values and lengths return `invalid_byte_position`, `invalid_byte`
or `invalid_byte_length` before native/table access. After disposal all storage operations
fail `backend_closed`. Callers own the written-length/cursor contract and must overwrite
the intended prefix before reuse; there is no implicit message reset or secure-erasure
claim. Native pointers never escape the API.

Storage count/payload-byte reservations are not deep memory measurements. Managed table
overhead, the shared alphabet and managed FFI allocation/GC behavior remain explicit
profile-qualification concerns; dropping references does not promise immediate RSS return.
Callers must separately reserve retained output strings and every simultaneous buffer/copy.
Byte storage alone does not provide typed writers, slice-enforced sticky readers, bit
packing, scalar dispatch, full native float casts or compiled format ownership.

The same conformance fixture exercises both actual implementations, all 256 byte values,
the initialized 262,144-byte profile, immutable snapshots, invalid native positions,
rollback and retirement. Warmed storage read/write cycles have fixed 10,000-cycle limits:
4 KiB Lua-heap growth plus 8 MiB each of process resident/high-water growth. Finalization
is outside that ordinary-storage loop and tested separately for byte correctness.
The test-only sampler uses real Windows process memory counters or Linux smaps-rollup
RSS plus the separately reported proc high-water counter.
These coarse process-wide readings include allocator/JIT/OS effects and the lifetime
high-water delta is not an interval-local peak or per-allocation counter. They do not
qualify the complete codec pipeline, finalization allocation, native ownership peaks or
an arbitrary workload.
Linux documents its status-file RSS/HWM as approximate; the sampler uses `smaps_rollup`
for current RSS, preserves the reported HWM rather than inventing a monotonic value, and
prints even negative HWM deltas unchanged. See the [Linux status reference](https://man7.org/linux/man-pages/man5/proc_pid_status.5.html)
and [Windows counter layout](https://learn.microsoft.com/en-us/windows/win32/api/psapi/ns-psapi-process_memory_counters_ex).

### Implemented bounded scalar/bit reader

`codec.ByteReader:new({ budget = budget, maximumBytes = count, logger = optionalParent })`
reserves one `items` slot and `bytes = maximumBytes` for its borrowed immutable input.
The maximum is a positive integer no greater than 262,144. Construction starts with
`reader_uninitialized`, retains no peer input, and owns its logger/reservation only.
Default numeric mode imports neither FFI nor LÖVE and uses portable scalar validation.
Explicit `integer64 = "cdata"` construction loads only the optional native integer adapter
described below, before any decode.

`reset(bytes, offset?, length?)` validates a whole retained input string, then a one-based
slice (defaults: offset one and length to the end). The **whole string** must fit
`maximumBytes` even for a tiny slice, preventing a small view from hiding a large retained
allocation. Failed reset drops the previous input and reports `false, reason`.
Successful reset returns true, clears errors and cached bits, and never copies the input.
An empty slice is valid; reading a nonempty field from it fails `truncated_input`.

| Method | Implemented behavior |
| --- | --- |
| `readUnsigned(width)`, `readSigned(width)` | Byte-aligned 1–6-byte unsigned/two's-complement integers. No truncation or wrapping. |
| `readUnsigned64()`, `readSigned64()` | Eight-byte integers in construction-selected numeric or full native-scalar mode. |
| `skipUnsigned64()`, `skipSigned64()` | Same selected-domain, alignment and slice validation without materializing native scalars. |
| `readVaruint()`, `readVarint()` | Canonical 32-bit LEB128/zigzag with an enclosing slice boundary. A following message's bytes cannot finish a truncated codeword. |
| `readFloat32()`, `readFloat64()` | Finite canonical IEEE values, validating bits before reconstruction. |
| `readBits(count, maximum?)` | Exact 0–48 unsigned bits, least-significant first across bytes. An optional inclusive semantic maximum is checked before any bit/cursor/cache commit. |
| `readBool()` | One packed bit; false is a valid result, not a read error. |
| `readBytes(length)` | Bounds first, then an explicitly allocating raw byte field. No UTF-8/text claim. |
| `skipBytes(length)` | Same raw-field bounds/alignment as read, without allocating a substring. No text semantics. |
| `readString(prefixBytes, maximumBytes)` | Validates a complete length-prefixed UTF-8 field, then copies its text and advances. |
| `skipString(prefixBytes, maximumBytes)` | Identical text/length/canonical validation, returning true without copying text. Failures return no values. |
| `readBlob(prefixBytes, maximumBytes)` | Complete bounded binary prefix/payload admission, then an explicitly allocating snapshot; no UTF-8 interpretation. |
| `skipBlob(prefixBytes, maximumBytes)` | Same binary length/slice/alignment validation without copying; true on success, no values on failure. |
| `finish()` | Returns a shared immutable `Result` after exact slice consumption/zero unused padding; failure carries its first sticky code. No per-message envelope allocation. |
| `reject()` | Latches fixed `invalid_value` for a semantic validator without moving byte/bit state; preserves earlier failures and returns no values. |
| `ok()`, `getError()` | Passive validity and first sticky failure; no parsing or progress. |
| `getPosition()`, `getBitOffset()` | Passive absolute byte/current low-bit offset. Position includes the partially consumed current byte. |
| `dispose()` | Idempotently drops input/cache and releases owned accounting/logger. All later reset/read operations remain closed. Cleanup failure raises `reader_disposal_failed` and retains remaining nested ownership for retry. |

Reads that fail return no values and latch the first stable error. Later reads return no
values without input inspection; only a validated reset clears the error. A failed field
does not publish a partially consumed cursor, even when it would have aligned after prior
bits. Nonzero unused bits fail `nonzero_padding`; leftover bytes fail `trailing_input`.
Unknown widths/counts, invalid reset declarations, finite numeric violations and truncation
are explicit failures, not exceptions or ignored tail data.

Reader input reservation does not reserve decoded strings, composite values, retained
application payloads or native resources. Those need the decoding feature's own admission.
Entity resolution and the remaining composite catalogue are not reader methods.
Qualified compiled format plans are separate owners described below.
Its focused fixtures cover neighboring-message isolation, sticky errors/cursor behavior,
cross-byte bits, exact signed bounds and deterministic malformed slice inputs.
The complete reusable reader/reset/scalar-dispatch loop also has a fixed
10,000-cycle/4 KiB Lua-heap growth fixture, excluding allocating raw fields and construction.

### Implemented bounded scalar/bit writer

`codec.ByteWriter:new({ budget = budget, capacity = count, backend = "pure",
logger = optionalParent })` owns its logger and one selected reserved storage backend.
`backend` defaults to portable `"pure"`; `"ffi"` explicitly selects the optional native
array implementation. Missing/failed native selection fails construction and cleans up,
never silently changing the selected backend. Only that selected backend is loaded.
Capacity is fixed (1–262,144 bytes); excess is `writer_capacity`, not implicit reallocation.

| Method | Implemented behavior |
| --- | --- |
| `writeUnsigned(value, width)`, `writeSigned(value, width)` | Exact 1–6-byte unsigned/two's-complement fields, rejecting overflow. |
| `writeUnsigned64(value)`, `writeSigned64(value)` | Eight-byte fields in construction-selected numeric or full native-scalar mode. |
| `writeVaruint(value)`, `writeVarint(value)` | Minimal canonical 32-bit LEB128/zigzag without intermediate strings. |
| `writeFloat32(value)`, `writeFloat64(value)` | Shared portable finite IEEE arithmetic, zero normalization and nearest-even binary32 narrowing. |
| `writeBits(value, count)` | Exact unsigned 0–48-bit value, least-significant-first packing. Zero-width accepts only zero. |
| `writeBool(value)` | Packed boolean only, not a truthy conversion. |
| `writeBytes(bytes)` | Whole raw string, no implied length prefix or UTF-8 conversion. |
| `writeBytesSlice(bytes, offset, length)` | Copy a validated one-based raw byte slice directly into reserved storage without creating an intermediate substring; an empty slice may start one byte past the input. |
| `writeString(text, prefixBytes, maximumBytes)` | Complete UTF-8 admission, little-endian byte length and text without intermediate strings. |
| `writeBlob(bytes, prefixBytes, maximumBytes)` | Complete binary length/prefix/space admission before mutation; no UTF-8 interpretation or intermediate string. |
| `getLength()`, `ok()`, `getError()` | Passive eventual byte length/validity/first error; never finalize or flush. |
| `finish()` | Flushes zero padding and returns/caches one final immutable output string, or `nil, error`. Repeated successful calls reuse it. |
| `reject()` | Returns `false, firstError`, latching fixed `invalid_value` for an active build without flushing bits or changing storage. |
| `reset()` | Clears logical cursor, output reference and errors without reallocating; returns true, or `false, "writer_closed"`. |
| `dispose()` | Idempotently drops owned output/storage and releases diagnostics/capacity, not borrowed parents. Cleanup failure raises `writer_disposal_failed` and retains remaining nested ownership for retry. |

Reader and writer constructor rollback preserves an unreleased native workspace or
backend within the fenced enclosing owner. If rollback cannot finish, construction
throws that owner rather than a success-shaped value; retain it and retry `dispose()`.
Recursive reader/writer disposal raises `reader_in_use` or `writer_in_use`.
The separately usable native integer workspace follows the same contract with
`integer64_disposal_failed` and `integer64_in_use`.

Each write returns true or `false, firstError`. Validate the complete field and space
before mutating it, including any needed bit alignment. Failed writes latch an error;
`finish` cannot publish a partly valid message. A successful finish seals further writes
until reset; attempting to append fails `writer_finished`. Disposed owners stay closed.
Reset does not erase the complete backing buffer: only newly written prefix bytes can
be finalized, and previously returned immutable strings remain independent.

Both storage choices use the same portable numeric field logic. This intentionally avoids
unvalidated native IEEE conversion and establishes one measured canonical baseline before
any cast-based optimization. It does not claim optimal FFI throughput. Freeze automatic
backend/capacity selection at the future codec host, not independently per field/message.
The storage/encoded-message ceiling is now 256 KiB, with actual full-size raw/binary
write/read/skip and retained-snapshot qualification below. This is not the still-planned
host-frozen/negotiated profile solver, composed-type catalogue or a network MTU change.

Scalar-build fixtures include real reset, packing, signed/unsigned/variable values, both
IEEE widths and raw writes on both actual backends. Before finalization, 10,000 warmed
complete builds have fixed 4 KiB Lua-heap and 8 MiB process resident/reported-high-water
growth ceilings. Finalization is measured separately with **10,000 distinct 64-byte
messages**, not constant interned bytes: its Lua-heap ceiling is
`10000 * (64 + 128) + 524288 = 2444288` bytes, allowing output/header/string-table storage,
with separate 8 MiB process-growth ceilings. Those are fixture bounds, not a proof of
exact per-allocation counts, arbitrary-size behavior or complete codec throughput.
Feature owners must account for retained output/copies separately from the reusable buffer.

### Implemented numeric-mode 64-bit fields

The eight-byte methods are explicit: existing `readUnsigned(width)` / `writeUnsigned`
and signed variants still accept only widths 1–6. Numeric-mode unsigned values are
integers in `[0, 2^53]`; signed values are in `[-2^53, 2^53]`, including endpoints.
These are not full uint64/int64 domains. Even some individually representable doubles
above that contiguous integer range are deliberately rejected. A Lua number already
rounded before reaching this API cannot reveal its original value.

`codec.Integer64.split(value, signed?)` returns `low, high` unsigned 32-bit words, or
`nil, nil, reason`. `join(low, high, signed?)` returns the exact number or `nil, reason`.
`signed` defaults to false. Words/mode/type errors are explicit, never coerced. Writers
use `invalid_integer64` for malformed/nonintegral/nonfinite numeric input and
`integer_out_of_range` for values outside the domain. Cdata is not accepted by this
numeric mode; the separate opt-in native representation is described below.

Decode validates the complete eight-byte slice and checks limb magnitude **before**
reconstructing a Lua number. For example, bytes for `2^53 + 1` must fail
`integer_out_of_range`, not round to the accepted `2^53` endpoint. Signed negatives use
exact two-word complement/carry arithmetic; no 64-bit value passes through LuaJIT's
32-bit bit operators. A failed field preserves the reader's cursor/pending bits.
Writes validate the entire number and eight-byte/alignment capacity before mutation;
ordinary fields create no temporary strings/cdata/Result envelopes.

Golden vectors include unsigned `2^53` as `00 00 00 00 00 00 20 00`, signed `-2^53`
as `00 00 00 00 00 00 E0 FF`, asymmetric words and complement carry boundaries.
Portable fixtures cover unsafe neighbors, native extrema, malformed words and rollback
on both storage choices. A separate actual FFI reference compares 2,000 deterministic
raw-word pairs and bounded signed encodings. Complete warmed reader/writer scalar
allocation fixtures include these methods. Protocol profile values remain separately
capped at 2^48−1; application numeric-mode support does not raise negotiated maxima.

### Implemented optional full-range native integers

Set `integer64 = "cdata"` in `ByteReader:new` / `ByteWriter:new`; omitted or `"number"`
keeps the existing numeric contract. Representation is selected at construction, not
silently inferred from an argument. Invalid selections fail before initialization; missing
FFI or extra workspace admission fails construction with rollback, not a numeric fallback.
No native module is imported by default numeric construction. The choice is independent
of `"pure"` / `"ffi"` **byte storage**: both produce the same eight-byte little-endian wire.
Future codec-host capability/profile freezing still belongs to the compiled runtime.

Each native-mode owner additionally owns `backend.NativeInteger64`, with its dedicated
logger and one cold `items = 1`, `bytes = 8` reservation. The reusable union and its native
indexes never escape. Unsigned methods accept/return exactly `uint64_t`; signed methods
accept/return exactly `int64_t`, including their full extrema. Lua numbers, opposite-signed
scalars, pointers, arrays and other cdata are `invalid_integer64`, even when conversion
would appear convenient. Never obtain a full-range value by first rounding a large
decimal literal as a Lua number.

| Workspace API | Contract |
| --- | --- |
| `NativeInteger64:new({ budget, logger? })` | Explicit optional native owner; reserves before allocating, rolls back failures. |
| `NativeInteger64.validate(value, signed?)` | Class-owned exact scalar/signedness check; defaults unsigned. No workspace, conversion or scalar allocation; returns `true` or `false, reason`. |
| `split(value, signed?)` | Returns exact numeric `low, high` words or `nil, nil, reason`; signed defaults false. Reuses workspace, no field cdata output. |
| `join(low, high, signed?)` | Validates both uint32 words and returns a fresh managed typed scalar or `nil, reason`. All 64-bit patterns are represented without a double conversion. |
| `dispose()` | Idempotently drops owned workspace and releases accounting/logger; subsequent instance split/join calls fail `integer64_closed`. Existing returned scalars survive. |

For example, given an admitted `budget` and native-mode `writer`, construct a maximum
unsigned value without an inexact intermediate:

```lua
local NativeInteger64 = require("statesync.codec.backend.NativeInteger64")
local words = NativeInteger64:new({ budget = budget })
local maximum = assert(words:join(4294967295, 4294967295))
assert(writer:writeUnsigned64(maximum))
words:dispose()
```

Decoding intentionally allocates an independent native scalar per value, just as
materializing a text field allocates a string. Its lifetime/decoded-retention admission
belongs to the caller/feature, separate from the eight-byte reusable workspace.
Workspace disposal is not proof of immediate RSS return from managed cdata. These
primitives do not implement a whole-message decoded allocator or native-resource journal.
`skipUnsigned64` / `skipSigned64` avoid those snapshots. Numeric mode still validates
limb magnitude before committing; full native mode validates the whole field/alignment,
then advances directly because every eight-byte pattern is valid in that integer domain.
It does not touch mutable native scratch. A separate 10,000-cycle/4 KiB Lua-heap probe
covers full native reset/skip/finish, keeping the skip exception separate from allocating reads.

Fixtures verify full-range golden bytes, exact signedness/type rejection, nonaliasing
snapshots, truncation/cursor preservation, busy-budget rollback and closed owners on both
byte backends. After fixed warm-up, 10,000 native two-field builds retain the 4 KiB
Lua-heap and 8 MiB process-growth ceilings. Decoding 10,000 two-field messages deliberately
retains 20,000 returned scalars: its separate fixed Lua-heap ceiling is
`10000 * (2 * 64) + 262144 = 1542144` bytes, plus 8 MiB process-growth guards.
The fixture preadmits 20,002 scalar slots/160,016 payload bytes, including two replacement
temporaries, separately from its cold output-reference table. Payload reservations are
not deep heap/RSS measurements. Coarse OS counter limitations above still apply; this
does not qualify whole-codec/native lifetime/copy peaks or arbitrary workloads.

### Implemented bounded UTF-8 fields

String methods require an explicit prefix width of **1, 2 or 4 bytes**, encoding the byte
count rather than character count. `maximumBytes` is mandatory, an integer from zero
through both the prefix's representable maximum and the 65,535-byte bootstrap text ceiling.
Zero describes empty-only text. Invalid declarations fail `invalid_width` or
`invalid_string_limit`; a received/written length above the bound fails `string_too_long`.
The 4-byte prefix does not grant a 4 GiB allocation. Larger qualified message profiles
and host-frozen configurable codec limits remain future work.

Reads validate alignment, the entire prefix, length admission, enclosing slice and UTF-8
**before** allocating a substring or advancing any cursor, including pending bits.
Neither adjacent fields nor neighboring messages can complete truncated text.
`skipString` uses the very same validator: it cannot bypass malformed UTF-8 or length
limits. Overlong/surrogate/out-of-range/truncated scalars fail `invalid_utf8`; malformed
messages never publish a partially consumed string. Embedded NUL/ASCII controls remain
valid UTF-8, leaving display/logging restrictions to their owners.

Writes reject nonstrings with `invalid_string_type`, validate UTF-8 without conversion,
then admit prefix, text and pending alignment as one complete field before mutation.
They never sanitize or silently truncate text. Binary values use raw-byte or
length-prefixed blob methods without UTF-8 semantics.
For example, U+20AC is `03 E2 82 AC` with a 1-byte prefix.
The field ceiling is not storage: a prefix, other fields and alignment must also fit the
fixed reader/writer capacity. A 65,535-byte text plus its 2-byte prefix does **not** fit
a 65,536-byte buffer, but fits a separately admitted 256 KiB buffer.

Materializing `readString` intentionally allocates its decoded string; output/decoded
retention needs the feature owner's separate admission. Validating skips and writes need
no per-field temporary string. A fixed 10,000-cycle/4 KiB Lua-heap fixture exercises actual
reset/write and reset/validating-skip/finish on both storage backends with five-byte text.
This is not arbitrary-size throughput, native allocation or whole-decoded-message
qualification. Golden prefix/Unicode vectors, 255-byte lengths, malformed declarations,
cross-slice isolation, skip/read rejection parity and pending-bit rollback are covered.

### Implemented bounded binary fields

`writeBlob(bytes, prefixBytes, maximumBytes)`, `readBlob(prefixBytes, maximumBytes)` and
`skipBlob(prefixBytes, maximumBytes)` use 1/2/4-byte little-endian **byte-count** prefixes.
The explicit integer maximum is zero through both the prefix maximum and the current
262,144-byte bootstrap binary ceiling. Zero permits only empty content; no default,
coercion or Unicode policy applies. Arbitrary invalid UTF-8/NUL bytes remain unchanged.
Raw `writeBytes`/`readBytes`/`skipBytes` still have no implicit prefix.

Binary and text methods share complete prefix/length/slice/alignment preflight. Only
text invokes the UTF-8 scanner. Unsupported prefix widths fail `invalid_width`;
invalid maxima fail `invalid_blob_limit`; excessive lengths fail `blob_too_long`;
nonstring writes fail `invalid_bytes`. Truncation and canonical padding use the same
sticky errors as other fields. Both materializing reads and skips preserve byte/bit
progress on failure, and writes admit the whole field before changing backing bytes.
No oversized declared length is copied before admission.

The payload ceiling does **not** reserve storage or include encoded overhead.
In an otherwise empty 65,536-byte buffer, a two-byte prefix leaves exactly **65,534**
payload bytes; a four-byte prefix leaves **65,532**. One additional payload byte fails
`writer_capacity` without partial output, even though its declared payload maximum
may allow it. Other fields, pending bit alignment and future framing consume more.
At the 262,144-byte ceiling, a four-byte prefix leaves exactly **262,140** payload bytes.
A legal 262,144-byte blob value plus its prefix exceeds the whole encoded-message
ceiling and fails before output progress. The eventual negotiated-profile solver must
also budget enclosing headers, not promise a full payload inside a same-sized block.

`readBlob` intentionally materializes a string whose lifetime/accounting belongs to
the feature owner. `skipBlob` and reusable writes do not create per-field strings.
Focused fixtures cover exact binary goldens, empty and invalid-UTF8 values, read/skip
rejection parity, actual full-buffer boundaries on both backends, pending-bit/backing
rollback and a fixed 10,000-cycle/4 KiB warmed write/skip heap guard.
Full-size fixtures additionally exercise raw 262,144-byte messages and binary 262,140-byte
payloads through actual compiled write/read/skip on both backends. Cold construction and
two distinct retained maximum binary snapshots stay under separately fixed 8 MiB Lua-heap,
process RSS and reported-high-water growth ceilings with GC stopped through owner retirement.
Snapshots remain independent after buffer reuse/disposal. String interning may share equal
decoded content; these observations are not allocator counts, interval-local native peaks,
whole-native64 lifetime qualification or arbitrary-size throughput guarantees.

Pre-release default change: `T.blob32` now declares a maximum of 262,144 rather than 65,535,
so its descriptor/signature changes. `T.blob(4, 65535)` preserves the former explicit bound.
Existing in-range payloads keep identical prefix/data bytes; new admission is not a claim
of schema/profile interoperability. Two-byte blobs and text remain capped at 65,535.

The codec turns typed values into bytes and back. It is the only place that knows how a
number, string, or flag is laid out on the wire. Everything above it describes data as
**formats**: ordered lists of typed fields. Codec objects are compiled from formats at run
time, which lets the server define the wire and the client learn it on connect.

### Semantic rejection port

Qualified typed validators can use `reader:reject()` or `writer:reject()` when the
bytes/scalars fit structurally but the value is outside their semantic domain.
There is deliberately **one fixed code**, `invalid_value`: callers cannot register
peer-controlled codes, pass arbitrary exception text into a global cache, or turn a
failed decode into a success. `reader:finish()` uses the same finite shared Result
catalogue; writer finalization refuses rejected output.

Rejection preserves the first existing failure. It does not initialize/reopen a reader,
reset a writer, flush pending bits, rewind previously successful reads/writes or grant
permission to publish partial decoded arguments. A rejected reader stays failed until
a successful reset. Rejecting a finalized writer instead latches `writer_finished`;
retired owners preserve their closed failure.
The implemented primitive compiler below withholds all message values on failure.
Arbitrary custom-callback qualification, bounded origin metadata and its size/work/allocation
gates remain separate work. Named compositions below only wrap existing qualified types;
the rejection port itself is not a compiler or extension sandbox.

### Implemented primitive types and format plans

Require these modules by their full names; there is no `statesync` facade yet:

| Module/API | Implemented contract |
| --- | --- |
| `statesync.codec.WireType` | Class-identity role requiring class-owned `read`, `write`, `skip`, `validate`, `measure`, `getBitBounds`, `isByteAligned`, `getSignature` and `getInteger64Requirement` overrides. Role validation alone is not extension qualification. |
| `statesync.codec.WireTypes` | Class-owned scalar aliases `bool`, `uint8/16/32`, `int8/16/32`, numeric `uint64/int64`, `varuint/varint`, `float32/64`, `string8/16/32`, `blob16/32`. |
| `T.nativeUint64()`, `T.nativeInt64()` | Explicit immutable full-range uint64_t/int64_t scalar declarations; require cdata-mode byte owners. Construction selects optional FFI validation; requiring the factory/module alone does not. |
| `T.bytes(length)` | Exact raw string length from zero through 262,144, without a prefix or UTF-8 policy. |
| `T.uintBits(width)` | Packed unsigned 0–48-bit value; width zero admits only explicit zero and consumes no bits. No preceding byte barrier. |
| `T.enum(names)` | Copied 1–4,096 unique nonempty canonical UTF-8 names, at most 64 bytes each. Minimal packed zero-based code; a singleton uses zero bits. |
| `T.flags(names)` | Copied 1–48 unique bounded UTF-8 names, one packed bit each in declaration order. Values accept exact nonnegative numeric masks or strict plain maps from declared names to booleans. |
| `T.fixed(minimum, maximum, step, options?)` | Finite numeric quantization on an admitted binary64 grid, packed 0–48 bits. Plain `options` may contain only boolean `clamp`, default false. |
| `T.array(type, maximum)` | Recursively qualified array, mandatory maximum 0–65,535; canonical aligned varuint count, explicit-n decoded tables. |
| `T.struct(fields)` | Copied ordered name/type tuples, zero through 64 fields; exact named-map values and semantic name-sensitive descriptors. |
| `T.optional(type)` | Explicit nullable qualified non-optional child, using one packed presence bit followed by its value only when present. Nil/false/empty strings/arrays remain distinct. |
| `T.named(name, type)` | Bounded local semantic name for an exact qualified child; no wire bytes or runtime owner, and one additional nesting layer. |
| `T.string(prefixBytes, maximumBytes)`, `T.blob(prefixBytes, maximumBytes)` | Prefix 1/2/4; explicit maximum required, zero through both its prefix maximum and the content ceiling: 65,535 text bytes or 262,144 binary bytes. |
| `type:validate(value)` | `true` or `false, reason`; no output or owner progress. Float32 overflow includes nearest-even rounding overflow. |
| `type:measure(value, bitOffset?)` | Exact intrinsic bit count or `nil, reason`, validating before measurement and creating no encoded string. Offset defaults to zero; it controls internal nullable-child alignment. |
| `type:getBitBounds(bitOffset?)`, `type:isByteAligned()` | Intrinsic minimum/maximum bits at that low-bit offset and required outer byte barrier. Bounds include internal barriers, but exclude outer alignment and final message padding. |
| `type:read(reader)`, `type:write(writer, value)`, `type:skip(reader)` | Typed dispatch through the existing whole-field byte APIs. False remains a value; skips retain all read-domain checks without text/binary snapshots. |
| `type:getInteger64Requirement()` | `"number"` for numeric64, `"cdata"` for full-native64, otherwise nil; optional children preserve the constraint even when absent. Preflight occurs before earlier compiled fields can progress. |
| `type:getNestingDepth()`, `type:getMaximumDecodedItems()` | Captured composite height and maximum logical decoded containers/value slots. Leaf defaults are zero height/one value; neither getter allocates/adopts decoded retention. |
| `Format:new(fields)` | Copied immutable dense ordered array of exact `{ name, type }` tuples from the currently qualified catalogue; zero through 64 fields. |
| `format:getFieldCount()`, `format:getField(index)` | Captured count and checked one-based name/type lookup, never mutable backing arrays. |
| `format:getSizeBounds()` | Whole-format minimum/maximum bytes, including internal byte barriers and final padding. |
| `format:getMaximumDecodedItems()` | Sum of field expansion bounds, at most 65,536; zero for an empty positional format. Separate decoding-feature admission is still required. |
| `format:measureValues(...)` | Exact encoded bytes or `nil, fieldIndex, reason`; no argument table. Zero bytes is valid. Wrong arity uses index zero and `invalid_value_count`. |
| `FormatCompiler:new({ budget, logger? })` | Dedicated logger and one admitted `items` slot; default logger parent is the budget logger. |
| `compiler:compile(format)` | `Result` carrying a caller-owned `FormatCodec`, or a finite admission failure. One owner plus one logical `items` slot per field; no byte storage or implicit native imports. |
| `codec:validate(...)` | `true` or `false, fieldIndex, reason`; checks exact arity, every value and the current 262,144-byte encoded-message ceiling. |
| `codec:write(writer, ...)` | All-value and whole-capacity preflight before mutation. Byte-aligns the instance start/end without finalizing a string; returns `true` or `false, reason`. |
| `codec:read(reader)` | One self-delimiting positional tuple only after every field and terminal padding pass. Returns **zero values** after any failure; following instances may remain. |
| `codec:skip(reader)` | Boolean success after equivalent field/padding checks for one instance; no decoded field strings. |
| `codec:readExact(reader)`, `codec:skipExact(reader)` | Also require exact end of the remaining caller-provided slice. Exact reads withhold all values on trailing-data failure. |
| `codec:getSignature()`, `codec:getSizeBounds()` | Stable metadata, also readable after retirement. |
| `codec:dispose()`, `compiler:dispose()` | Explicit retirement Results. Logger or reservation cleanup failures close operations but retain accounting for retry. Compiler retirement never retires transferred codecs. |

If compiler construction and its reservation rollback both fail, the constructor throws
the fenced compiler owner for explicit `dispose()` retry. If plan construction fails and
its reservation cannot be released, `compile` returns `codec_rollback_failed`, fences the
compiler and retains that reservation until `dispose()` succeeds. A normal successful
rollback instead reports `codec_initialization_failed` and leaves the compiler usable.

Declarations are immutable owner-local values, not runtime logger owners. Field names must
be unique ASCII identifiers of at most 64 bytes; sparse arrays, extra tuple keys, unknown
types and inherited/custom primitive substitutes fail declaration instead of losing fields.
Only the library's exact immutable numeric/native primitive, enum, quantized, flags
(numeric masks or named maps captured before compiled output), array, struct, optional and
named-composition definitions are currently compiler-qualified.
`WireType.isQualified(value)` checks the actual declaration identity recorded by a
library constructor, not a protected-metatable label, display name or subclass ancestry.
A Lua-state-local weak-key set does not keep otherwise unreachable declarations alive;
its table overhead is not a budget reservation or a guarantee of immediate heap release.
Its private registration convention is not a sandbox against local code with direct access
to library internals. Cold qualification loads known library classes, not optional
providers or modules named by a peer. Composite declarations cap recursive
height at 16 and logical decoded expansion at 65,536 items per field/whole format.
The `WireType` role is preparation for the future qualified custom/composite registry;
passing its role check alone does not make an extension usable in `Format`. `T.named(name, inner)`
provides a bounded immutable name for an existing qualified child without registering arbitrary
callbacks or changing its bytes.
Formats capture qualified measurement entry points and immutable byte-alignment flags
once at declaration, avoiding repeated method lookup in positional size/value preflight.
Each compiled owner also classifies its immutable format for flags at construction;
flag-free formats skip recursive flag discovery on every write. Formats containing flags
retain the existing per-field discovery and mutable-map snapshot behavior. This bounded
cold scan does not alter wire bytes or guarantee JIT allocation stability.
This changes no domains, bytes, nil arity or capacity rules and adds no generated callbacks.
Compiled writes now keep preflight and linked-step output in the incoming positional
frame. Each selects one value with a fixed result count rather than forwarding `...`
through another Lua call. Both paths reuse the same cold-captured type measurements,
alignment flags and shared bit-admission primitive. Only their small positional iteration
stays frame-local: delegating it reintroduces unsupported variadic forwarding, while an
extra per-field helper frame regressed the separate Linux measurement heap guard.
The direct `Format:measureValues` implementation remains unchanged.
Exact arity, whole-message limits, representation and complete capacity are still checked
before any output. This removes observed unsupported-VARG compiler aborts in that writer
path, not a proof of universal VM allocation stability or an attribution of historical
heap failures. No operation JIT policy, sampler schedule or threshold is changed.
The minimal writer-source matrix passes Linux standalone470/LÖVE476 and runner probes,
but Windows host two fails a separate pure compiled-flags heap interval at7.973 KiB
against4 KiB; the cohort stops there. Full qualification remains open, not inferred
from disappearance of the observed writer aborts.
The subsequent legitimate text/logfmt-source checkpoint passes Windows496x3, Linux
standalone490/LÖVE496 and all runner classifications with unchanged guards. This finite
acceptance permits current package qualification, not attribution of the prior failure
or a claim that VM trace/heap variability is eliminated.
The later asynchronous-memory-source matrix exposes another Linux standalone compiled
dispatch interval at7.816 KiB versus4 KiB. A bounded compiler journal does not reproduce
that heap failure, but identifies15 actual-runtime `NYI: return to lower frame` aborts
at the writer's terminal tail call. Completing final alignment with an ordinary checked
call and returning success in the existing frame removes all15 occurrences in one
matched diagnostic (179 to144 total abort events, no overflow). This preserves preflight,
bytes, sticky errors and the documented one-result success/two-result failure contract.
Other compiler aborts remain. The observation establishes that specific compiler-site
correction, not causation or elimination of the original heap failure; a fresh full
release matrix is required under unchanged guards.

Numeric typed `uint64` admits 0 through 2^53 and `int64` admits -2^53 through 2^53,
inclusive. They reject `"cdata"` owners before any compiled field is processed.
Explicit `T.nativeUint64()` / `T.nativeInt64()` declarations require `"cdata"` owners and
provide full-range typed compiled fields, reusing native scalar validation and byte ports.
Requiring `WireTypes`, `Format` or `NativeIntegerType` alone imports no FFI; constructing
a native definition explicitly selects it and fails if unavailable, never falls back.
One frozen owner cannot satisfy both domains: a format mixing numeric/native requirements,
including optional children, fails declaration with `mixed_integer64_requirements`.
Both modes coexist in independent codecs/owners; no representation is inferred from values.
Native definitions use the same ten-byte descriptor form with kind 17 unsigned/18 signed,
width eight and unused maximum zero, distinct from the narrower numeric-domain kinds.
These are direct compiled bindings, not the still-planned negotiated host/profile freeze.
`reader:getInteger64Mode()` / `writer:getInteger64Mode()` passively return the
construction mode even after disposal; releasing a workspace never changes its meaning.

The primitive signature is exactly ten bytes: version `01`, one kind byte, uint32LE width,
then uint32LE content maximum. Kind IDs 1–12 are respectively bool, unsigned, signed,
varuint, varint, float32, float64, string, blob, bytes, uint64 and int64.
Kind 13 is packed unsigned bits: width is its bit count and maximum is zero; the domain
is derived exactly from that count. Other widths denote bytes. Unused width/maximum
values are zero as appropriate. For example, bounded three-byte
UTF-8 with a one-byte prefix has descriptor `01 08 01 00 00 00 03 00 00 00`.
Format signature version one is `01`, one-byte field count, then uint16LE descriptor
length plus descriptor for every field in wire order. Diagnostic names are excluded:
renaming a field alone leaves layout bytes unchanged, not application semantics.
The signature ceiling is 65,536 bytes; cumulative bit arithmetic has a 2^48−1 ceiling.
these are bounded **metadata descriptors**, not a hash, bootstrap manifest, negotiated
profile or extra bytes inserted into a message payload.

Enum descriptors use version `01`, kind `0E`, uint16LE member count, then one-byte byte
length plus exact UTF-8 bytes for each name in declaration order. The descriptor itself
is at most 65,535 bytes, independently of the enclosing format-signature ceiling.
For example `{ "a", "b", "c" }` is `01 0E 03 00 01 61 01 62 01 63`.
Names are byte-exact and case-sensitive, without coercion or Unicode normalization.
Names and ordering change the semantic code mapping and therefore the signature.
Duplicate/sparse/empty/invalid UTF-8/oversized declarations fail before publication.
`enum:getValueCount()` and checked one-based `enum:getValue(index)` provide immutable
inspection without exposing the name/index backing tables. These remain data values
without runtime loggers or native imports.

Enum reads use `reader:readBits(width, memberCount - 1)`. A malformed semantic maximum
fails `invalid_bit_limit`; a complete spare code fails fixed `invalid_value`.
Neither failure advances the cursor, pending cached bits or bit offset, including when
the field crosses bytes or begins after another packed field. Enum skips validate the
same codes and cannot accept otherwise unused binary patterns. Default uncapped bit
reads preserve their prior 0–48-bit domain.

Named flags use version `01`, kind `10`, uint8 name count and the same length-prefixed
UTF-8 names as enums. This is a **mask**, not an enum index: a singleton occupies one bit,
and every declared flag occupies its own bit in low-bit-first order. Names/order are semantic
and included in the signature. Name capture reuses the immutable enum validator, including
its declaration/index errors; `flag_name_limit` rejects a forty-ninth name.
The `flagNames` bootstrap bound is 48. Names remain case-sensitive and byte-exact.
No Unicode normalization, arbitrary extensions or payload-supplied names are involved.

`flags:getNameCount()`, `flags:getName(index)` and `flags:getMask(name)` inspect the copied
declaration. Unknown mask names raise `unknown_flag_name`, never return zero.
Numeric masks range from zero through `2^count - 1`; fractional, negative, nonfinite,
out-of-width and nonnumeric values fail the existing packed-unsigned validation.
All 48 bits are exact Lua numbers: do not use a 32-bit `bit` library to combine high flags.
For distinct flags, `flags:getMask("a") + flags:getMask("c")` produces their union;
each mask must appear only once. A value may also be a plain table whose declared-name
keys map to booleans: omitted names mean false, explicit false is valid, and unknown keys,
nonboolean values or metatables are rejected before output. Named maps are converted to
the same numeric mask and wire bits; reads continue to return numeric masks for compatibility.
No coercion, implicit set interpretation or payload-supplied names are allowed.
Read/write/skip use the existing bounded packed-bit I/O directly, as enums do, without
redispatching through a generic primitive kind. Numeric validation/measurement continue
to share the qualified packed primitive. Sticky errors, precommit slice/capacity checks
and final zero-padding validation are unchanged; no decoded table is allocated.
Packed masks do not depend on numeric/native64 mode. Definitions own no runtime resources.

Optional descriptors use version `01`, kind `0F`, uint16LE child-descriptor length and
the child's complete descriptor. Wrapped metadata must also fit 65,535 bytes.
The current qualified children are exact immutable scalars, enums, flags (numeric masks or
named maps captured with containing optional/array/struct values by compiled writes), arrays
and structs, not arbitrary extensions. Direct `optional(optional(T))` is rejected as
`redundant_optional_type`: plain Lua nil cannot distinguish absent from present-nil,
and admitting both wire forms would violate canonical re-encoding.

The presence marker is packed with neighboring fields. Zero means absent, with no child;
one means a present child in its normal packed/aligned layout. An optional boolean has
three states: nil is `00`, false is `01` and true is `03` as standalone bytes.
Present empty `string8` is `01 00`, unlike absent `00`.
Nonnil zero-width children still carry the presence marker.
Optional numeric64 always requires number-mode owners, **including absent values**;
otherwise a binding could silently change its value domain with message content.
Explicit optional native64 likewise always requires cdata mode; absence never waives it.

Exact measurement and minimum/maximum bounds take the starting low-bit offset into
account. Presence followed by a byte-aligned child pads only to the next byte boundary;
it must not add seven bits unconditionally or align an absent child.
For example a present optional uint16 consumes 24 bits at offset zero but only 17 at
offset seven. `Format` propagates each actual/minimum/maximum offset through its plan.
Every starting offset and all mixed presence masks are compared with actual encoded
storage lengths in focused fixtures.

Direct optional writes validate the whole child and packed capacity before the marker
or backing bytes change. `writer:checkBitCapacity(count)` checks an active nonnegative
packed extent, including pending bits, without flushing or reserving; malformed counts
fail `invalid_bit_width`, exhausted space fails `writer_capacity`.
`writer:getBitOffset()` is passive. Byte-aligned `checkCapacity` remains distinct.
Optional reads/skips use private scalar cursor/cache checkpoints: after any child
failure they restore the whole optional field's position/bits **without clearing the
sticky error or changing input, bounds or lifetime**. This is not a public retry API,
an extension sandbox or a decoded/native-resource rollback journal.

Positional arity is still exact: an optional field requires an explicit nil argument,
not an omitted trailing parameter. Compiled reads preserve leading, middle and trailing
nil positions with no result table. A successful nil is distinguished from parse failure
by `reader:ok()`, never by truthiness. Late failures still withhold the entire tuple.

Size plans preserve packed booleans. A zero-byte `bytes(0)` field still creates a byte
barrier: bool/bool takes one byte, whereas bool/bytes(0)/bool takes two.
Intrinsic maximums may exceed current storage; that does not reserve or enlarge a block.
Compilation refuses a minimum above 262,144 bytes with `codec_format_too_large`;
actual values above it fail `codec_message_limit`. A 65,535-byte `string16` fits an admitted
large block, while a 262,144-byte `blob32` cannot include its prefix within that ceiling.
Smaller caller-owned blocks and enclosing framing impose their own additional capacity limits.
`writer:checkCapacity(length)` performs a sticky **nonreserving** whole aligned-extent
check without flushing pending bits or changing storage. Compiled writes use it before
dispatch. Invalid values latch fixed `invalid_value` while returning the specific domain
reason; existing writer failures remain first. Completed output is still obtained only
through `writer:finish()`.
When a compiled value uses a named flags map, the codec captures its numeric mask before
output begins. If the flags are nested, it snapshots the containing optional/array/struct
values too; that private snapshot is both measured and written, so a preceding field or
finalizer cannot invalidate the map after partial output. This extra capture is limited to
table-valued inputs whose declared type contains flags; scalar and numeric-mask writes keep
their existing path. Snapshot traversal follows only the declared shape and its existing
depth, array-count and decoded-item bounds.

Readers retain their caller-provided enclosing slice; headers may already have been consumed.
Normal `read`/`skip` consume **one self-delimiting instance**, including start/terminal
padding, and leave the next frame available. This preserves packet coalescing without
inventing an extra body-length header. Their caller must parse following frames or call
`reader:finish()` to validate the enclosing packet. When exactly one instance must occupy
the remaining slice, use `readExact` / `skipExact`: all fields, padding and absence of
trailing bytes pass before any exact tuple is returned. A failure does not rewind fields
already read. Empty-format success returns zero values with `reader:ok() == true`;
empty failure also returns zero values but leaves a sticky error. Callers must inspect
reader status, not truthiness or return count, before invoking handlers.

Plans use private immutable linked class instances, bounded recursion/tail calls and
multiple returns, not generated functions, Lua source, per-message argument arrays or
result tables. Each field captures its qualified type's class-owned `read`, `write` and `skip` operations
at compilation, not a fresh closure or repeated type-method lookup per field operation.
This binds entry points, not generated code or a new callback extension API; ordinary
library class methods are not a supported runtime monkey-patching surface.
Each compiler has a bounded round-robin cache of immutable field-step chains, sized by
the bootstrap `formatPlanCacheEntries` limit and keyed by the complete format signature
(ordered type descriptors, not diagnostic field names). Equality checks the field count
and each ordered type signature without retaining a duplicate format-signature string;
each cache entry reserves its bounded plan items.
Each returned codec still owns its own plan admission and logger; evicting or disposing
the compiler releases only cache ownership, so transferred codecs remain valid. Cache
insertion is best-effort under budget pressure, and codec admission may evict cached
entries before refusing for capacity. A cache ownership operation that throws or refuses
to release an entry closes the compiler and returns `codec_cache_failed`; disposal retains
the failed owner for a later cleanup retry. This cache is layout-only: **profile-dependent plan caching** remains L2 work,
as do schema manifests/binding, decoded-resource admission, arbitrary custom/composite
types and negotiated host profiles.
Decoded text/binary strings, native scalar snapshots and final output strings retain their documented allocation
exceptions. Current fixed warmed dispatch probes do not qualify arbitrary field counts,
inputs, throughput, startup memory or deep native/RSS allocation.

Full-native compiled fixtures add independent extreme-value/mixed nullable goldens,
exact signedness and before-prefix mode/domain rejection, mixed-mode declaration refusal,
every representative truncation, optional-padding rollback, coalescing and exact tuple
suppression. A separate unchanged 10,000-cycle/4 KiB probe covers actual compiled native
write and validating skip, **not allocating reads**.
The retained-value fixture preadmits 20,002 scalar slots/160,016 payload bytes, then measures
native byte-owner/workspace and plan construction, 20,000 retained positional native reads,
scratch replacement and owner retirement with GC stopped. Its fixed Lua-heap ceiling is
1,542,144 bytes, with separate 8 MiB process RSS/reported-high-water guards.
Decoded values remain valid after scratch mutation/retirement and their retention admission
remains charged after byte-owner cleanup. This qualifies the stated finite workload, not
every native graph, allocator count, interval-local peak or immediate RSS return.

```lua
local T = require("statesync.codec.WireTypes")
local Format = require("statesync.codec.Format")
local Compiler = require("statesync.codec.FormatCompiler")
-- budget, reader and writer are separately constructed bounded owners.
local compiler = Compiler:new({ budget = budget })
local result = compiler:compile(Format:new({
    { "enabled", T.bool },
    { "count", T.uint16 },
}))
assert(result.ok, result.error)
local codec = result.value
assert(codec:write(writer, false, 513))
local bytes = assert(writer:finish()) -- 00 01 02
assert(reader:reset(bytes))
local enabled, count = codec:readExact(reader)
assert(reader:ok(), reader:getError()) -- checked before using either field
assert(enabled == false and count == 513)
assert(codec:dispose().ok)
assert(compiler:dispose().ok)
-- The caller still owns reader, writer and budget.
```

### Implemented quantized scalars

```lua
local T = require("statesync.codec.WireTypes")
local position = T.fixed(0, 4096, 0.05)
local bounded = T.fixed(-1, 1, 0.5, { clamp = true })
assert(not position:validate(-1))
assert(bounded:validate(-100)) -- deliberately selects the lower endpoint on write
local minimum, maximum, step = bounded:getRange()
assert(minimum == -1 and maximum == 1 and step == 0.5 and bounded:isClamped())
```

`statesync.codec.FixedType` is an immutable qualified leaf, without a logger, native
workspace, clock or runtime resource owner. Requiring/declaring it selects no optional
dependency. It is independent of the byte owner's integer64 mode, has no preceding byte
barrier and packs with neighboring booleans/enums/flags/quantized values. `measure` and
`getBitBounds` report its fixed intrinsic bit count, excluding final message padding.
`T.optional(position)` is qualified; present singleton zero remains distinct from nil.

**Construction support policy.** Parameters are finite binary64 Lua numbers:
`maximum >= minimum`, `step > 0`, and `maximum - minimum` must remain finite.
For a nonsingleton, let `N` be the nearest integral binary64 normalized span
`(maximum - minimum) / step`, resolving exact halves upward. Require
`1 <= N <= 2^48 - 1` and **`minimum + N * step == maximum`**, using the same two
binary64 reconstruction operations as decoding. There is no partial final interval,
endpoint epsilon, inferred decimal arithmetic or silent range/step correction.
Thus `fixed(0, 0.3, 0.1)` fails on the qualified hosts, whereas
`fixed(0, 3 * 0.1, 0.1)` states the representable intended endpoint explicitly.
The documented `fixed(0, 4096, 0.05)` and `fixed(0, 1024, 0.01)` declarations pass.

Construction also requires conservative precision headroom:
`step > 8 * (spacing(N * step) + spacing(max(abs(minimum), abs(maximum))))`.
For finite nonnegative `x`, `spacing(0)` is `2^-1074`; otherwise it is
`max(2^-1074, 2^(frexp(x).exponent - 53))`. This bounds reconstruction spacing at
both the displacement and origin/endpoints and leaves margin for subtraction/division
when re-encoding a reconstructed code. It intentionally rejects some otherwise usable
grids rather than attempting to identify every representable grid; for example an origin
of `1e16` with step one is unsupported. Some very small subnormal-step grids are likewise
excluded. This is a fixed admission policy, not a tolerance applied to incoming values,
a proof for arbitrary floating-point implementations or a claim that decimal arithmetic
is exact. Qualified Lua 5.1/LuaJIT hosts use binary64; games must not change rounding/
flush-to-zero modes behind the library.

A singleton (`minimum == maximum`) has `N=0`, consumes zero bits and does not need
adjacent-grid precision headroom. It still requires a positive finite step and strict
input equality unless clamping was selected. Ordinary widths are the fewest bits fitting
`N+1` codes; unused patterns are invalid, not additional endpoints.

**Value rule.** Without clamping, outside finite values fail `fixed_out_of_range`;
nonnumbers/NaN/infinities fail `invalid_fixed_value` even with clamping.
Explicit clamping chooses the declared endpoint **before** normalization. For an interior
value, compute binary64 `q=(value-minimum)/step`, `whole=floor(q)`, then increment only
when `q-whole >= 0.5`. This resolves exact normalized half ties toward the greater grid
value, including negative ranges. It deliberately does not use `floor(q+0.5)`, which
would incorrectly round `0.49999999999999994` upward for origin zero/step one.
The code is bounded to `0..N`; reconstruction is `minimum + code * step`.
Arithmetic zero and declared zero endpoints are normalized to positive zero.
This specifies binary64 normalized-coordinate behavior, not ideal real-number ties
for an original value already rounded before entering Lua.

Reads and validating skips use the same whole-field semantic-maximum bit port.
Spare codes fail sticky `invalid_value` without changing the field's cursor/cache;
truncation/capacity refusal likewise precedes progress. Direct writes reject invalid
values through the fixed writer failure, whereas declaration/format validation retains
the detailed domain reason. Compiled writes preflight all fields before earlier output;
exact reads suppress the entire tuple on invalid nullable children or padding.

**Descriptor.** Exactly 27 bytes: version `01`, kind `13` (decimal 19), clamp byte
`00`/`01`, then little-endian canonical binary64 minimum, maximum and step, in that order.
The derived bit width and `N` are not separately serialized. Range, step and clamp policy
are semantic; field diagnostic names remain outside the layout descriptor.
Invalid range/step/options fail `invalid_fixed_range`, `invalid_fixed_step`,
`invalid_fixed_options`, `invalid_fixed_option` or `invalid_fixed_clamp`.
Unsupported counts/endpoints/headroom fail `fixed_step_limit`,
`fixed_endpoint_not_on_grid` or `fixed_precision_limit` at construction.
No peer-defined type/manifest parser, negotiated binding or general composite registry
is implemented by this scalar.

### Implemented bounded arrays

```lua
local T = require("statesync.codec.WireTypes")
local numbers = T.array(T.uint16, 8)
assert(numbers:validate({ 10, 20 })) -- dense input may omit its count
local maybe = T.array(T.optional(T.bool), 3)
local value = { n = 3, [2] = false, [3] = true }
assert(maybe:validate(value)) -- nil, false, true; wire bytes 03 1A
-- Decoding returns { n = 3, [2] = false, [3] = true }, not a shortened list.
-- Iterate 1..decoded.n; # and ipairs cannot represent nullable holes/trailing nils.
```

`statesync.codec.ArrayType` captures an exact qualified child and a required inclusive
maximum from zero through bootstrap `codecArrayItems=65535`. Missing, noninteger,
nonfinite, negative or larger maxima fail `invalid_array_maximum`. Zero declares an
empty-only array, still with a count prefix and all recursive representation/depth checks.
Declarations are immutable cold values without runtime loggers/storage/workspaces.
Maximum-bit planning detects repeated byte-offset states and skips complete cycles: it
evaluates the child's bound at most 15 times regardless of the declared count, while
preserving exact alignment and overflow checks. Actual value encoding and decoding
still perform work proportional to the admitted element count.
Exact builtin recursive qualification includes arrays, structs and nullable children, plus
library-owned named wrappers around qualified children; arbitrary subclasses, role-only
extensions and unresolved entity/symbol types remain unqualified.

Input must be a plain table, without metatables, unknown named keys or nonpositive/
fractional/out-of-range indices. With no `n`, keys must be exactly `1..count`; neither
`#` nor unspecified sparse-table length is used. An explicit finite integer `n` within
the declared maximum permits missing indices **only when the child accepts nil**.
All present indices must be within `1..n`. Nonnil false remains an element.
Decoded arrays **always** have `n`, even when empty or dense. It is local table metadata
derived from the count prefix, not an additional field on the wire. Caller-created
aliases/mutation are not frozen by these codecs; future typed-event/schema capture owns
that separate requirement.

The array starts at a byte boundary and writes a canonical uint32 LEB128 count, followed
by elements in increasing index order. Each child retains its own packed/aligned rules;
arrays do not add terminal padding. Nested array counts therefore insert byte barriers,
while an ordinary packed field following the last element may share its final byte.
An empty array is `00`, distinct from an absent optional array. A present empty optional
array is `01 00`. Count 65,535 is `FF FF 03`; spare/oversized/noncanonical count encodings
fail before materialization or child loops.

Descriptors are version `01`, kind `14` (decimal 20), uint32LE maximum count, uint16LE
child-descriptor length and the complete child descriptor. The maximum and recursive
child meaning are semantic, including names/clamp policies in child descriptors.
The complete descriptor stays within 65,535 bytes. `array_signature_limit` rejects an
oversized wrapper rather than truncating it.

**Expansion/work planning.** `codecTypeDepth=16` counts array/struct/optional layers, including
empty-only declarations; leaf height is zero. `codecDecodedItems=65536` limits logical
decoded containers/value slots: a leaf costs one, optional costs its child's maximum,
and an array costs `1 + maximum * childMaximum`. A whole positional `Format` sums all
field costs under the same ceiling, even for shared definition references. Failure is
`codec_type_depth_limit` or `codec_decoded_item_limit`, before publication/compilation.
This rejects exponential nested zero-width expansion even when wire bytes would be tiny.
Getters expose those immutable bounds for the decoding feature's **separate admission**.
Logical items are not exact Lua bytes, GC/native/RSS reservations, update-time guarantees,
or permission to decode/retain many messages without feature-level budgets. String/native
payloads retain their existing accounting/lifetime contracts. Declared maxima are not
buffer grants; actual compiled values must still fit the 262,144-byte message/storage
ceiling, including count prefixes, neighboring fields and padding.

Direct/compiled writes validate the complete table graph, exact child domains, mode and
whole capacity before any count/padding/output mutation. Parsing checks count before
allocating its table; reads produce caller-owned tables/native snapshots, while validating
skips allocate neither. Any late child failure restores the entire array cursor/cache,
including preceding alignment/count progress, without clearing the sticky error or
enlarging the slice. Compiled exact reads withhold all positional values on later failure.
Empty arrays and absent optional arrays preserve recursive numeric/native64 requirements;
contents never select a mode. These contracts assume the normal single-owner Lua execution
model and unchanged library methods, not mutation through debug hooks/concurrent access.
Shape failures report `invalid_array_value`, `invalid_array_count`,
`invalid_array_index` or `sparse_array_value` from validation. Child reasons remain specific;
I/O uses existing fixed sticky failures. Compiler-local layout-plan caching is implemented;
schema/manifest binding, decoded-retention admission and the remaining composite catalogue
remain unimplemented.

### Implemented named structs

The current finite full checkpoint passes 429 cases on each of three fresh Windows
LÖVE hosts, 429 on Linux LÖVE and 423 on standalone Linux LuaJIT with unchanged ordinary
heap guards. See the [qualification history](Testing.md#composite-integration-qualification-blocker).
This is not a guarantee of zero allocation during arbitrary VM/JIT churn; decoded maps
still intentionally allocate and require the owning feature's separate retention admission.

```lua
local T = require("statesync.codec.WireTypes")
local point = T.struct({
    { "x", T.fixed(-1, 1, 0.5) },
    { "enabled", T.bool },
    { "note", T.optional(T.string8) },
})
local points = T.array(point, 16)
assert(point:validate({ x = 0.25, enabled = false })) -- note is absent, not a required default
assert(points:validate({ { x = 0, enabled = true }, { x = 1, enabled = false, note = "" } }))
```

`statesync.codec.StructType` reuses `Format`'s immutable ordered declaration validation:
zero through 64 exact `{ name, qualifiedType }` tuples, unique ASCII identifier names
of at most 64 bytes, bounded descriptors/bit arithmetic and compatible recursive typed64
requirements. An unordered name/type dictionary is rejected; table traversal never
chooses wire order. Mutating the declaration table afterward does not change the type.

Values must be plain named maps with only declared keys. No metatables, getters,
conversion hooks, numeric keys or extra fields are accepted. Missing non-optional
values fail the child's validator; optional nil/missing values stay absent in a decoded
map. False, zero and empty values remain explicit. A declared property named `n` is an
ordinary game property, distinct from its enclosing array's count metadata.
Failures report `invalid_struct_value`, `unknown_struct_field` or the specific child
domain reason in validation; I/O retains the existing fixed sticky failures.

Structs begin on a byte boundary; each field keeps its own packed/aligned semantics and
there is **no terminal struct padding**. Following packed fields can share the last
byte. An empty struct consumes zero intrinsic bits but still validates/flushes its
leading alignment barrier. For example a packed true, empty struct, then another true
encodes as `01 01`, not `03`. Optional structs include the presence-to-struct barrier
at the actual starting offset. Arrays of structs likewise align each map start.
Complete map reads/skips roll back their entire scalar cursor/cache on late failure;
they never clear errors, expose partial maps or enlarge a slice. Compiled exact reads
withhold the entire positional tuple on later child/padding/trailing-data failure.
Writes preflight map shape, all descendants, representation and complete capacity before
any leading padding/field output.

Descriptors contain version `01`, kind `15` (decimal 21), uint8 field count, then for
each field: uint8 name byte length, exact ASCII name, uint16LE child-descriptor length,
complete child descriptor. **Property names and order are semantic**, unlike diagnostic
labels of an outer positional Format. Renaming a property changes named decoding and
must change its descriptor. `struct_signature_limit` rejects metadata over 65,535 bytes;
the enclosing Format has its own complete-signature ceiling including wrapper headers.

Height is one plus the maximum child height (one for an empty struct); maximum decoded
items are **one map container plus the sum of child bounds**. The common depth-16 and
65,536-item ceilings apply through arbitrary qualified array/struct/optional composition
and across a whole positional format. `getNestingDepth`/`getMaximumDecodedItems` are
planning only. Reads intentionally allocate caller-owned maps and any native/string
children; validating skips do not materialize them. Input/plan reservations do not admit
decoded retention. Native requirements remain construction-fixed even when all fields
are absent or a parent array is empty. Schema/manifest registration, decoded-retention
admission, profile binding, arbitrary extensions and stateful symbol/entity resolution
are still separate unfinished work.

## Components

```text
+----------------------------- codec/ ------------------------------+
|                                                                   |
|   WireTypes  ---------------->  Format  ------>  FormatCompiler   |
|   registry of field types       ordered fields    compiles plans  |
|   (size, range, read, write)    + signature       and objects     |
|                                                        |          |
|                                                        v          |
|                                              +------------------+ |
|                                              | Codec            | |
|                                              |   write(w, ...)  | |
|                                              |   read(r) -> ... | |
|                                              |   skip(r)        | |
|                                              |   validate(...)  | |
|                                              +--------+---------+ |
|                                                       |           |
|   ByteWriter  <---------------------------------------+           |
|   ByteReader  <---------------------------------------+           |
|        |                                                          |
|        v                                                          |
|   backend/FfiBackend   (uint8_t buffers, casts)   preferred       |
|   backend/PureBackend  (string.byte / string.char) fallback       |
+-------------------------------------------------------------------+
```

## Wire types

The following is the **complete target catalogue**; the implemented primitive subset and
direct module imports are listed above. The facade and remaining factories do not exist yet.

`sync.types` exposes the `WireTypes` factory class. Its parameterized factories, such as
`T.fixed(...)` and `T.enum(...)`, are static methods called on that class; predefined types
such as `T.uint8` are class fields. `local T = sync.types` is an alias, not a collection of
standalone functions.

All multi-byte values are little-endian. `float32` and `float64` use IEEE-754 binary32 and
binary64 bit layouts respectively; the FFI and pure backends must produce identical bytes.
Sizes are fixed by the type so that a format's minimum and maximum encoded size can be
computed before anything is sent.

| Type | Wire size | Lua value | Notes |
| --- | --- | --- | --- |
| `bool` | 1 bit | boolean | Packed with neighboring bit fields |
| `int8`, `uint8` | 1 byte | number | Range-checked on write |
| `int16`, `uint16` | 2 bytes | number | |
| `int32`, `uint32` | 4 bytes | number | |
| `int64`, `uint64` | 8 bytes | number | Exact only within ±2^53 by default; opt-in FFI `int64_t`/`uint64_t` cdata for the full range |
| `varint`, `varuint` | 1–5 bytes | number | LEB128; `varint` is zigzag-encoded; 32-bit range |
| `float32` | 4 bytes | number | |
| `float64` | 8 bytes | number | Lossless for Lua numbers |
| `fixed(min, max, step, options?)` | fewest bits that fit | number | Implemented packed 0–48 bits on admitted binary64 grids; strict by default, explicit `{ clamp = true }` endpoint policy |
| `string8` | 1-byte length + bytes | string | Short string, up to 255 bytes |
| `string16` | 2-byte length + bytes | string | Up to 65,535 bytes |
| `string32` | 4-byte length + bytes | string | Long string; always subject to `Limits` |
| `bytes(n)` | n bytes | string | Fixed-size blob, for example a 16-byte identifier |
| `blob16`, `blob32` | length + bytes | string | Binary data, not validated as text |
| `enum{...}` | fewest bits that fit | string | Names map to indexes in declaration order |
| `flags{...}` | 1 bit per name | table or number | Set of named booleans |
| `symbol` | flag + `varuint` or inline string | string | Index into the connection's interned string table, or the string itself while the index is not yet known to the receiver |
| `entity` | Profiled net-id bits + generation bits | entity or nil | Reference resolved against the receiver's world and connection profile |
| `entityIdentity` (planned) | Bounded, versioned global entity id + world-instance id | immutable identity value | Does not resolve to a live handle; used for associated events that can outlive despawn. The exact encoding participates in profile/schema negotiation. |
| `optional(T)` | 1 bit + T | value or nil | |
| `array(T, max)` | canonical varuint count + items | table | Implemented; mandatory max, explicit-n decoded shape, recursive height/item bounds |
| `struct(fields)` | fields in explicit order | table | Implemented ordered name/type tuples; semantic property names, exact plain maps; reads allocate |

Notes on the requested widths:

- Integers are offered at 1, 2, 4, and 8 bytes, signed and unsigned. Lua 5.1 numbers are
  doubles, so 8-byte integers are exact only up to 2^53 unless the cdata option is used.
- There is no native 16-byte integer. Sixteen-byte values (UUIDs, hashes) are `bytes(16)`.
- "Strings and long strings" are `string8`/`string16`/`string32`, chosen per field.

For `fixed(min, max, step)`, quantize by computing the nearest integral step from `min`;
exact half-step ties round toward the greater representable value. Reject values outside
`[min, max]` unless the declaration opts into clamping. Clamping clamps to the declared
endpoint before quantization and is part of the schema signature. The manifest contains the
validated range and step, so clients never infer them from local code.
The scalar is implemented under the [binary64 grid support policy](#implemented-quantized-scalars);
its future manifest integration remains planned.

Compiled packet and protocol-reference codec objects specialize on the complete validated
connection profile, not hardcoded widths. Application-declared `int32`, floats, strings,
custom formats and ordinary `varuint` retain their declared semantics; negotiation must not
silently narrow or reinterpret game attributes. Profile-sized protocol roles, including
entity references inside application formats, make those codecs profile-dependent. Their
cache keys include both the format/schema signature and complete profile. The fixed
bootstrap codec is available before any profile exists.

### Custom types

`T.named(name, inner)` provides a bounded local semantic name for an existing qualified
immutable type. Names are ASCII identifiers of at most 64 bytes. The descriptor includes
both the name and the complete child signature, but the wrapper adds no wire bytes; it
preserves child validation, measurement, alignment, decoded-item bounds and integer64
requirements. It contributes one layer to the common nesting limit, allocates no runtime
owner, and delegates hot read/write/skip paths without per-operation tables. This is a
local composition helper, not a name-to-type registry or a peer-supplied type mechanism.

```lua
local T = require("statesync.codec.WireTypes")
local Position = T.named("Position", T.struct({
    { "x", T.int16 },
    { "y", T.int16 },
}))
```

The value remains the child's plain named map; only its canonical type descriptor gains
the local semantic name.

#### Local named-composition registry

`statesync.codec.TypeRegistry` gives one owner a bounded local name-to-composition
catalogue. It accepts only existing qualified declarations and returns the same
immutable `T.named` values used by `Format`; it never installs peer-provided code.

| API | Implemented behavior |
| --- | --- |
| `TypeRegistry:new({ budget, logger?, maximumEntries?, maximumSignatureBytes? })` | Reserves the entire registry capacity up front from an `items`/`bytes` budget; defaults are 16 entries and 65,536 bytes. Entry capacity is 1–256. Signature capacity may be zero through `maximumEntries * (65,535 + 64)` bytes. Constructor failure releases owned resources or throws a fenced registry for disposal retry. |
| `register(name, inner)` | Returns a `Result` containing a named qualified composition. Duplicate names, invalid names, unqualified children, exhausted entry/byte capacity or failed composition reject without changing the catalogue. |
| `get(name)` | Returns a `Result` containing the previously registered value, or an explicit invalid/unknown/closed error. |
| `status()` | Returns cached state, entry count and used/maximum signature bytes without progressing work. |
| `dispose()` | Fences registration and lookup, drops registry references and releases its logger and reservation. Failed cleanup remains fenced and can be retried. |

The fixed reservation charges `maximumEntries + 1` logical items and the configured byte
capacity, regardless of occupancy. Each entry consumes the name's byte length plus the
complete named signature length from that capacity; validation and byte preflight precede
construction. Logical accounting is not a deep heap measurement and does not include
the child's ownership or caller-retained references. A returned declaration can outlive
the registry; its caller must account for its own retention. Register separately on
each side with identical names and child descriptors; this local lookup does not parse a
manifest, negotiate peer compatibility, or qualify arbitrary extension callbacks.

```lua
local TypeRegistry = require("statesync.codec.TypeRegistry")
local T = require("statesync.codec.WireTypes")
local registry = TypeRegistry:new({
    budget = budget, maximumEntries = 4, maximumSignatureBytes = 1024,
})
local position = registry:register("Position", T.struct({
    { "x", T.int16 }, { "y", T.int16 },
}))
assert(position.ok, position.error)
local positionType = position.value
assert(registry:get("Position").value == positionType)
assert(registry:dispose().ok)
```

Arbitrary `WireType` subclass registration/qualification, manifest composition parsing and
negotiated binding remain unimplemented. A future extension registry must describe types by
composition, never executable peer code, and ensure the same named composition is
available on both sides. User callbacks must prove that reads and skips stay within the
reader's remaining slice; they cannot enlarge the message boundary or allocate from a
peer-controlled count.

## Formats

Primitive and composite declarations, `Format` and measurement are implemented above.
The top-level `statesync` facade shown in the example remains target API.

A format is an ordered field list. Order is part of the contract: it is the parameter order
of an operation and the layout of an attribute group.

```lua
local T = statesync.types

local format = statesync.Format:new({
    { "x",      T.int32 },
    { "y",      T.int32 },
    { "sprint", T.bool },
    { "stance", T.enum({ "stand", "crouch", "prone" }) },
})
```

Each format has:

- a **signature**: a canonical string of its field types. A compiler reuses immutable
  field-step plans for matching signatures while each compile returns an independently
  owned codec.
- a **size bound**: minimum and maximum bytes, used to reject a message that could never fit
  its delivery mode and to pre-size buffers.
- a **bit plan**: consecutive bit-sized fields (`bool`, `enum`, `flags`, `fixed`,
  `optional` markers) are packed into shared bytes. A message always ends on a byte boundary.

Optional values are supported only through explicit `optional(T)` markers. There are no
implicit absent fields, nullable tables, or unknown-field skipping rules. Field order is
wire order. A format revision that adds, removes, or reorders a field is a schema change;
the format does not carry an independent version byte. Recursive or cyclic types are
rejected at freeze.

## Compiled codec objects

Compiled positional codecs support the qualified scalar and composite catalogue, including
arrays, structs, optionals and named compositions. Each compiler reuses a bounded,
compiler-local cache of immutable field-step chains, sized by the bootstrap
`formatPlanCacheEntries` limit; every returned codec retains independent admission and
cleanup ownership. Profile-dependent plan caches and negotiated capability bindings remain
L2 work.

`FormatCompiler` produces a `FormatCodec` subclass instance with four methods per format:

| Method | Purpose |
| --- | --- |
| `write(writer, a, b, c, ...)` | Encodes positional values. No table is built for the arguments. |
| `read(reader) -> a, b, c, ...` | Decodes to multiple return values. No table is built for the results. |
| `skip(reader)` | Advances past one encoded instance without materializing values. |
| `validate(a, b, c, ...) -> ok, fieldIndex, reason` | Checks types and ranges before a send is queued. |

The compiler validates the format and builds a bounded plan of typed codec objects and
metadata. Those objects use class methods, not generated functions, source chunks or
per-field closure arrays. Manifest input is never executable Lua. Layout-only cache matches
use canonical format signatures; profile/negotiation-dependent cache keys are not part of
this L1 cache. Both FFI and pure backends use the same test vectors and produce identical
bytes. Benchmark object dispatch before making performance claims; see [Object model](ObjectModel.md).

## Writers and readers

| Aspect | Design |
| --- | --- |
| Buffers | A `ByteWriter` owns a fixed preflight-reserved buffer and is reused. One datagram is assembled in place and converted to a Lua string once, when it is handed to the transport. Capacity changes require a newly admitted owner, never hidden hot-path growth. |
| Backends | `FfiBackend` writes into `uint8_t` arrays; `PureBackend` reuses single-byte strings. Both currently share portable numeric field logic. Future host capability detection/freezing selects a backend once; validated native casts are an optimization, not different numeric semantics. |
| Bounds | Every read checks the remaining length. A failed read sets a sticky error on the reader; later reads return zero values. The caller checks `reader:ok()` once per message. |
| Limits | String, blob, and array lengths are checked against both the type's own maximum and `Limits` before memory is reserved. |
| Errors | Reads never raise. Malformed input sets a sticky reader error. Invalid writes fail validation in every build; only a field that explicitly declares clamping may clamp its quantized value. |
| Bit packing | The writer keeps a bit accumulator. Bits are packed least-significant first and flushed at the next byte-aligned field or at message end. |

## Decoding untrusted values

A decoder's job is not only to read bytes but to refuse values that would hurt the code that
receives them. These checks apply on both sides, because a client must not trust a server
either.

| Value | Check on decode | Why |
| --- | --- | --- |
| `string8`, `string16`, `string32` | Valid UTF-8, by default | LÖVE raises an error when asked to draw invalid UTF-8, so one malformed name would otherwise crash every client that displays it. Binary data uses `blob` types. |
| `float32`, `float64`, `fixed` | Finite on write and decode, with no non-finite opt-in in the initial protocol | NaN and infinities invalidate ordinary arithmetic, comparisons and state tracking |
| `int64`, `uint64` as Lua numbers | Within the exactly representable range | A value that silently lost precision is worse than a rejected message |
| `enum`, `flags` | Index within the declared names | |
| `array`, strings, blobs | Count and length within the type's maximum and `Limits`, before memory is reserved | |
| `varint`, `varuint` | At most five bytes; no overlong encodings | |
| `entity` | Generation matches on resolve | A stale reference resolves to nil, never to a different entity |

A failed check fails the whole message. It is counted and attributed to the sender.

The initial finite codec defaults are:

| Limit | Initial default | Scope |
| --- | ---: | --- |
| `maxStringBytes` | 65,535 bytes | One text value, before decode/copy |
| `maxBlobBytes` | 256 KiB | One binary value |
| `maxArrayElements` | 4,096 | One array |
| `maxStructDepth` | 16 | Nested composed types |
| `maxDecodedMessageBytes` | 256 KiB | One decoded message, including fields |

These are conservative starting defaults, not guarantees that a workload fits. A game may
lower them; raising them requires a matching per-connection, per-peer, and global memory
budget. The startup validator rejects zero, negative, inconsistent, or effectively
unbounded settings. Limits are checked before copying or allocating and are reported with
the name of the limit, not the rejected peer value.

### Canonical encoding

The initial numeric policy is finite-only (R029). Writers normalize negative zero to
positive zero; readers reject a negative-zero wire representation rather than accept two
encodings for the same canonical value. Unused alignment/padding bits must be zero and
nonzero padding fails decode. Non-finite exceptions would require a separately versioned
data-only type, not an attribute option that can reach spatial/control logic.

Every codec satisfies `encode(decode(bytes)) == bytes` for every byte string it accepts, and
quantized and 32-bit float fields round the same way on every platform and backend. This is
what lets two sides compare state by digest: a server holding `120.337` and a client holding
the decoded `120.35` agree, because both encode to the same bytes. State audit and backup
digests use a separately specified, profile-independent canonical representation, including
stable identities rather than connection-local references; otherwise peers with different
profiles could disagree about equivalent state. See
[Resilience](Resilience.md#state-audit-and-resync).

### When compilation fails

Custom-type qualification covers encoded size, decoded heap/element overhead and maximum
work for `read`, `write` and `skip`, not just byte length (R030). Test truncated and malformed
inputs, canonical values, trailing data and skip/read validation parity. Unknown or
unqualified implementations are not made trustworthy by a peer manifest. Runtime extension
faults fail the current decode at its named boundary; never continue with partly consumed
input or invoke arbitrary object conversions.

Immutable compiled plans key by schema/type signature and complete profile. Reusing encoded
bytes additionally requires identical reference-binding identity/generation and audience/
exposure revision (R028). Do not put mutable connection mappings in shared declarations.

If a plan cannot be compiled, binding fails with a named error rather than installing a
partial codec. In development builds each compiled codec also encodes and decodes one
sample when it is created, so a compiler defect shows up at bind time and not as corrupted
state later. On a big-endian host the FFI backend is not used.

## Size-reducing features

| Feature | Use |
| --- | --- |
| Quantized numbers | `fixed(0, 1024, 0.01)` stores a position in 17 bits instead of 32. The step is the precision the game accepts. |
| Variable-length integers | Generic `varuint` fields use one byte below 128; profiled protocol ids use their selected bit widths instead. |
| Symbols | Repeated strings (asset names, animation names) are sent once and referenced by index afterwards. The table is seeded from the manifest and extended over a reliable stream. A symbol is referenced by index only once the receiver has acknowledged its definition; until then the string is sent inline, so unreliable traffic never refers to a symbol the receiver has not learned. |
| Change masks | State updates send only changed attributes, selected by a per-class bit mask. See [Replication](Replication.md). |
| Block compression | Large blocks (manifest, baseline) go through the `Compressor` interface. Per-packet compression is not planned: small packets rarely benefit and it costs CPU on every send. |

## API sketch

```lua
local codec = format:compile()

local buffers = statesync.Budget:new({
    limits = statesync.Limits:new({ items = 1201, bytes = 2400 }),
})
local writer = statesync.ByteWriter:new({ budget = buffers, capacity = 1200 })
codec:write(writer, 10, -4, true, "crouch")

local bytes = assert(writer:finish())
local reader = statesync.ByteReader:new({ budget = buffers, maximumBytes = 1200 })
assert(reader:reset(bytes))
local x, y, sprint, stance = codec:read(reader)
local result = reader:finish()
if not result.ok then
    -- Handle a truncated, invalid, or trailing-byte message.
end
```

The complete `statesync` facade (including reader and writer exports) and
`Format:compile()` convenience in this sketch remain planned; the format,
`FormatCompiler` and direct module reader/writer APIs are implemented. Game code
rarely touches this layer directly. Formats are derived from attribute/operation
declarations; see [Schema](Schema.md).

`read` consumes exactly one format instance. The message decoder must call
`reader:finish()` after the last field: it returns a `Result` distinguishing a truncated or
invalid read from unexpected trailing bytes. A partially read body is never accepted just
because the fields read before the error happened to be valid. This check is mandatory for
both client and server input.

## Limits and failure reports

`Limits` is the authoritative finite budget set. A type's declared maximum, the format's
compiled maximum size, and the receiving owner's configured byte/count/depth caps all apply;
the strictest applicable cap wins. A length prefix is checked against every cap before
copying, growing a buffer, or creating a table. `string32` and `blob32` describe the width of
their prefix, not permission to allocate a multi-gigabyte value.

Freeze-time compilation returns a bounded `CompileReport` containing stable error codes,
the affected declaration path, and a short explanation. It reports independent declaration
errors together up to a configured diagnostic cap, then records that further errors were
omitted. Runtime decode failures use a `Result` code such as `truncated`, `invalid_value`,
`limit_exceeded`, `unsupported_type`, or `trailing_bytes`; peer-controlled text is never
copied into the error. A caller must distinguish invalid game-authored values from malformed
network bytes and may not turn either into a success-shaped fallback.

--- Validates and admits established packet bodies and optional fragment controls.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local RingBuffer = require("statesync.core.RingBuffer")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local CompiledCodec = require("statesync.codec.CompiledCodec")
local MessageHeader = require("statesync.connection.MessageHeader")
local PacketAdmission = require("statesync.connection.PacketAdmission")
local ReliableReceiver = require("statesync.connection.ReliableReceiver")
local OrderedWindow = require("statesync.connection.OrderedWindow")
local SequencedWindow = require("statesync.connection.SequencedWindow")
local FragmentEnvelope = require("statesync.connection.FragmentEnvelope")
local FragmentRegistry = require("statesync.connection.FragmentRegistry")
local FragmentReceiver = require("statesync.connection.FragmentReceiver")

--- @class SyncPacketFragments
--- @field envelope SyncFragmentEnvelope Exclusively borrowed fragment-envelope codec.
--- @field typeId integer Reserved outer fragment message type.
--- @field registry SyncFragmentRegistry Exclusively borrowed reassembly registry.
--- @field output SyncRingBuffer Exclusively borrowed completed-block queue.
--- @field reader SyncByteReader Exclusively borrowed body-validation reader.
--- @field writer SyncByteWriter Exclusively borrowed complete-frame header writer.
--- @field timeout number Positive active-time assembly deadline interval.
--- @field progressType integer? Reserved authenticated fragment-progress type; defaults to disabled.
--- @class SyncPacketFragmentProfile: SyncPacketFragments
--- @field description SyncFragmentDescription Internally owned reusable identity scratch.

--- @class SyncPacketBinding
--- @field typeId integer Selected message type ID.
--- @field mode SyncDeliveryMode Selected type delivery mode.
--- @field stream integer? Selected ordered or sequenced stream ID.
--- @field codec SyncCompiledCodec Borrowed compiled message format.
--- @field receiver SyncReliableReceiver|SyncOrderedWindow|SyncSequencedWindow? Borrowed matching receive owner.

--- @class SyncPacketReceiverOptions
--- @field budget SyncBudget Borrowed items-and-bytes accounting scope.
--- @field header SyncMessageHeader Borrowed selected message-header codec.
--- @field admission SyncPacketAdmission Exclusively borrowed packet admission coordinator.
--- @field output SyncRingBuffer Exclusively borrowed unreliable-delivery queue.
--- @field bindings SyncPacketBinding[] Complete nonempty selected type mappings.
--- @field maximumFrames integer Maximum frames in one packet, 1 through 256.
--- @field maximumFrameBytes integer Maximum complete encoded frame bytes, 1 through 1200.
--- @field fragments SyncPacketFragments? Explicit fragment receive profile, disabled by default.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncPacketReceiver
--- @field protected logger SyncLogger? Owned diagnostic handle.
--- @field private _reservation SyncReservation? Owned mapping, staging and temporary-frame capacity.
--- @field private _header SyncMessageHeader? Borrowed selected header codec.
--- @field private _admission SyncPacketAdmission? Borrowed packet coordinator.
--- @field private _output SyncRingBuffer? Borrowed unreliable-delivery queue.
--- @field private _bindings table<integer, SyncPacketBinding>? Copied type-indexed mappings.
--- @field private _frames table<integer, string|false>? Preallocated staged output frames.
--- @field private _stagedCount integer Number of staged unreliable frames.
--- @field private _stagedBytes integer Total staged unreliable-frame bytes.
--- @field private _queueTail integer? Saved output tail before pending appends.
--- @field private _queueCount integer? Saved output count before pending appends.
--- @field private _queueBytes integer? Saved output byte count before pending appends.
--- @field private _queueAttempts integer Number of output slots potentially touched.
--- @field private _maximumFrames integer Maximum frames parsed per packet.
--- @field private _maximumFrameBytes integer Maximum complete encoded frame length.
--- @field private _fragments SyncPacketFragmentProfile? Copied fragment profile and borrowed owners.
--- @field private _newFragmentBlock integer? Newly opened block requiring rollback cleanup.
--- @field private _fragmentProgress integer? Highest authenticated remote block retirement floor.
--- @field private _time number Last accepted fragment active-time observation.
--- @field private _pending boolean Whether packet rollback requires completion.
--- @field private _failPhase "owners"|"completion"|"registry"|"output"|"done" Terminal cleanup phase.
--- @field private _failKey integer? Last receive binding visited during terminal cleanup.
--- @field private _failed boolean Whether an internal failure fenced further admission.
--- @field private _closed boolean Whether final cleanup has begun.
--- @field private _busy boolean Whether parsing or cleanup is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local PacketReceiver = Class.define("SyncPacketReceiver")

--- Validates the type mappings before accepting packets.
--- @param bindings any Candidate dense array of selected mappings.
--- @param header SyncMessageHeader Open selected header.
--- @return integer count Number of valid entries.
function PacketReceiver._validateBindings(bindings, header)
    assert(type(bindings) == "table" and getmetatable(bindings) == nil, "invalid_packet_bindings")
    local count = 0
    for key in next, bindings do
        count = count + 1
        assert(count <= 256 and MessageHeader._inRange(key, 1, 256), "invalid_packet_bindings")
    end
    assert(count > 0, "invalid_packet_bindings")
    for index = 1, count do
        local entry = rawget(bindings, index)
        assert(type(entry) == "table" and getmetatable(entry) == nil, "invalid_packet_binding")
        for key in next, entry do
            assert(key == "typeId" or key == "mode" or key == "stream" or key == "codec" or key == "receiver",
                "invalid_packet_binding")
        end
        assert(MessageHeader._inRange(entry.typeId, 0, header._typeMaximum), "invalid_packet_type")
        assert(Class.isInstance(entry.codec, CompiledCodec) and not entry.codec._disposed,
            "invalid_packet_codec")
        if entry.mode == "unreliable" then
            assert(entry.stream == nil and entry.receiver == nil, "invalid_packet_receiver")
        elseif entry.mode == "reliable" then
            assert(entry.stream == nil and Class.isInstance(entry.receiver, ReliableReceiver)
                and not entry.receiver._closed and not entry.receiver._failed, "invalid_packet_receiver")
        elseif entry.mode == "ordered" then
            assert(MessageHeader._inRange(entry.stream, 0, header._streamMaximum)
                and Class.isInstance(entry.receiver, OrderedWindow)
                and not entry.receiver._closed and not entry.receiver._failed, "invalid_packet_receiver")
        else
            assert(entry.mode == "sequenced" and MessageHeader._inRange(entry.stream, 0, header._streamMaximum)
                and Class.isInstance(entry.receiver, SequencedWindow)
                and not entry.receiver._closed, "invalid_packet_receiver")
        end
        for previous = 1, index - 1 do
            local other = rawget(bindings, previous)
            assert(other.typeId ~= entry.typeId, "duplicate_packet_type")
            if other.mode == entry.mode then
                if entry.mode == "reliable" then
                    assert(other.receiver == entry.receiver, "inconsistent_packet_receiver")
                elseif entry.mode == "ordered" or entry.mode == "sequenced" then
                    assert((other.stream == entry.stream) == (other.receiver == entry.receiver),
                        "inconsistent_ordered_packet_stream")
                end
            end
        end
    end
    return count
end

--- Creates a bounded receiver for a caller-selected unfragmented message profile.
--- Failed constructor rollback throws the fenced owner for an explicit cleanup retry.
--- @param options SyncPacketReceiverOptions Borrowed profile, mappings and limits.
--- @return SyncPacketReceiver receiver Open receiver with no packet pending.
function PacketReceiver:new(options)
    assert(self == PacketReceiver, "invalid_packet_receiver_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_packet_receiver_options")
    for key in next, options do
        assert(key == "budget" or key == "header" or key == "admission" or key == "output" or key == "bindings"
            or key == "maximumFrames" or key == "maximumFrameBytes" or key == "fragments" or key == "logger",
            "invalid_packet_receiver_option")
    end
    local budget, header, admission, output = options.budget, options.header, options.admission, options.output
    assert(Class.isInstance(budget, Budget) and not budget._disposed
        and budget:getLimits():has("items") and budget:getLimits():has("bytes"),
        "invalid_packet_budget")
    assert(Class.isInstance(header, MessageHeader) and not header._closed, "invalid_packet_header")
    assert(Class.isInstance(admission, PacketAdmission) and not admission._closed and not admission._failed,
        "invalid_packet_admission")
    assert(Class.isInstance(output, RingBuffer) and not output._closing, "invalid_packet_output")
    assert(MessageHeader._inRange(options.maximumFrames, 1, 256), "invalid_packet_frame_count")
    assert(MessageHeader._inRange(options.maximumFrameBytes, 1, Limits.bootstrap():get("bootstrapDatagramBytes")),
        "invalid_packet_frame_bytes")
    local count = PacketReceiver._validateBindings(options.bindings, header)
    local fragments = options.fragments
    if fragments ~= nil then
        assert(type(fragments) == "table" and getmetatable(fragments) == nil, "invalid_packet_fragments")
        for key in next, fragments do
            assert(key == "envelope" or key == "typeId" or key == "registry" or key == "output"
                or key == "reader" or key == "writer" or key == "timeout" or key == "progressType",
                "invalid_packet_fragments")
        end
        assert(Class.isInstance(fragments.envelope, FragmentEnvelope) and not fragments.envelope._closed
            and not fragments.envelope._reader and fragments.envelope._messages == header
            and fragments.envelope._fragments and not fragments.envelope._fragments._closed
            and MessageHeader._inRange(fragments.typeId, 0, header._typeMaximum),
            "invalid_packet_fragments")
        assert(Class.isInstance(fragments.registry, FragmentRegistry) and not fragments.registry._closed
            and not fragments.registry._failed and Class.isInstance(fragments.output, RingBuffer)
            and not fragments.output._closing and fragments.output ~= output and admission._capacity >= 2
            and fragments.envelope._maximumBytes <= fragments.registry._maximumBytes
            and fragments.envelope._maximumFragments <= fragments.registry._maximumFragments
            and fragments.envelope._maximumFragmentBytes <= fragments.registry._maximumFragmentBytes
            and fragments.envelope._fragments._blockMaximum <= fragments.registry._maximumBlockId,
            "invalid_packet_fragments")
        assert(Class.isInstance(fragments.reader, Reader) and not fragments.reader._disposed
            and fragments.reader._maximumBytes >= fragments.registry._maximumBytes
            and Class.isInstance(fragments.writer, Writer) and not fragments.writer._disposed,
            "invalid_packet_fragments")
        assert(FragmentReceiver._clock(fragments.timeout) and fragments.timeout > 0, "invalid_packet_fragments")
        for index = 1, count do
            assert(options.bindings[index].typeId ~= fragments.typeId, "duplicate_packet_fragment_type")
        end
        if fragments.progressType ~= nil then
            assert(MessageHeader._inRange(fragments.progressType, 0, header._typeMaximum)
                and fragments.progressType ~= fragments.typeId, "invalid_fragment_progress_type")
            for index = 1, count do
                assert(options.bindings[index].typeId ~= fragments.progressType, "invalid_fragment_progress_type")
            end
        end
    end
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _header = header, _admission = admission, _output = output, _bindings = {}, _frames = {},
        _stagedCount = 0, _stagedBytes = 0, _queueAttempts = 0, _maximumFrames = options.maximumFrames,
        _maximumFrameBytes = options.maximumFrameBytes, _time = 0, _pending = false, _failPhase = "owners",
        _failed = false,
        _closed = false, _busy = false,
    }, PacketReceiver)
    if fragments then
        owner._fragments = { envelope = fragments.envelope, typeId = fragments.typeId,
            registry = fragments.registry, output = fragments.output, reader = fragments.reader,
            writer = fragments.writer, timeout = fragments.timeout, progressType = fragments.progressType, description = {
                block = 0, parentType = 0, mode = "reliable", id = 0, totalBytes = 1, fragmentBytes = 1,
                fragmentCount = 1, now = 0, deadline = 1,
            } }
        if fragments.progressType then owner._fragmentProgress = 0 end
    end
    local admitted = Budget.reserve(budget, {
        items = 1 + count * 5 + options.maximumFrames + (fragments and 19 or 0)
            + (fragments and fragments.progressType and 2 or 0),
        bytes = Limits.bootstrap():get("bootstrapDatagramBytes"),
    })
    assert(admitted.ok, "packet_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized = pcall(PacketReceiver._initialize, owner, options.bindings, count, parent)
    if not initialized then
        if not pcall(PacketReceiver.dispose, owner) then error(owner, 0) end
        error("packet_initialization_failed", 2)
    end
    return owner
end

--- Commits an exclusive authenticated fragment-progress control after validating its complete range.
--- @param reader SyncByteReader Packet body positioned after the reserved control type.
--- @return boolean accepted Whether the packet and progress observation were committed.
--- @return string? reason Stable malformed, inconsistent or admission refusal.
function PacketReceiver:_parseFragmentProgress(reader)
    local version, last = reader:readUnsigned(1), reader:readUnsigned(6)
    if not reader:ok() then return false, reader:getError() end
    local finished = reader:finish()
    if not finished.ok then return false, finished.error end
    local registry = self._fragments.registry
    if version ~= 1 or last > registry._maximumBlockId then return false, "invalid_fragment_progress" end
    local floor = last + 1
    if floor > registry._floor then
        local expected = floor - registry._floor
        if expected > registry._capacity then return false, "invalid_fragment_progress" end
        local retained = 0
        for index = 1, registry._capacity do
            local record = registry._records[index]
            local block = record.block
            if block ~= nil and block >= registry._floor and block < floor then
                if not record.done and (not record.receiver or not record.receiver._complete) then
                    return false, "invalid_fragment_progress"
                end
                retained = retained + 1
            end
        end
        if retained ~= expected then return false, "invalid_fragment_progress" end
    end
    local committed, reason = self._admission:commit()
    if not committed then return false, reason end
    self._fragmentProgress = math.max(self._fragmentProgress, floor)
    return true
end

--- Reads the highest authenticated fragment retirement floor retained by this receiver.
--- @return integer? floor Monotonic peer floor, or nil on refusal.
--- @return string? reason Closed, busy or disabled-progress status.
function PacketReceiver:getFragmentProgress()
    if self._closed or self._failed then return nil, "packet_receiver_closed" end
    if self._busy or self._pending then return nil, "packet_receiver_in_use" end
    if not self._fragments or self._fragments.progressType == nil then return nil, "fragment_progress_disabled" end
    return self._fragmentProgress
end

--- Copies the validated mapping fields and derives the dedicated diagnostic handle.
--- @param bindings SyncPacketBinding[] Caller declarations.
--- @param count integer Validated declaration count.
--- @param parent SyncLogger Validated diagnostic parent.
--- @return nil
function PacketReceiver:_initialize(bindings, count, parent)
    for index = 1, self._maximumFrames do self._frames[index] = false end
    for index = 1, count do
        local entry = bindings[index]
        self._bindings[entry.typeId] = {
            typeId = entry.typeId, mode = entry.mode, stream = entry.stream,
            codec = entry.codec, receiver = entry.receiver,
        }
    end
    self.logger = LoggerFactory.derive(parent, "PacketReceiver")
end

--- Clears temporary frame references after publication or rollback.
--- @return nil
function PacketReceiver:_clearFrames()
    for index = 1, self._stagedCount do self._frames[index] = false end
    self._stagedCount, self._stagedBytes = 0, 0
end

--- Restores output appends if admission did not successfully commit.
--- @return nil
function PacketReceiver:_rollbackOutput()
    if self._queueTail ~= nil then
        RingBuffer._rollbackAppends(self._output, self._queueTail, self._queueCount,
            self._queueBytes, self._queueAttempts)
        self._queueTail, self._queueCount, self._queueBytes, self._queueAttempts = nil, nil, nil, 0
    end
end

--- Stages one unreliable frame only after bounded output capacity is available.
--- @param payload string Complete immutable encoded message frame.
--- @return boolean staged Whether the output queue can admit the frame.
--- @return string? reason Stable queue-capacity or lifecycle refusal.
function PacketReceiver:_stageOutput(payload)
    local output = self._output
    if output._closing then return false, "packet_output_closed" end
    if self._stagedCount >= output._capacity - output._count
        or #payload > output._maximumBytes - output._bytes - self._stagedBytes then
        return false, "packet_output_full"
    end
    self._stagedCount = self._stagedCount + 1
    self._frames[self._stagedCount] = payload
    self._stagedBytes = self._stagedBytes + #payload
    return true
end

--- Validates one assembled body against its bound codec and exact input length.
--- @param codec SyncCompiledCodec Selected parent codec.
--- @param reader SyncByteReader Reader already reset to the complete body.
--- @return boolean valid Whether the body has the expected canonical encoding.
--- @return string? reason Stable codec or trailing-input refusal.
function PacketReceiver._validateFragmentBody(codec, reader)
    if not codec:skip(reader) then return false, reader:getError() or "packet_body_invalid" end
    local result = reader:finish()
    if not result.ok then return false, result.error end
    return true
end

--- Validates and stages one exclusive fragment frame and its parent claim.
--- @param reader SyncByteReader Authenticated packet body positioned after the outer type.
--- @param now number Current compensated active time.
--- @return boolean accepted Whether the complete packet was committed.
--- @return string? reason Stable parse, validation or admission refusal.
function PacketReceiver:_parseFragment(reader, now)
    local profile, admission = self._fragments, self._admission
    local parsed, parentType = profile.envelope:begin(reader)
    if not parsed then return false, parentType end
    local entry = self._bindings[parentType]
    if not entry or (entry.mode ~= "ordered" and entry.mode ~= "reliable") then
        profile.envelope:abort()
        return false, "packet_invalid_fragment_parent"
    end
    local ok, block, index, count, _, stream, id, total, size, offset, length =
        profile.envelope:finish(entry.mode)
    if not ok then return false, block end
    if stream ~= entry.stream then return false, "packet_wrong_stream" end
    local finished = reader:finish()
    if not finished.ok then return false, finished.error end
    if now + profile.timeout > Limits.bootstrap():get("clockSeconds") then
        return false, "invalid_fragment_deadline"
    end
    local claimed, status = admission:stageFragmentParent(entry.receiver, id, block, total)
    if not claimed then return false, status end
    local description = profile.description
    description.block, description.parentType, description.mode, description.stream, description.id =
        block, parentType, entry.mode, stream, id
    description.totalBytes, description.fragmentBytes, description.fragmentCount, description.now, description.deadline =
        total, size, count, now, now + profile.timeout
    if status == "duplicate" then
        local owner, slot = entry.receiver, id % entry.receiver._capacity + 1
        if (entry.mode == "ordered" and (id < owner._next or owner._payloads[slot]))
            or (entry.mode == "reliable" and owner._fragmentIds[slot] ~= id) then
            local inspected, existing = profile.registry:inspect(description)
            if inspected ~= "existing" and inspected ~= "completed" and inspected ~= "missing"
                and inspected ~= "fragment_parent_pending_retirement" then return false, inspected end
            if existing and existing._parts[index + 1]
                and existing._parts[index + 1] ~= reader._input:sub(offset, offset + length - 1) then
                return false, "conflicting_fragment"
            end
            return admission:commit()
        end
    end
    local fragment, opened = profile.registry:open(description)
    if not fragment then return false, opened end
    if opened == "new" then self._newFragmentBlock = block end
    if (opened == "new") ~= (status == "new") then return false, "packet_fragment_claim_invariant" end
    local staged, reason = admission:stage(fragment, index, reader._input:sub(offset, offset + length - 1))
    if not staged then return false, reason end
    if not fragment._complete and fragment._admitted + fragment._pendingCount == fragment._count then
        local prepared
        prepared, reason = admission:prepareFragment(fragment, profile.output)
        if not prepared then return false, reason end
        local reset
        reset, reason = profile.reader:reset((fragment:peekCompletion()))
        if not reset then return false, reason end
        local called, valid
        called, valid, reason = pcall(PacketReceiver._validateFragmentBody, entry.codec, profile.reader)
        local cleared, clearReason = profile.reader:reset("")
        if not cleared then return false, clearReason end
        if not called then error(valid, 0) end
        if not valid then return false, reason end
        reset, reason = profile.writer:reset()
        if not reset then return false, reason end
        local written
        written, reason = self._header:write(profile.writer, entry.mode, parentType, stream, id)
        if not written then return false, reason end
        local prefix
        prefix, reason = profile.writer:finish()
        if not prefix then return false, reason end
        prepared, reason = fragment:prefixCompletion(prefix)
        if not prepared then return false, reason end
    end
    return admission:commit()
end

--- Parses and stages every complete frame in an already authenticated packet body.
--- @param reader SyncByteReader Exclusively borrowed bounded body reader.
--- @param now number Current compensated active time.
--- @return boolean accepted Whether all frames and the packet acknowledgement were admitted.
--- @return string? reason Stable malformed, profile or admission refusal.
function PacketReceiver:_parse(reader, now)
    local count = 0
    while reader:getPosition() <= reader._limit do
        count = count + 1
        if count > self._maximumFrames then return false, "packet_frame_limit" end
        local start = reader:getPosition()
        local accepted, typeId = self._header:readType(reader)
        if not accepted then return false, typeId end
        if self._fragments and typeId == self._fragments.typeId then
            if count ~= 1 then return false, "packet_fragment_mixed" end
            return self:_parseFragment(reader, now)
        end
        if self._fragments and typeId == self._fragments.progressType then
            if count ~= 1 then return false, "packet_fragment_mixed" end
            return self:_parseFragmentProgress(reader)
        end
        local entry = self._bindings[typeId]
        if not entry then return false, "packet_unknown_type" end
        local deliveryOk, stream, id = self._header:readDelivery(reader, entry.mode)
        if not deliveryOk then return false, stream end
        if stream ~= entry.stream then return false, "packet_wrong_stream" end
        if not entry.codec:skip(reader) then return false, reader:getError() or "packet_body_invalid" end
        local length = reader:getPosition() - start
        if length > self._maximumFrameBytes then return false, "packet_frame_too_large" end
        local status
        if entry.mode == "sequenced" then
            local staged
            staged, status = self._admission:stage(entry.receiver, id, nil)
            if not staged then return false, status end
        end
        if entry.mode ~= "sequenced" or status ~= "stale" then
            local payload = reader._input:sub(start, start + length - 1)
            local staged
            if entry.mode == "unreliable" or entry.mode == "sequenced" then
                staged, status = self:_stageOutput(payload)
            else
                staged, status = self._admission:stage(entry.receiver, id, payload)
            end
            if not staged then return false, status end
        end
    end
    local finished = reader:finish()
    if not finished.ok then return false, finished.error end
    local output = self._output
    self._queueTail, self._queueCount, self._queueBytes = RingBuffer._appendCheckpoint(output)
    for index = 1, self._stagedCount do
        self._queueAttempts = index
        local payload = self._frames[index]
        local result = RingBuffer.push(output, payload, #payload)
        if not result.ok then return false, result.error end
    end
    return self._admission:commit()
end

--- Validates and admits one authenticated packet body of mapped unfragmented frames.
--- The caller must independently verify protection, routing, packet kind and peer authorization.
--- @param reader SyncByteReader Exclusively borrowed body slice; its entire input remains caller-accounted.
--- @param sequence any Packet sequence already validated against the selected packet profile.
--- @param now number? Compensated active time; defaults to the previous observation.
--- @return boolean accepted Whether the packet was admitted or already accepted.
--- @return string status new, duplicate, or a stable refusal.
--- @return string? original Original refusal when rollback must be retried.
function PacketReceiver:receive(reader, sequence, now)
    if self._closed or self._failed then return false, "packet_receiver_closed" end
    if self._busy or self._pending then return false, "packet_receiver_in_use" end
    assert(Class.isInstance(reader, Reader), "invalid_packet_reader")
    if self._fragments then
        if reader == self._fragments.reader then return false, "packet_fragment_reader_in_use" end
        if now == nil then now = self._time end
        if not FragmentReceiver._clock(now) or now < self._time then return false, "invalid_fragment_time" end
        self._time = now
    else
        now = 0
    end
    if not reader:ok() then return false, reader:getError() end
    if self._header._closed then return false, "packet_header_closed" end
    if reader:getBitOffset() ~= 0 then reader:reject(); return false, reader:getError() end
    if reader._limit - reader:getPosition() + 1 > Limits.bootstrap():get("bootstrapDatagramBytes") then
        reader:reject()
        return false, "packet_too_large"
    end
    local accepted, status = self._admission:begin(sequence)
    if not accepted or status == "duplicate" then return accepted, status end
    self._pending, self._busy = true, true
    local called, success, reason = pcall(PacketReceiver._parse, self, reader, now)
    self._busy = false
    if called and success then
        self._pending = false
        self._newFragmentBlock = nil
        self._queueTail, self._queueCount, self._queueBytes, self._queueAttempts = nil, nil, nil, 0
        self:_clearFrames()
        return true, "new"
    end
    if not called then self._failed, reason = true, "packet_internal_error"
    elseif self._admission._failed or (self._fragments and self._fragments.registry._failed) then
        self._failed = true
    end
    if reader:ok() then reader:reject() end
    self:_rollbackOutput()
    self:_clearFrames()
    local aborted = self:_abortPending()
    if not aborted then return false, "packet_rollback_failed", reason end
    self._pending = false
    return false, reason
end

--- Rolls back admission before retiring any identity opened by this packet.
--- @return boolean aborted Whether all uncommitted packet state was retired.
function PacketReceiver:_abortPending()
    if self._admission._sequence ~= nil then
        local aborted = self._admission:abort()
        if not aborted then return false end
    end
    if self._newFragmentBlock ~= nil then
        if not self._admission._failed then
            local discarded = self._fragments.registry:discardEmpty(self._newFragmentBlock)
            if not discarded then return false end
        end
        self._newFragmentBlock = nil
    end
    return true
end

--- Retries rollback after a receive returned packet_rollback_failed.
--- @return boolean aborted Whether the pending packet was fully rolled back.
--- @return string? reason Missing pending packet, busy, closed or retryable rollback failure.
function PacketReceiver:abort()
    if self._closed then return false, "packet_receiver_closed" end
    if self._busy then return false, "packet_receiver_in_use" end
    if not self._pending then return false, "packet_not_pending" end
    local aborted = self:_abortPending()
    if not aborted then return false, "packet_rollback_failed" end
    self._pending = false
    return true
end

--- Attaches one queued completed fragment to its identity-checked receive owner.
--- The queue entry remains retained if the owner refuses the attachment.
--- @return boolean dispatched Whether the queue was empty or one completion was attached.
--- @return string status empty, dispatched, or a stable refusal.
function PacketReceiver:dispatchFragment()
    if self._closed or self._failed then return false, "packet_receiver_closed" end
    if self._busy or self._pending then return false, "packet_receiver_in_use" end
    self._busy = true
    local called, dispatched, status = pcall(PacketReceiver._dispatchFragment, self)
    self._busy = false
    if not called then self._failed = true; return false, "packet_fragment_dispatch_failed" end
    return dispatched, status
end

--- Resolves and attaches one completion while the receiver is exclusively busy.
--- @return boolean dispatched Whether the queue was empty or one completion was attached.
--- @return string status empty, dispatched, or a stable refusal.
function PacketReceiver:_dispatchFragment()
    local profile = self._fragments
    if not profile then return false, "packet_fragmentation_disabled" end
    local fragment, _, reason = profile.output:peek()
    if fragment == nil then
        if reason then return false, reason end
        return true, "empty"
    end
    local block, parentType, mode, stream, id
    block, parentType, mode, stream, id, reason = profile.registry:getIdentity(fragment)
    if block == nil then
        if reason == "invalid_fragment_receiver" or reason == "fragment_receiver_not_found" then self._failed = true end
        return false, reason
    end
    local entry = self._bindings[parentType]
    if not entry or entry.mode ~= mode or entry.stream ~= stream then
        self._failed = true
        return false, "packet_fragment_identity_invariant"
    end
    local accepted
    accepted, reason = entry.receiver:fulfillFragment(id, block, fragment)
    if not accepted then return false, reason end
    local popped = profile.output:pop()
    if popped ~= fragment then
        self._failed = true
        return false, "packet_fragment_queue_invariant"
    end
    return true, "dispatched"
end

--- Fences admission and incrementally releases undelivered receive obligations.
--- Pending packet rollback must finish before this terminal operation.
--- @param maximumWork any Maximum cleanup transitions, from 1 through 32.
--- @return boolean progressed Whether the cleanup step succeeded.
--- @return string status pending, done, or a retryable cleanup refusal.
--- @return integer? work Number of completed cleanup transitions.
function PacketReceiver:fail(maximumWork)
    if self._closed then return false, "packet_receiver_closed" end
    if self._busy or self._pending then return false, "packet_receiver_in_use" end
    if not MessageHeader._inRange(maximumWork, 1, 32) then return false, "invalid_packet_receiver_work" end
    self._failed, self._busy = true, true
    local called, progressed, status, work = pcall(PacketReceiver._fail, self, maximumWork)
    self._busy = false
    if not called then return false, "packet_receiver_cleanup_failed" end
    return progressed, status, work
end

--- Releases receive owners, queued references, registry blocks and unreliable output in order.
--- @param maximumWork integer Maximum cleanup transitions.
--- @return boolean progressed Whether the cleanup step succeeded.
--- @return string status pending, done, or a retryable cleanup refusal.
--- @return integer? work Number of completed transitions.
function PacketReceiver:_fail(maximumWork)
    local work = 0
    while work < maximumWork do
        if self._failPhase == "owners" then
            local key, entry = next(self._bindings, self._failKey)
            if key == nil then
                self._failPhase = "completion"
            else
                if entry.mode == "reliable" or entry.mode == "ordered" then
                    local released, reason = entry.receiver:fail()
                    if not released then return false, reason, work end
                end
                self._failKey, work = key, work + 1
            end
        elseif self._failPhase == "completion" then
            local queue = self._fragments and self._fragments.output
            if queue and queue._count > 0 then
                local _, _, reason = queue:pop()
                if reason then return false, reason, work end
                work = work + 1
            else
                self._failPhase = "registry"
            end
        elseif self._failPhase == "registry" then
            local registry = self._fragments and self._fragments.registry
            if registry then
                local before = registry._count
                local released, status = registry:fail(maximumWork - work)
                if not released then return false, status, work end
                work = work + math.max(1, before - registry._count)
                if status == "done" then self._failPhase = "output" end
            else
                self._failPhase = "output"
            end
        elseif self._failPhase == "output" then
            if self._output._count > 0 then
                local _, _, reason = self._output:pop()
                if reason then return false, reason, work end
                work = work + 1
            else
                self._failPhase = "done"
            end
        else
            return true, "done", work
        end
    end
    return true, self._failPhase == "done" and "done" or "pending", work
end

--- Fences the receiver after pending rollback is resolved.
--- @return nil
function PacketReceiver:dispose()
    if self._busy or self._pending then error("packet_receiver_in_use", 2) end
    if not self._reservation then return end
    self._closed, self._busy = true, true
    local retired = pcall(PacketReceiver._retire, self)
    self._busy = false
    if not retired then error("packet_disposal_failed", 2) end
end

--- Releases copied mappings, diagnostics and scratch accounting without closing borrowed owners.
--- @return nil
function PacketReceiver:_retire()
    self._header, self._admission, self._output, self._bindings, self._frames, self._fragments =
        nil, nil, nil, nil, nil, nil
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "packet_reservation_release_failed")
        self._reservation = nil
    end
end

return PacketReceiver

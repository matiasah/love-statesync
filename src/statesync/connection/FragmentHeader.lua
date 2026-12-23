--- Encodes profiled block, fragment-index and fragment-count fields without interpreting payloads.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")

--- @class SyncFragmentHeaderOptions
--- @field budget SyncBudget Borrowed items accounting scope.
--- @field blockBits integer Block-ID width, 8 through 48 bits.
--- @field blockMaximum integer Highest accepted block ID.
--- @field indexBits integer Fragment-index width, 1 through 32 bits.
--- @field indexMaximum integer Highest accepted fragment index.
--- @field countBits integer Fragment-count width, 1 through 32 bits.
--- @field countMaximum integer Highest accepted fragment count.
--- @field logger SyncLogger? Borrowed diagnostic parent; defaults to the budget logger.

--- @class SyncFragmentHeader
--- @field protected logger SyncLogger? Owned diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Owned fixed metadata admission.
--- @field private _blockBits integer Block-ID width.
--- @field private _blockMaximum integer Greatest permitted block ID.
--- @field private _indexBits integer Fragment-index width.
--- @field private _indexMaximum integer Greatest permitted fragment index.
--- @field private _countBits integer Fragment-count width.
--- @field private _countMaximum integer Greatest permitted fragment count.
--- @field private _closed boolean Whether codec use is fenced.
--- @field private _retiring boolean Whether resource retirement is active.
--- @diagnostic disable-next-line: assign-type-mismatch
local FragmentHeader = Class.define("SyncFragmentHeader")

--- Checks a finite whole number within inclusive limits.
--- @param value any Candidate number.
--- @param minimum integer Inclusive lower bound.
--- @param maximum integer Inclusive upper bound.
--- @return boolean valid Whether the value is an exact bounded integer.
function FragmentHeader._inRange(value, minimum, maximum)
    return type(value) == "number" and value >= minimum and value <= maximum and value % 1 == 0
end

--- Validates one explicit profile width and its independent semantic maximum.
--- @param width any Candidate field bit width.
--- @param maximum any Candidate greatest semantic value.
--- @param minimumWidth integer Inclusive minimum bit width.
--- @param maximumWidth integer Inclusive maximum bit width.
--- @return boolean valid Whether both values form a representable bounded field.
function FragmentHeader._field(width, maximum, minimumWidth, maximumWidth)
    return FragmentHeader._inRange(width, minimumWidth, maximumWidth)
        and FragmentHeader._inRange(maximum, 0, 2 ^ width - 1)
end

--- Creates a codec for one explicit, already selected fragment profile.
--- Constructor cleanup failure throws the fenced owner for explicit retry.
--- @param options SyncFragmentHeaderOptions Caller-selected widths, maxima and borrowed budget.
--- @return SyncFragmentHeader header Open profile-local codec.
function FragmentHeader:new(options)
    assert(self == FragmentHeader, "invalid_fragment_header_class")
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_fragment_header_options")
    for key in next, options do
        assert(key == "budget" or key == "logger" or key == "blockBits" or key == "blockMaximum"
            or key == "indexBits" or key == "indexMaximum" or key == "countBits" or key == "countMaximum",
            "invalid_fragment_header_option")
    end
    local budget = options.budget
    assert(Class.isInstance(budget, Budget) and not budget._disposed, "invalid_fragment_header_budget")
    assert(budget:getLimits():has("items"), "fragment_header_budget_requires_items")
    assert(FragmentHeader._field(options.blockBits, options.blockMaximum, 8, 48), "invalid_fragment_block_profile")
    assert(FragmentHeader._field(options.indexBits, options.indexMaximum, 1, 32), "invalid_fragment_index_profile")
    assert(FragmentHeader._field(options.countBits, options.countMaximum, 1, 32)
        and options.countMaximum >= 1, "invalid_fragment_count_profile")
    local parent = options.logger
    if parent == nil then parent = budget.logger end
    Logger.validate(parent)
    local owner = setmetatable({
        _blockBits = options.blockBits, _blockMaximum = options.blockMaximum,
        _indexBits = options.indexBits, _indexMaximum = options.indexMaximum,
        _countBits = options.countBits, _countMaximum = options.countMaximum,
        _closed = false, _retiring = false,
    }, FragmentHeader)
    local admitted = Budget.reserve(budget, { items = 1 })
    assert(admitted.ok, "fragment_header_capacity_unavailable")
    owner._reservation = admitted.value
    local initialized, logger = pcall(LoggerFactory.derive, parent, "FragmentHeader")
    if not initialized then
        if not pcall(FragmentHeader.dispose, owner) then error(owner, 0) end
        error("fragment_header_initialization_failed", 2)
    end
    owner.logger = logger
    return owner
end

--- Writes a complete byte-aligned fragment identity after semantic and capacity preflight.
--- @param writer SyncByteWriter Borrowed byte-aligned writer.
--- @param block any Non-reused block ID within the selected maximum.
--- @param index any Zero-based fragment index.
--- @param count any Positive fragment count, greater than the index.
--- @return boolean written Whether the complete identity was appended.
--- @return string? reason Sticky writer refusal or fragment_header_closed.
function FragmentHeader:write(writer, block, index, count)
    if self._closed then return false, "fragment_header_closed" end
    assert(Class.isInstance(writer, Writer), "invalid_fragment_header_writer")
    if not writer:ok() then return false, writer:getError() end
    if writer:getBitOffset() ~= 0 or not FragmentHeader._inRange(block, 0, self._blockMaximum)
        or not FragmentHeader._inRange(index, 0, self._indexMaximum)
        or not FragmentHeader._inRange(count, 1, self._countMaximum) or index >= count then
        return writer:reject()
    end
    local bits = self._blockBits + self._indexBits + self._countBits
    local extent = math.ceil(bits / 8) * 8
    if not writer:checkBitCapacity(extent) then return false, writer:getError() end
    writer:writeBits(block, self._blockBits)
    writer:writeBits(index, self._indexBits)
    writer:writeBits(count, self._countBits)
    writer:writeBits(0, extent - bits)
    return true
end

--- Parses one complete canonical fragment identity without consuming a failed prefix.
--- @param reader SyncByteReader Borrowed byte-aligned reader.
--- @return boolean accepted Whether the complete identity was parsed.
--- @return integer|string block Block ID or sticky failure reason.
--- @return integer? index Zero-based fragment index.
--- @return integer? count Positive fragment count.
function FragmentHeader:read(reader)
    if self._closed then return false, "fragment_header_closed" end
    assert(Class.isInstance(reader, Reader), "invalid_fragment_header_reader")
    if not reader:ok() then return false, reader:getError() end
    local position, savedBits, remaining = reader:_saveCursor()
    if reader:getBitOffset() ~= 0 then reader:reject() end
    local bits = self._blockBits + self._indexBits + self._countBits
    local extent = math.ceil(bits / 8) * 8
    local block = reader:readBits(self._blockBits)
    local index = reader:readBits(self._indexBits)
    local count = reader:readBits(self._countBits)
    local padding = reader:readBits(extent - bits)
    if reader:ok() and (block > self._blockMaximum or index > self._indexMaximum
        or count < 1 or count > self._countMaximum or index >= count or padding ~= 0) then reader:reject() end
    if not reader:ok() then
        reader:_restoreFailedCursor(position, savedBits, remaining)
        return false, reader:getError()
    end
    return true, block, index, count
end

--- Fences the codec and retires its owned diagnostic and accounting handles.
--- @return nil
function FragmentHeader:dispose()
    if self._retiring then error("fragment_header_in_use", 2) end
    if not self._reservation then return end
    self._closed, self._retiring = true, true
    local retired = pcall(FragmentHeader._retire, self)
    self._retiring = false
    if not retired then error("fragment_header_disposal_failed", 2) end
end

--- Releases owned diagnostic and accounting capabilities without closing borrowed parents.
--- @return nil
function FragmentHeader:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    if self._reservation then
        assert(self._reservation:release().ok, "fragment_header_reservation_release_failed")
        self._reservation = nil
    end
end

return FragmentHeader

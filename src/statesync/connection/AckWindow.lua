--- Tracks only packet sequences already admitted for acknowledgement within a bounded horizon.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Logger = require("statesync.core.Logger")
local LoggerFactory = require("statesync.core.LoggerFactory")

--- @class SyncAckWindow
--- @field protected logger SyncLogger? Dedicated diagnostic handle until cleanup.
--- @field private _reservation SyncReservation? Owned window admission.
--- @field private _width integer Number of acknowledgement bitmap bits.
--- @field private _maximum integer Greatest packet sequence permitted by the caller's profile.
--- @field private _slots integer[]? Circular sequence-identity slots until cleanup.
--- @field private _highest integer? Highest admitted packet sequence.
--- @field private _disposed boolean Whether admission has been fenced.
--- @field private _retiring boolean Whether cleanup is in progress.
--- @diagnostic disable-next-line: assign-type-mismatch
local AckWindow = Class.define("SyncAckWindow")

--- Reserves an independent receive window without admitting any packets.
--- @param options table Budget, bitmap width (8-128), maximum sequence, and optional logger.
--- @return SyncAckWindow window Empty acknowledgement window.
function AckWindow:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil, "invalid_ack_window_options")
    for key in next, options do
        assert(key == "budget" or key == "width" or key == "maximum" or key == "logger",
            "invalid_ack_window_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_ack_window_budget")
    local width, maximum = options.width, options.maximum
    assert(type(width) == "number" and width >= 8 and width <= Limits.bootstrap():get("ackBitmapBits")
        and width % 1 == 0, "invalid_ack_window_width")
    assert(type(maximum) == "number" and maximum >= 0 and maximum <= Limits.bootstrap():get("sequenceValue")
        and maximum % 1 == 0, "invalid_ack_window_maximum")
    local parent = options.logger
    if parent == nil then parent = options.budget.logger end
    Logger.validate(parent)
    local window = setmetatable({
        _width = width, _maximum = maximum, _slots = {}, _disposed = false, _retiring = false,
    }, self)
    assert(Class.isInstance(window, AckWindow), "invalid_ack_window_class")
    local admission = options.budget:reserve({ items = width + 2 })
    assert(admission.ok, "ack_window_capacity_unavailable")
    window._reservation = admission.value
    local initialized = pcall(AckWindow._initialize, window, parent)
    if not initialized then
        local retired = pcall(AckWindow.dispose, window)
        if not retired then error(window, 0) end
        error("ack_window_initialization_failed", 2)
    end
    return window
end

--- Preallocates identity slots before deriving the window's diagnostic handle.
--- @param parent SyncLogger? Borrowed parent logger.
--- @return nil
function AckWindow:_initialize(parent)
    for index = 1, self._width + 1 do self._slots[index] = -1 end
    self.logger = LoggerFactory.derive(parent, "AckWindow")
end

--- Classifies a packet without admitting it or changing the acknowledgement bitmap.
--- @param sequence any Non-wrapping packet sequence in the configured range.
--- @return boolean accepted Whether the sequence is within the current window.
--- @return string status new, duplicate, or a stable refusal reason.
function AckWindow:classify(sequence)
    if self._disposed then return false, "ack_window_closed" end
    if type(sequence) ~= "number" or sequence < 0 or sequence > self._maximum or sequence % 1 ~= 0 then
        return false, "invalid_packet_sequence"
    end
    local highest = self._highest
    if highest and sequence < highest - self._width then return false, "packet_out_of_window" end
    local index = sequence % (self._width + 1) + 1
    if self._slots[index] == sequence then return true, "duplicate" end
    return true, "new"
end

--- Records a packet only after its complete reliable contents have been admitted by the caller.
--- @param sequence any Non-wrapping packet sequence in the configured range.
--- @return boolean accepted Whether the packet is represented by the current window.
--- @return string status new, duplicate, or a stable refusal reason.
function AckWindow:record(sequence)
    local accepted, status = self:classify(sequence)
    if not accepted or status == "duplicate" then return accepted, status end
    local index = sequence % (self._width + 1) + 1
    self._slots[index] = sequence
    if not self._highest or sequence > self._highest then self._highest = sequence end
    return true, "new"
end

--- Reads the acknowledgement-valid flag and highest admitted packet without mutating state.
--- @return boolean? valid Whether an acknowledgement exists, or nil after retirement.
--- @return integer|string value Highest sequence, zero if empty, or closed reason.
function AckWindow:getAck()
    if self._disposed then return nil, "ack_window_closed" end
    if self._highest == nil then return false, 0 end
    return true, self._highest
end

--- Reads the fixed acknowledgement bitmap width without advancing state.
--- @return integer? width Bitmap bits, absent after retirement begins.
--- @return string? reason ack_window_closed after retirement begins.
function AckWindow:getWidth()
    if self._disposed then return nil, "ack_window_closed" end
    return self._width
end

--- Reads up to eight bitmap bits in least-significant-bit-first order.
--- @param index any Zero-based bitmap byte index within the configured width.
--- @return integer? value Bitmap byte with unused high bits zero, absent on failure.
--- @return string? reason Stable invalid-index or closed reason.
function AckWindow:getByte(index)
    if self._disposed then return nil, "ack_window_closed" end
    if type(index) ~= "number" or index < 0 or index % 1 ~= 0 or index * 8 >= self._width then
        return nil, "invalid_ack_byte_index"
    end
    local highest, value = self._highest, 0
    if highest == nil then return value end
    for bit = 0, 7 do
        local offset = index * 8 + bit
        local sequence = highest - 1 - offset
        if offset < self._width and sequence >= 0
            and self._slots[sequence % (self._width + 1) + 1] == sequence then
            value = value + 2 ^ bit
        end
    end
    return value
end

--- Fences the window and releases its logger and reservation, retaining failed cleanup for retry.
--- @return nil
function AckWindow:dispose()
    if self._retiring then error("ack_window_in_use", 2) end
    if not self._reservation then return end
    self._disposed, self._retiring = true, true
    local ok = pcall(AckWindow._retire, self)
    self._retiring = false
    if not ok then error("ack_window_disposal_failed", 2) end
end

--- Retires the diagnostic and accounting capabilities in retryable order.
--- @return nil
function AckWindow:_retire()
    if self.logger then self.logger:dispose(); self.logger = nil end
    self._slots = nil
    if self._reservation then
        assert(self._reservation:release().ok, "ack_window_reservation_release_failed")
        self._reservation = nil
    end
end

return AckWindow

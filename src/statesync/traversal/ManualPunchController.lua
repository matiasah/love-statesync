--- Provides bounded opt-in manual UDP hole-punch probe coordination.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local Address = require("statesync.transport.Address")
local RoutingEnvelope = require("statesync.connection.RoutingEnvelope")
local ByteWriter = require("statesync.codec.ByteWriter")

--- @class SyncManualPunchControllerOptions
--- @field budget SyncBudget Borrowed accounting scope.
--- @field transport SyncTransport Bound UDP or memory transport.
--- @field maximumTargets integer? Maximum pending targets.

--- @class SyncManualPunchController
--- @field private _reservation SyncReservation? Owned target accounting.
--- @field private _transport SyncTransport Borrowed transport.
--- @field private _targets table<integer, SyncAddress> Pending target addresses.
--- @field private _maximum integer Maximum targets.
--- @field private _closed boolean Whether probing is fenced.
--- @field private _budget SyncBudget Borrowed accounting scope.
--- @field private _model string Provider capability model.
--- @diagnostic disable-next-line: assign-type-mismatch
local ManualPunchController = Class.define("SyncManualPunchController")

--- Constructs a bounded manual-punch coordinator.
--- @param options SyncManualPunchControllerOptions Transport and capacity.
--- @return SyncManualPunchController controller Open controller.
function ManualPunchController:new(options)
    assert(type(options) == "table" and getmetatable(options) == nil,
        "invalid_manual_punch_options")
    for key in next, options do
        assert(key == "budget" or key == "transport" or key == "maximumTargets",
            "invalid_manual_punch_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_manual_punch_budget")
    assert(type(options.transport) == "table", "invalid_manual_punch_transport")
    local maximum = options.maximumTargets or 16
    assert(maximum >= 1 and maximum <= 64 and maximum % 1 == 0,
        "invalid_manual_punch_capacity")
    local owner = setmetatable({
        _transport = options.transport,
        _budget = options.budget,
        _targets = {},
        _maximum = maximum,
        _closed = false,
        _model = "deterministic-local",
    }, ManualPunchController)
    local admitted = Budget.reserve(options.budget, { items = maximum })
    assert(admitted.ok, "manual_punch_capacity_unavailable")
    owner._reservation = admitted.value
    return owner
end

--- Opens one inert 2D probe target.
--- @param host string Numeric or in-memory host.
--- @param port integer Nonzero target port.
--- @return SyncResult result Admission result.
function ManualPunchController:openFor(host, port)
    if self._closed then return Result.failure("manual_punch_closed") end
    local called, address = pcall(Address.new, Address, host, port)
    if not called or port == 0 then return Result.failure("invalid_manual_punch_target") end
    if #self._targets >= self._maximum then return Result.failure("manual_punch_capacity") end
    self._targets[#self._targets + 1] = address
    return Result.success(address)
end

--- Cancels one pending target.
--- @param address SyncAddress Target address.
--- @return SyncResult result Cancellation result.
function ManualPunchController:cancel(address)
    if self._closed then return Result.failure("manual_punch_closed") end
    for index = 1, #self._targets do
        if self._targets[index] == address then
            table.remove(self._targets, index)
            return Result.success(true)
        end

        --- Reports the selected provider capability model.
        --- @param model string? Explicit provider model.
        --- @return string|nil model Selected model or nil on refusal.
        --- @return string? reason Stable refusal.
        function ManualPunchController:setProviderModel(model)
            if self._closed then return nil, "manual_punch_closed" end
            if model ~= "deterministic-local" and model ~= "qualified-real-provider" then
                return nil, "unsupported_manual_punch_provider"
            end
            self._model = model
            return model
        end

        --- Returns the selected provider capability model.
        --- @return string model Provider model.
        function ManualPunchController:getProviderModel()
            return self._model
        end
    end
    return Result.failure("manual_punch_target_not_found")
end

--- Sends one bounded inert probe to each pending target.
--- @param maximumTargets integer Maximum targets per update.
--- @return integer sent Number of locally accepted probes.
--- @return string? reason Stable failure reason.
function ManualPunchController:update(maximumTargets)
    if self._closed then return 0, "manual_punch_closed" end
    if type(maximumTargets) ~= "number" or maximumTargets < 1
        or maximumTargets > 64 or maximumTargets % 1 ~= 0 then
        return 0, "invalid_manual_punch_work"
    end
    local sent = 0
    local limit = math.min(maximumTargets, #self._targets)
    for index = 1, limit do
        local target = self._targets[1]
        local writer = ByteWriter:new({ budget = self._budget,
            capacity = 1 })
        local written = RoutingEnvelope.writeProbe(writer)
        if written then
            local datagram = writer:finish()
            if datagram then
                local result = self._transport:send(datagram, target)
                if result.ok then sent = sent + 1 end
            end
        end
        writer:dispose()
    end
    return sent
end

--- Fences and releases pending targets/accounting.
--- @return boolean disposed Whether cleanup succeeded.
--- @return string? reason Cleanup reason.
function ManualPunchController:dispose()
    if self._closed then
        if self._reservation then return false, "manual_punch_in_use" end
        return true
    end
    self._closed = true
    self._targets = {}
    if self._reservation then
        local released = self._reservation:release()
        if not released.ok then return false, "manual_punch_disposal_failed" end
        self._reservation = nil
    end
    return true
end

return ManualPunchController

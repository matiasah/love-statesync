--- Owns bounded schema negotiation and explicit cache state.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Result = require("statesync.core.Result")
local Schema = require("statesync.schema.Schema")

--- @class SyncNegotiationOptions
--- @field budget SyncBudget Borrowed accounting scope.
--- @field schema SyncSchema Server or client schema.

--- @class SyncNegotiation
--- @field private _reservation SyncReservation? Owned negotiation accounting.
--- @field private _schema SyncSchema Frozen schema or cache declaration.
--- @field private _hash string? Bound schema hash.
--- @field private _closed boolean Whether negotiation is fenced.
--- @field private _disposing boolean Whether disposal is already active.
--- @diagnostic disable-next-line: assign-type-mismatch
local Negotiation = Class.define("SyncNegotiation")

--- Constructs bounded negotiation state.
--- @param _self SyncNegotiation Unused receiver.
--- @param options SyncNegotiationOptions Schema and budget.
--- @return SyncNegotiation negotiation Open negotiation owner.
function Negotiation.new(_self, options)
    assert(type(options) == "table" and getmetatable(options) == nil,
        "invalid_negotiation_options")
    for key in next, options do
        assert(key == "budget" or key == "schema", "invalid_negotiation_option")
    end
    assert(Class.isInstance(options.budget, Budget), "invalid_negotiation_budget")
    assert(Class.isInstance(options.schema, Schema), "invalid_negotiation_schema")
    local owner = setmetatable({
        _schema = options.schema,
        _closed = false,
        _disposing = false,
    }, Negotiation)
    local admitted = Budget.reserve(options.budget, { items = 1 })
    assert(admitted.ok, "negotiation_capacity_unavailable")
    owner._reservation = admitted.value
    return owner
end

--- Installs a strict manifest hash binding.
--- @param hash string Bounded 32-byte-or-less digest.
--- @return SyncResult result Binding result.
function Negotiation:bindHash(hash)
    if self._closed then return Result.failure("negotiation_closed") end
    if type(hash) ~= "string" or #hash == 0 or #hash > 64 then
        return Result.failure("invalid_schema_hash")
    end
    self._hash = hash
    return Result.success(hash)
end

--- Reads the bound schema or cache hash.
--- @return SyncSchema schema Bound schema.
--- @return string? hash Bound digest.
function Negotiation:getBinding()
    return self._schema, self._hash
end

--- Fences negotiation and releases accounting.
--- @return boolean disposed Whether cleanup succeeded.
--- @return string? reason Cleanup reason.
function Negotiation:dispose()
    if self._disposing then return false, "negotiation_in_use" end
    self._disposing = true
    self._closed = true
    if self._reservation then
        local released = pcall(function() assert(self._reservation:release().ok) end)
        if not released then
            self._disposing = false
            return false, "negotiation_disposal_failed"
        end
        self._reservation = nil
    end
    self._disposing = false
    return true
end

return Negotiation

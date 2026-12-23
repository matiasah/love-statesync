--- Provides immutable success/failure envelopes without implying asynchronous completion.

local Class = require("statesync.core.Class")

--- @class SyncResultState
--- @field ok boolean Whether the operation succeeded or admitted its documented work.
--- @field value any Producer-defined success/failure payload or handle; the envelope does not copy it.
--- @field error string? Stable failure code, absent on success.

--- @class SyncResultMetadata
--- @field __index SyncResultState Private field lookup.
--- @field __newindex fun(self: SyncResult, key: any, value: any) Immutable assignment guard.
--- @field __metatable SyncClass Public class identity, protecting the private metadata.

--- @class SyncResult
--- @field ok boolean Read-only success/admission flag.
--- @field value any Read-only payload reference; payload ownership follows its API.
--- @field error string? Read-only stable failure code.
--- @field private _fieldMeta table Shared class-method lookup for private fields.
local Result = Class.define("SyncResult")
Result._fieldMeta = { __index = Result }

--- Builds a proxy with owner-local backing so payload cycles remain collectible.
--- @param state SyncResultState Private envelope fields.
--- @return SyncResult result Immutable envelope.
function Result._create(state)
    setmetatable(state, Result._fieldMeta)
    return setmetatable({}, {
        __index = state,
        __newindex = Result.__newindex,
        __metatable = Result,
    })
end

--- Creates a successful envelope; the producing API defines admission versus completion.
--- @param value any? Payload or handle; defaults to nil.
--- @return SyncResult result Immutable envelope.
function Result.success(value)
    return Result._create({ ok = true, value = value })
end

--- Creates a failure envelope with an optional producer-defined payload, without serializing exceptions.
--- @param code string Nonempty stable failure code, at most 64 ASCII identifier bytes.
--- @param value any? Producer-defined failure details; defaults to nil and is not copied.
--- @return SyncResult result Immutable failure.
function Result.failure(code, value)
    assert(type(code) == "string" and #code <= 64
        and code:match("^[a-z][a-z0-9_]*$"), "invalid result failure code")
    return Result._create({ ok = false, error = code, value = value })
end

--- Rejects normal assignment to immutable envelopes.
--- @param _self SyncResult Target envelope, ignored.
--- @param _key any Attempted field, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function Result.__newindex(_self, _key, _value)
    error("result is immutable", 2)
end

return Result

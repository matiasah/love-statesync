--- Defines class-owned trace span capabilities without implying recording or propagation.

local Class = require("statesync.core.Class")

--- @class SyncSpan
--- @field private _required string[] Required class-owned inspection and lifecycle methods.
--- @diagnostic disable-next-line: assign-type-mismatch
local Span = Class.define("SyncSpan")
Span._required = { "isRecording", "finish" }

--- Rejects unrelated, abstract or instance-callback span implementations.
--- @param object any Candidate concrete span.
--- @return SyncSpan span Structurally validated span.
function Span.validate(object)
    return Class.assertRole(object, Span, Span._required)
end

--- Rejects construction of the abstract span role.
--- @param _self SyncSpan Abstract receiver, ignored.
--- @param _options table Constructor options, ignored.
--- @return SyncSpan span Never returned.
function Span.new(_self, _options)
    error("abstract_span", 2)
end

--- Requires passive recording-status inspection.
--- @param _self SyncSpan Abstract receiver, ignored.
--- @return boolean recording Never returned by the role.
function Span.isRecording(_self)
    error("abstract_span_recording", 2)
end

--- Requires explicit completion without implying downstream delivery.
--- @param _self SyncSpan Abstract receiver, ignored.
--- @return SyncResult result Never returned by the role.
function Span.finish(_self)
    error("abstract_span_finish", 2)
end

return Span

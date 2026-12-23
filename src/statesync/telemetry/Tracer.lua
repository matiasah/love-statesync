--- Defines class-owned trace factories without selecting a sampler or exporter.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local Utf8 = require("statesync.core.Utf8")

--- @class SyncTracer
--- @field private _required string[] Required class-owned factory and lifecycle methods.
--- @diagnostic disable-next-line: assign-type-mismatch
local Tracer = Class.define("SyncTracer")
Tracer._required = { "startSpan", "getScope", "dispose" }

--- Rejects unrelated, abstract or instance-callback tracer implementations.
--- @param object any Candidate concrete tracer.
--- @return SyncTracer tracer Structurally validated tracer.
function Tracer.validate(object)
    return Class.assertRole(object, Tracer, Tracer._required)
end

--- Validates a bounded static span name without retaining or converting the caller value.
--- @param name any Candidate span name.
--- @return string name Validated original name.
function Tracer.validateName(name)
    assert(type(name) == "string" and #name > 0
        and Utf8.validate(name, Limits.bootstrap():get("metricNameBytes"))
        and not name:find("[%z\1-\31\127]"), "invalid_span_name")
    return name
end

--- Rejects construction of the abstract tracer role.
--- @param _self SyncTracer Abstract receiver, ignored.
--- @param _options table Constructor options, ignored.
--- @return SyncTracer tracer Never returned.
function Tracer.new(_self, _options)
    error("abstract_tracer", 2)
end

--- Requires a locally declared trace span.
--- @param _self SyncTracer Abstract receiver, ignored.
--- @param _name string Static span name, ignored.
--- @param _options table? Optional provider-specific options; defaults to none, ignored.
--- @return SyncSpan span Never returned by the role.
function Tracer.startSpan(_self, _name, _options)
    error("abstract_tracer_start", 2)
end

--- Requires the original instrumentation scope.
--- @param _self SyncTracer Abstract receiver, ignored.
--- @return string scope Never returned by the role.
function Tracer.getScope(_self)
    error("abstract_tracer_scope", 2)
end

--- Requires explicit retirement of the tracer's owned resources.
--- @param _self SyncTracer Abstract receiver, ignored.
--- @return SyncResult result Never returned by the role.
function Tracer.dispose(_self)
    error("abstract_tracer_dispose", 2)
end

return Tracer

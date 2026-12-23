--- Defines bound metric capabilities with explicit recording and disabled outcomes.

local Class = require("statesync.core.Class")

--- @class SyncMetricInstrument
--- @field private _required string[] Required class-owned binding and recording methods.
local Instrument = Class.define("SyncMetricInstrument")
Instrument._required = { "bind", "add", "record", "getKind", "isEnabled" }

--- Rejects unrelated, abstract or instance-callback instrument implementations.
--- @param object any Candidate concrete instrument.
--- @return SyncMetricInstrument instrument Qualified role, not provider/cardinality proof.
function Instrument.validate(object)
    return Class.assertRole(object, Instrument, Instrument._required)
end

--- Rejects direct construction of the abstract capability role.
--- @param _self SyncMetricInstrument Abstract class, ignored.
--- @param _options table Constructor declaration, ignored.
--- @return SyncMetricInstrument instrument Never returned.
function Instrument.new(_self, _options)
    error("abstract_metric_instrument", 2)
end

--- Requires cold attribute binding rather than per-record attribute construction.
--- @param _self SyncMetricInstrument Abstract instrument, ignored.
--- @param _attributes table? Static semantic string labels; defaults to none, ignored.
--- @return SyncMetricInstrument instrument Never returned by the role.
function Instrument.bind(_self, _attributes)
    error("abstract_metric_bind", 2)
end

--- Requires explicit nonnegative finite counter admission without attribute arrays.
--- @param _self SyncMetricInstrument Abstract instrument, ignored.
--- @param _value number Additive finite counter quantity, ignored.
--- @return SyncResult result Never returned by the role.
function Instrument.add(_self, _value)
    error("abstract_metric_add", 2)
end

--- Requires explicit finite gauge/histogram admission without attribute arrays.
--- @param _self SyncMetricInstrument Abstract instrument, ignored.
--- @param _value number Finite observation, ignored.
--- @return SyncResult result Never returned by the role.
function Instrument.record(_self, _value)
    error("abstract_metric_record", 2)
end

--- Requires the static semantic kind without sampling or allocating a descriptor.
--- @param _self SyncMetricInstrument Abstract instrument, ignored.
--- @return "counter"|"gauge"|"histogram" kind Never returned by the role.
function Instrument.getKind(_self)
    error("abstract_metric_kind", 2)
end

--- Requires passive consumer availability, not implicit recording or exporter startup.
--- @param _self SyncMetricInstrument Abstract instrument, ignored.
--- @return boolean enabled Never returned by the role.
function Instrument.isEnabled(_self)
    error("abstract_metric_enabled", 2)
end

return Instrument

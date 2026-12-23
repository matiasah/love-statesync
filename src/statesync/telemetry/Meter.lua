--- Defines the class-owned metric factory role without enabling recording or export.

local Class = require("statesync.core.Class")

--- @class SyncMeter
--- @field private _required string[] Required class-owned factory and lifecycle methods.
local Meter = Class.define("SyncMeter")
Meter._required = { "createCounter", "createGauge", "createHistogram", "getScope", "dispose" }

--- Rejects unrelated, abstract or instance-callback metric factories.
--- @param object any Candidate concrete factory.
--- @return SyncMeter meter Qualified role instance, not proof of provider conformance.
function Meter.validate(object)
    return Class.assertRole(object, Meter, Meter._required)
end

--- Rejects constructing the abstract role.
--- @param _self SyncMeter Abstract class, ignored.
--- @param _options table Constructor declaration, ignored.
--- @return SyncMeter meter Never returned.
function Meter.new(_self, _options)
    error("abstract_meter", 2)
end

--- Requires a cold declared nonnegative additive instrument.
--- @param _self SyncMeter Abstract owner, ignored.
--- @param _name string Static metric name, ignored.
--- @param _options table? Unit/description; defaults to none, ignored.
--- @return SyncMetricInstrument instrument Never returned by the role.
function Meter.createCounter(_self, _name, _options)
    error("abstract_meter_counter", 2)
end

--- Requires a cold declared latest-value instrument.
--- @param _self SyncMeter Abstract owner, ignored.
--- @param _name string Static metric name, ignored.
--- @param _options table? Unit/description; defaults to none, ignored.
--- @return SyncMetricInstrument instrument Never returned by the role.
function Meter.createGauge(_self, _name, _options)
    error("abstract_meter_gauge", 2)
end

--- Requires a cold declared distribution instrument.
--- @param _self SyncMeter Abstract owner, ignored.
--- @param _name string Static metric name, ignored.
--- @param _options table? Unit/description; defaults to none, ignored.
--- @return SyncMetricInstrument instrument Never returned by the role.
function Meter.createHistogram(_self, _name, _options)
    error("abstract_meter_histogram", 2)
end

--- Requires the original instrumentation scope without sampling or exporting.
--- @param _self SyncMeter Abstract owner, ignored.
--- @return string scope Never returned by the role.
function Meter.getScope(_self)
    error("abstract_meter_scope", 2)
end

--- Requires explicit retirement of owned resources, not borrowed producers.
--- @param _self SyncMeter Abstract owner, ignored.
--- @return SyncResult result Never returned by the role.
function Meter.dispose(_self)
    error("abstract_meter_dispose", 2)
end

return Meter

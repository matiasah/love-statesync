--- Defines the dependency-free registered diagnostic site role.

local Class = require("statesync.core.Class")

--- @class SyncLogSite
--- @field private _required string[] Required diagnostic admission operations.
local LogSite = Class.define("SyncLogSite")
LogSite._required = { "isEnabled", "emit" }

--- Validates a concrete site before retaining its diagnostic port.
--- @param object any Candidate class-based site.
--- @return SyncLogSite site Validated role instance.
function LogSite.validate(object)
    return Class.assertRole(object, LogSite, LogSite._required)
end

--- Rejects construction of the abstract role.
--- @param _self SyncLogSite Abstract class receiver, ignored.
--- @param _options table Constructor options, ignored.
--- @return SyncLogSite site Never returned.
function LogSite.new(_self, _options)
    error("abstract_log_site", 2)
end

--- Requires a read-only availability check without advancing work.
--- @param _self SyncLogSite Abstract instance receiver, ignored.
--- @return boolean enabled Never returned by the role.
function LogSite.isEnabled(_self)
    error("abstract_log_site_enabled", 2)
end

--- Requires synchronous admission without formatting or I/O.
--- @param _self SyncLogSite Abstract instance receiver, ignored.
--- @param _values table? Declared values; defaults to none.
--- @return SyncResult result Never returned by the role.
function LogSite.emit(_self, _values)
    error("abstract_log_site_emit", 2)
end

return LogSite

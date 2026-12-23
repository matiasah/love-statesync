--- Defines the dependency-free scoped diagnostic logger role.

local Class = require("statesync.core.Class")

--- @class SyncLogger
--- @field private _required string[] Required scoped diagnostic operations.
local Logger = Class.define("SyncLogger")
Logger._required = { "child", "withContext", "site", "dispose", "getScope" }

--- Validates a concrete logger before a component retains it.
--- @param object any Candidate class-based logger.
--- @return SyncLogger logger Validated role instance.
function Logger.validate(object)
    return Class.assertRole(object, Logger, Logger._required)
end

--- Rejects construction of the abstract role.
--- @param _self SyncLogger Abstract class receiver, ignored.
--- @param _options table Constructor options, ignored.
--- @return SyncLogger logger Never returned.
function Logger.new(_self, _options)
    error("abstract_logger", 2)
end

--- Requires implementations to derive an independently owned scoped handle.
--- @param _self SyncLogger Abstract instance receiver, ignored.
--- @param _component string Fixed component name, ignored by the role.
--- @param _context table? Additional scalar context; defaults to none.
--- @return SyncLogger logger Never returned by the role.
function Logger.child(_self, _component, _context)
    error("abstract_logger_child", 2)
end

--- Requires implementations to derive context without changing their parent.
--- @param _self SyncLogger Abstract instance receiver, ignored.
--- @param _context table Additional scalar context, ignored by the role.
--- @return SyncLogger logger Never returned by the role.
function Logger.withContext(_self, _context)
    error("abstract_logger_context", 2)
end

--- Requires implementations to validate and bind a static site declaration.
--- @param _self SyncLogger Abstract instance receiver, ignored.
--- @param _descriptor table Static declaration, ignored by the role.
--- @return SyncLogSite site Never returned by the role.
function Logger.site(_self, _descriptor)
    error("abstract_logger_site", 2)
end

--- Requires implementations to retire only the owned handle and its sites.
--- @param _self SyncLogger Abstract instance receiver, ignored.
--- @return nil
function Logger.dispose(_self)
    error("abstract_logger_dispose", 2)
end

--- Requires implementations to expose a fixed component path.
--- @param _self SyncLogger Abstract instance receiver, ignored.
--- @return string scope Never returned by the role.
function Logger.getScope(_self)
    error("abstract_logger_scope", 2)
end

return Logger

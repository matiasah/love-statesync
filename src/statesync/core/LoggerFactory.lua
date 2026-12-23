--- Derives dedicated diagnostic handles without upward or cyclic dependencies.

local Class = require("statesync.core.Class")
local Logger = require("statesync.core.Logger")
local NoopLogger = require("statesync.core.NoopLogger")

--- @class SyncLoggerFactory
local LoggerFactory = Class.define("SyncLoggerFactory")

--- Obtains one owned handle without borrowing its parent's mutable port.
--- @param parent SyncLogger? Parent logger; defaults to a dedicated no-output root.
--- @param component string Fixed ASCII subsystem or class name.
--- @param context table? Additional scalar context; defaults to none.
--- @return SyncLogger logger Dedicated validated handle.
function LoggerFactory.derive(parent, component, context)
    if parent == nil then
        return NoopLogger:new({ component = component, context = context })
    end
    Logger.validate(parent)
    local child = parent:child(component, context)
    assert(child ~= parent, "shared_logger_handle")
    return Logger.validate(child)
end

return LoggerFactory

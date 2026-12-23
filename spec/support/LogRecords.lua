--- Supplies shared immutable diagnostic input fixtures without output devices or runtime logging owners.

local Class = require("statesync.core.Class")
local Declaration = require("statesync.core.LogDeclaration")
local Context = require("statesync.core.LogContext")
local Record = require("statesync.telemetry.logging.LogRecord")

--- @class SyncTestLogRecords
local Records = Class.define("SyncTestLogRecords")

--- Captures fresh scalar records with inferred fixture field declarations.
--- @param values table? Scalar values; defaults to a=false/z=0.
--- @param context table? Scalar context; defaults to a="x"/z=false.
--- @param message string? Static message; defaults to Observed.
--- @param metadata table? Additional valid metadata; defaults to none.
--- @return SyncLogRecord record Independent canonical record.
function Records.make(values, context, message, metadata)
    if values == nil then values = { a = false, z = 0 } end
    if context == nil then context = { a = "x", z = false } end
    if message == nil then message = "Observed" end
    local fields = {}
    for name, value in next, values do
        fields[name] = { type = type(value), maxBytes = type(value) == "string" and 1024 or nil }
    end
    local options = {
        streamId = "s1", sequence = 0, component = "Game", monotonicSeconds = 0,
        declaration = Declaration:new({ name = "game.event", level = "info", message = message, fields = fields }),
        context = Context:new({ values = context }), values = values,
    }
    for name, value in next, metadata or {} do options[name] = value end
    return Record:new(options)
end

return Records

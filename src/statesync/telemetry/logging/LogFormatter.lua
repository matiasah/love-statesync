--- Defines class-owned metadata and bounded byte-formatting operations without installing output.

local Class = require("statesync.core.Class")

--- @class SyncLogFormatterDescriptor
--- @field name string Stable ASCII representation name, distinct from built-in names for extensions.
--- @field version integer Representation version, one through 65535.
--- @field contentType string Bounded printable ASCII media-type label.
--- @field framing "line"|"record" LF-delimited lines or individually bounded record buffers.

--- @class SyncLogFormatter
--- @field private _required string[] Required class-owned formatter operations.
local LogFormatter = Class.define("SyncLogFormatter")
LogFormatter._required = { "describe", "format" }

--- Checks class identity and required overrides without claiming runtime conformance.
--- @param object any Candidate class-based formatter.
--- @return SyncLogFormatter formatter Structurally validated provider.
function LogFormatter.validate(object)
    return Class.assertRole(object, LogFormatter, LogFormatter._required)
end

--- Rejects construction of the abstract role.
--- @param _self SyncLogFormatter Abstract class receiver, ignored.
--- @return SyncLogFormatter formatter Never returned.
function LogFormatter.new(_self)
    error("abstract_log_formatter", 2)
end

--- Rejects mutation of a stateless built-in representation.
--- @param _self SyncLogFormatter Target provider, ignored.
--- @param _key any Attempted key, ignored.
--- @param _value any Attempted replacement, ignored.
--- @return nil
function LogFormatter._immutable(_self, _key, _value)
    error("log_formatter_is_immutable", 2)
end

--- Constructs a concrete immutable built-in without choosing a profile or retaining options.
--- @param class SyncClass Concrete built-in formatter class.
--- @param options? nil Unsupported per-object configuration; defaults to nil.
--- @return SyncLogFormatter formatter Role-validated stateless built-in.
function LogFormatter._builtin(class, options)
    assert(options == nil, "log_formatter_has_no_options")
    return LogFormatter.validate(setmetatable({}, {
        __index = class, __newindex = LogFormatter._immutable, __metatable = class,
    }))
end

--- Requires pure metadata describing the provider's immutable representation contract.
--- @param _self SyncLogFormatter Abstract instance, ignored.
--- @return SyncLogFormatterDescriptor descriptor Never returned by the role.
function LogFormatter.describe(_self)
    error("abstract_log_formatter_describe", 2)
end

--- Requires one complete bounded representation without I/O or arbitrary object conversion.
--- @param _self SyncLogFormatter Abstract instance, ignored.
--- @param _record SyncLogRecord Canonical captured record, ignored by the role.
--- @param _writer SyncByteBuilder Route-owned bounded output builder, ignored by the role.
--- @return SyncResult result Never returned by the role.
function LogFormatter.format(_self, _record, _writer)
    error("abstract_log_formatter_format", 2)
end

return LogFormatter

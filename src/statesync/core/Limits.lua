--- Provides immutable finite integer-bound profiles and shared bootstrap ceilings.

local Class = require("statesync.core.Class")

--- @class SyncLimits
--- @field private _values table<string, integer> Read-only copied bounds.
--- @field private _names string[] Read-only sorted names.
--- @field private _count integer Number of declared bounds.
--- @field private _fieldMeta table Shared class-method lookup.
--- @field private _bootstrap SyncLimits Shared immutable bootstrap profile.
--- @diagnostic disable-next-line: assign-type-mismatch
local Limits = Class.define("SyncLimits")
Limits._fieldMeta = { __index = Limits }

--- Rejects mutation of a profile or either nested private index.
--- @param _self any Target value, ignored.
--- @param _key any Attempted key, ignored.
--- @param _value any Attempted value, ignored.
--- @return nil
function Limits.__newindex(_self, _key, _value)
    error("limits_are_immutable", 2)
end

--- Protects a freshly owned dictionary without a global instance registry.
--- @param values table Owned copied values.
--- @return table proxy Read-only lookup view.
function Limits._readonly(values)
    return setmetatable({}, {
        __index = values, __newindex = Limits.__newindex, __metatable = false,
    })
end

--- Copies a bounded profile of named nonnegative integers through 48 bits.
--- @param _self SyncLimits Class receiver, ignored by the value factory.
--- @param values table<string, integer> One through 90 bounds with ASCII identifier names.
--- @return SyncLimits limits Immutable independent profile.
function Limits.new(_self, values)
    assert(type(values) == "table" and getmetatable(values) == nil, "invalid_limits")
    local copied, names, count = {}, {}, 0
    for name, value in next, values do
        count = count + 1
        assert(count <= 90, "limit_profile_capacity")
        assert(type(name) == "string" and #name <= 64
            and name:match("^[A-Za-z_][A-Za-z0-9_]*$"), "invalid_limit_name")
        assert(type(value) == "number" and value >= 0 and value <= 281474976710655
            and value % 1 == 0, "invalid_limit_value")
        copied[name], names[count] = value, name
    end
    assert(count > 0, "empty_limits")
    table.sort(names)
    local state = setmetatable({
        _values = Limits._readonly(copied), _names = Limits._readonly(names), _count = count,
    }, Limits._fieldMeta)
    return setmetatable({}, {
        __index = state, __newindex = Limits.__newindex, __metatable = Limits,
    })
end

--- Tests whether a named bound was declared, without a fallback value.
--- @param name string Candidate bound name.
--- @return boolean declared Whether the profile contains it.
function Limits:has(name)
    return type(name) == "string" and self._values[name] ~= nil
end

--- Reads an explicitly declared bound and rejects misspelled or absent names.
--- @param name string Bound name.
--- @return integer value Declared finite bound.
function Limits:get(name)
    assert(type(name) == "string", "invalid_limit_name")
    local value = self._values[name]
    assert(value ~= nil, "unknown_limit")
    return value
end

--- Copies the profile into caller-owned mutable data for bounded inspection.
--- @return table<string, integer> values Independent bound dictionary.
function Limits:toTable()
    local copied = {}
    for index = 1, self._count do
        local name = self._names[index]
        copied[name] = self._values[name]
    end
    return copied
end

--- Derives an independent profile while rejecting undeclared override names.
--- @param overrides table<string, integer> Replacement bounds; an empty table is allowed.
--- @return SyncLimits limits New validated immutable profile.
function Limits:with(overrides)
    assert(type(overrides) == "table" and getmetatable(overrides) == nil, "invalid_limits")
    local copied = self:toTable()
    for name, value in next, overrides do
        assert(self:has(name), "unknown_limit")
        copied[name] = value
    end
    return Limits:new(copied)
end

--- Returns the immutable Lua-state bootstrap ceilings without allocating.
--- @return SyncLimits limits Shared bootstrap defaults, not a mutable global configuration.
function Limits.bootstrap()
    return Limits._bootstrap
end

Limits._bootstrap = Limits:new({
    codecTypeDepth = 16,
    codecNamedTypes = 256,
    codecArrayItems = 65535,
    codecDecodedItems = 65536,
    logHandles = 65536,
    logDescriptors = 4096,
    logFamilyDescriptors = 256,
    logNameBytes = 64,
    logScopeBytes = 256,
    logMessageBytes = 1024,
    logContextFields = 16,
    logContextBytes = 4096,
    logStringBytes = 1024,
    logFields = 16,
    logRecordBytes = 8192,
    logRedactedNames = 64,
    logHistoryRecords = 512,
    logHistoryBytes = 524288,
    logHistoryPageRecords = 64,
    logHistoryPageBytes = 65536,
    logBatchRecords = 64,
    logBatchBytes = 65536,
    logCaptureRecords = 1024,
    logCaptureBytes = 1048576,
    logCaptureLoggers = 256,
    logRoutes = 8,
    logDescriptorBytes = 4096,
    metricNameBytes = 128,
    metricUnitBytes = 32,
    metricDescriptionBytes = 1024,
    metricAttributes = 16,
    metricAttributeBytes = 64,
    metricInstruments = 128,
    metricSeries = 1024,
    metricHistoryFrames = 256,
    metricHistogramBoundaries = 16,
    telemetryMetricExporters = 8,
    traceActiveSpans = 128,
    traceHistorySpans = 512,
    budgetNodes = 4096,
    budgetChildren = 256,
    budgetDepth = 8,
    budgetReservations = 65536,
    budgetLocalReservations = 1024,
    clockSeconds = 4294967296,
    transformDepth = 64,
    transformChildren = 32,
    transformNodes = 256,
    ringItems = 65536,
    poolItems = 65536,
    tokenBucketUnits = 281474976710655,
    completionHandles = 1024,
    completionObservers = 4096,
    completionPerHandleObservers = 64,
    completionCallbacks = 128,
    localEventNames = 64,
    localEventNameBytes = 64,
    localEventQueue = 1024,
    localEventListeners = 1024,
    localEventDispatch = 128,
    codecBufferBytes = 262144,
    codecStringBytes = 65535,
    codecBlobBytes = 262144,
    bootstrapDatagramBytes = 1200,
    ackBitmapBits = 128,
    packetSendWindow = 1024,
    orderedStreamWindow = 256,
    schemaNamedStreams = 4095,
    schemaStreamNameBytes = 64,
    schemaMessages = 256,
    schemaIdentifierBytes = 64,
    schemaDeclarationBytes = 262144,
    schemaBindWork = 32,
    schemaDescriptorNodes = 4096,
    schemaDescriptorWork = 32,
    transportAddressBytes = 255,
    transportEndpoints = 256,
    transportQueuedDatagrams = 1024,
    transportQueuedBytes = 1048576,
    transportEphemeralPorts = 16384,
    formatPlanCacheEntries = 16,
    formatFields = 64,
    formatSignatureBytes = 65536,
    formatBits = 281474976710655,
    enumValues = 4096,
    enumNameBytes = 64,
    flagNames = 48,
    typeSignatureBytes = 65535,
    sequenceValue = 281474976710655,
})

return Limits

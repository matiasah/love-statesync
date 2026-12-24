--- Defines bounded schema-owned entity and component operation declarations.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Format = require("statesync.codec.Format")
local WireType = require("statesync.codec.WireType")
local Identifier = require("statesync.schema.Identifier")
local StreamMap = require("statesync.schema.StreamMap")

--- @class SyncOperation
--- @field private _owner SyncComponent|SyncEntityClass|SyncService Owning declaration.
--- @field private _schema SyncSchema Owning declaration registry.
--- @field private _reservation SyncReservation? Owned parameter-slot admission.
--- @field private _name string? Semantic operation name until retirement.
--- @field private _names table<integer, string|false>? Ordered parameter names.
--- @field private _types table<integer, SyncWireType|false>? Ordered parameter types.
--- @field private _count integer Number of declared parameters.
--- @field private _runsOn "clients"|"server"|nil Selected handler side.
--- @field private _from "controller"|"owner"|"scope"|nil Selected server-operation access.
--- @field private _audience "scope"|"owner"|"others" Selected client-operation audience.
--- @field private _audienceExplicit boolean Whether the audience setter was used.
--- @field private _mode SyncDeliveryMode Selected delivery mode.
--- @field private _stream string? Explicit named stream or entity-pool selector.
--- @field private _rate number? Explicit positive per-peer rate.
--- @field private _format SyncFormat? Borrowed positional parameter format after schema freeze.
--- @field private _returns SyncFormat? Declared confirmed-result positional format.
--- @field private _coalesceKey string|nil Optional latest-value coalesce key.
--- @field private _overflow "drop"|"resync"|"disconnect"|nil Overflow policy.
--- @diagnostic disable-next-line: assign-type-mismatch
local Operation = Class.define("SyncOperation")

--- Registers an operation after bounded admission and initialization.
--- @param owner SyncComponent|SyncEntityClass|SyncService Same-schema declaring owner.
--- @param name string Nonempty bounded UTF-8 operation name.
--- @return SyncOperation operation New owner-local declaration.
function Operation._declare(owner, name)
    local schema = owner._schema
    assert(not schema._closed, "schema_closed")
    assert(not schema._busy, "schema_in_use")
    assert(not schema._frozen, "schema_frozen")
    assert(Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")), "invalid_schema_identifier")
    for index = 1, owner._operationCount do
        assert(owner._operations[index]._name ~= name, "duplicate_operation")
    end
    assert(owner._operationCount < schema._maximumOperations, "operation_capacity")
    local addedBytes = #name + 1
    assert(addedBytes <= schema._maximumBytes - schema._usedBytes, "schema_declaration_bytes_full")
    local operation = setmetatable({
        _owner = owner, _schema = schema, _name = name, _count = 0,
        _audience = "scope", _audienceExplicit = false, _mode = "ordered",
    }, Operation)
    local admitted = Budget.reserve(schema._budget, { items = 2 + 4 * schema._maximumFields })
    assert(admitted.ok, "operation_capacity_unavailable")
    operation._reservation = admitted.value
    owner._operationCount = owner._operationCount + 1
    owner._operations[owner._operationCount] = operation
    if not pcall(Operation._initialize, operation) then
        if not pcall(Operation._retire, operation) then schema._closed = true; error(schema, 0) end
        owner._operations[owner._operationCount] = nil
        owner._operationCount = owner._operationCount - 1
        error("operation_initialization_failed", 2)
    end
    schema._usedBytes = schema._usedBytes + addedBytes
    return operation
end

--- Initializes admitted parameter slots.
--- @return nil
function Operation:_initialize()
    self._names, self._types = {}, {}
    for index = 1, self._schema._maximumFields do self._names[index], self._types[index] = false, false end
end

--- Rejects edits while the registry is frozen, closed or busy.
--- @return nil
function Operation:_assertMutable()
    assert(not self._schema._closed, "schema_closed")
    assert(not self._schema._busy, "schema_in_use")
    assert(not self._schema._frozen, "schema_frozen")
end

--- Appends one unique qualified positional parameter.
--- @param name string Nonempty bounded UTF-8 parameter name.
--- @param wireType SyncWireType Qualified immutable wire declaration.
--- @return SyncOperation operation This declaration for chaining.
function Operation:param(name, wireType)
    self:_assertMutable()
    assert(Identifier.valid(name, Limits.bootstrap():get("schemaIdentifierBytes")), "invalid_schema_identifier")
    assert(WireType.isQualified(wireType), "unqualified_operation_parameter_type")
    for index = 1, self._count do assert(self._names[index] ~= name, "duplicate_operation_parameter") end
    assert(self._count < self._schema._maximumFields, "operation_parameter_capacity")
    local index = self._count + 1
    local addedBytes = #name + #wireType:getSignature() + 2 + #("f" .. index)
    assert(addedBytes <= self._schema._maximumBytes - self._schema._usedBytes, "schema_declaration_bytes_full")
    self._names[index], self._types[index], self._count = name, wireType, index
    self._schema._usedBytes = self._schema._usedBytes + addedBytes
    return self
end

--- Selects the side that executes this operation.
--- @param side "clients"|"server" Executing side.
--- @return SyncOperation operation This declaration for chaining.
function Operation:runsOn(side)
    self:_assertMutable()
    assert(side == "clients" or side == "server", "invalid_operation_direction")
    self._runsOn = side
    return self
end

--- Selects the explicit access policy for a server-run operation.
--- @param access "controller"|"owner"|"scope"|nil Authorized caller category, or nil to clear it.
--- @return SyncOperation operation This declaration for chaining.
function Operation:from(access)
    self:_assertMutable()
    assert(access == nil or access == "controller" or access == "owner" or access == "scope",
        "invalid_operation_access")
    self._from = access
    return self
end

--- Selects the destination audience for a client-run operation.
--- @param audience "scope"|"owner"|"others"|nil Authorized scoped audience, or nil to restore the default.
--- @return SyncOperation operation This declaration for chaining.
function Operation:audience(audience)
    self:_assertMutable()
    assert(audience == nil or audience == "scope" or audience == "owner" or audience == "others",
        "invalid_operation_audience")
    self._audience, self._audienceExplicit = audience or "scope", audience ~= nil
    return self
end

--- Selects a delivery property without generating a wire message.
--- @param mode SyncDeliveryMode Unreliable, sequenced, reliable or ordered.
--- @return SyncOperation operation This declaration for chaining.
function Operation:delivery(mode)
    self:_assertMutable()
    assert(mode == "unreliable" or mode == "sequenced" or mode == "reliable" or mode == "ordered",
        "invalid_operation_delivery")
    self._mode = mode
    return self
end

--- Selects an explicit named stream or the entity-pool selector.
--- @param name string? Valid stream name or "entity"; nil restores the delivery-mode default.
--- @return SyncOperation operation This declaration for chaining.
function Operation:stream(name)
    self:_assertMutable()
    assert(name == nil or name == "entity" or StreamMap._validName(name), "invalid_operation_stream")
    local addedBytes = (name and #name or 0) - (self._stream and #self._stream or 0)
    assert(addedBytes <= self._schema._maximumBytes - self._schema._usedBytes, "schema_declaration_bytes_full")
    self._stream = name
    self._schema._usedBytes = self._schema._usedBytes + addedBytes
    return self
end

--- Selects a positive finite per-peer input rate.
--- @param rate number? Positive finite calls per second, or nil to restore the runtime default.
--- @return SyncOperation operation This declaration for chaining.
function Operation:rateLimit(rate)
    self:_assertMutable()
    assert(rate == nil or (type(rate) == "number" and rate == rate and rate > 0
        and rate <= Limits.bootstrap():get("tokenBucketUnits")), "invalid_operation_rate")
    self._rate = rate
    return self
end

--- Declares a bounded positional confirmed-result schema.
--- @param ... SyncWireType Result field types.
--- @return SyncOperation operation This declaration for chaining.
function Operation:returns(...)
    self:_assertMutable()
    local count = select("#", ...)
    assert(count >= 0 and count <= self._schema._maximumFields, "operation_result_capacity")
    local fields = {}
    for index = 1, count do
        local wireType = select(index, ...)
        assert(WireType.isQualified(wireType), "unqualified_operation_result_type")
        fields[index] = { "r" .. index, wireType }
    end
    self._returns = Format:new(fields)
    return self
end

--- Selects a latest-value coalesce key for unsent ordinary traffic.
--- @param key string|nil Optional bounded key; nil disables coalescing.
--- @return SyncOperation operation This declaration for chaining.
function Operation:coalesce(key)
    self:_assertMutable()
    assert(key == nil or (type(key) == "string" and #key <= 64),
        "invalid_operation_coalesce")
    self._coalesceKey = key
    return self
end

--- Selects the ordinary queue overflow policy.
--- @param policy "drop"|"resync"|"disconnect" Explicit overflow policy.
--- @return SyncOperation operation This declaration for chaining.
function Operation:overflow(policy)
    self:_assertMutable()
    assert(policy == "drop" or policy == "resync" or policy == "disconnect",
        "invalid_operation_overflow")
    self._overflow = policy
    return self
end

--- Reads confirmed result, coalesce and overflow declarations.
--- @return SyncFormat? resultFormat Declared confirmed-result format.
--- @return string? coalesceKey Latest-value key.
--- @return string? overflow Overflow policy.
function Operation:getDeliveryPolicy()
    if self._schema._closed then return nil, nil, "schema_closed" end
    return self._returns, self._coalesceKey, self._overflow
end

--- Reads the exact semantic name while the owner remains live.
--- @return string? name Declared operation name, absent after schema retirement.
--- @return string? reason schema_closed after retirement begins.
function Operation:getName()
    if self._schema._closed then return nil, "schema_closed" end
    return self._name
end

--- Reads the ordered parameter count.
--- @return integer? count Declared parameters, absent after schema retirement.
--- @return string? reason schema_closed after retirement begins.
function Operation:getParameterCount()
    if self._schema._closed then return nil, "schema_closed" end
    return self._count
end

--- Reads one semantic parameter and its qualified type.
--- @param index any One-based parameter position.
--- @return string? name Semantic parameter name, absent on failure.
--- @return SyncWireType|string wireType Qualified type or stable failure reason.
function Operation:getParameter(index)
    if self._schema._closed then return nil, "schema_closed" end
    if type(index) ~= "number" or index < 1 or index > self._count or index % 1 ~= 0 then
        return nil, "invalid_operation_parameter_index"
    end
    return self._names[index], self._types[index]
end

--- Reads declared routing and access properties without exposing mutable storage.
--- @return string? direction Executing side, absent if not yet selected or closed.
--- @return string? access Server-operation access policy, or nil.
--- @return string? audience Client-operation audience, or schema_closed after retirement.
--- @return string? mode Delivery mode.
--- @return string? stream Named selector, entity selector or nil for unstreamed modes.
--- @return number? rate Explicit input rate, or nil for the runtime default.
function Operation:getPolicy()
    if self._schema._closed then return nil, nil, "schema_closed" end
    local streamed = self._mode == "ordered" or self._mode == "sequenced"
    local defaultStream = self._owner._kind == "service" and self._owner._name or "entity"
    return self._runsOn, self._from, self._audience, self._mode,
        streamed and (self._stream or defaultStream) or self._stream, self._rate
end

--- Validates routing/access and builds a tentative positional parameter format.
--- @return SyncFormat format Immutable tentative parameter format.
--- @return string? stream Validated stream selector or nil for unstreamed delivery.
function Operation:_prepare()
    assert(self._runsOn ~= nil, "operation_direction_required")
    local service = self._owner._kind == "service"
    assert(service or self._runsOn ~= "server" or self._from ~= nil, "operation_access_required")
    assert((not service and self._runsOn == "server") or self._from == nil, "operation_access_not_applicable")
    assert(self._runsOn ~= "server" or not self._audienceExplicit, "operation_audience_not_applicable")
    assert(self._runsOn ~= "clients" or self._rate == nil, "operation_rate_not_applicable")
    local streamed = self._mode == "ordered" or self._mode == "sequenced"
    assert(streamed or self._stream == nil, "operation_stream_not_applicable")
    assert(not service or self._stream ~= "entity", "operation_stream_not_applicable")
    local fields = {}
    for index = 1, self._count do fields[index] = { "f" .. index, self._types[index] } end
    local defaultStream = service and self._owner._name or "entity"
    assert(not service or not streamed or self._stream ~= nil or defaultStream ~= "entity",
        "operation_stream_not_applicable")
    return Format:new(fields), streamed and (self._stream or defaultStream) or nil
end

--- Borrows the immutable positional format after whole-schema freeze.
--- @return SyncFormat? format Borrowed format, valid while the schema remains live.
--- @return string? reason schema_not_frozen or schema_closed.
function Operation:getFormat()
    if self._schema._closed then return nil, "schema_closed" end
    if not self._schema._frozen then return nil, "schema_not_frozen" end
    return self._format
end

--- Retires declaration storage and admission after the parent fences access.
--- @return nil
function Operation:_retire()
    self._name, self._names, self._types, self._stream, self._format =
        nil, nil, nil, nil, nil
    self._returns, self._coalesceKey, self._overflow = nil, nil, nil
    if self._reservation then
        assert(self._reservation:release().ok, "operation_reservation_release_failed")
        self._reservation = nil
    end
    self._count = 0
end

return Operation

--- Defines bounded schema-owned typed event payload declarations.

local Class = require("statesync.core.Class")
local Component = require("statesync.schema.Component")
local StreamMap = require("statesync.schema.StreamMap")

--- @class SyncEventType
--- @field private _schema SyncSchema Owning declaration registry.
--- @field private _reservation SyncReservation? Owned payload-slot admission.
--- @field private _name string? Semantic name until owner retirement.
--- @field private _names table<integer, string|false>? Ordered payload names.
--- @field private _types table<integer, SyncWireType|false>? Ordered payload types.
--- @field private _audiences table<integer, string|false>? Shared declaration storage.
--- @field private _sends table<integer, string|false>? Shared declaration storage.
--- @field private _defaults table<integer, string|false>? Encoded explicit defaults.
--- @field private _operations table<integer, SyncOperation>? Empty shared declaration storage.
--- @field private _operationCount integer Always zero; events do not own operations.
--- @field private _count integer Number of payload attributes.
--- @field private _publisher "server"|"client"|nil Selected network publisher.
--- @field private _mode SyncDeliveryMode Selected delivery mode.
--- @field private _stream string? Explicit named stream.
--- @field private _format SyncFormat? Borrowed immutable payload format after freeze.
--- @diagnostic disable-next-line: assign-type-mismatch
local EventType = Class.define("SyncEventType")

--- Creates a schema-owned declaration before initializing admitted payload slots.
--- @param schema SyncSchema Owning registry.
--- @param name string Validated semantic name.
--- @return SyncEventType event Uninitialized declaration.
function EventType._create(schema, name)
    return setmetatable({
        _schema = schema, _name = name, _count = 0, _operationCount = 0, _mode = "ordered",
    }, EventType)
end

--- Initializes admitted payload slots.
--- @return nil
function EventType:_initialize()
    Component._initialize(self)
end

--- Appends one unique typed event attribute, optionally capturing a default.
--- @param name string Nonempty bounded UTF-8 attribute name.
--- @param wireType SyncWireType Qualified immutable wire declaration.
--- @param options table? Optional non-nil default; defaults to no explicit value.
--- @return SyncEventType event This declaration for chaining.
function EventType:attribute(name, wireType, options)
    self:_assertMutable()
    if options ~= nil then
        assert(type(options) == "table" and getmetatable(options) == nil, "invalid_event_attribute_options")
        for key in next, options do assert(key == "default", "unsupported_event_attribute_option") end
    end
    Component._appendAttribute(self, name, wireType, options,
        "duplicate_event_attribute", "event_attribute_capacity")
    return self
end

--- Rejects edits while the registry is frozen, closed or busy.
--- @return nil
function EventType:_assertMutable()
    assert(not self._schema._closed, "schema_closed")
    assert(not self._schema._busy, "schema_in_use")
    assert(not self._schema._frozen, "schema_frozen")
end

--- Selects the network publisher direction.
--- @param publisher "server"|"client" Authorized publisher side.
--- @return SyncEventType event This declaration for chaining.
function EventType:publishedBy(publisher)
    self:_assertMutable()
    assert(publisher == "server" or publisher == "client", "invalid_event_publisher")
    self._publisher = publisher
    return self
end

--- Selects a delivery property without generating a wire message.
--- @param mode SyncDeliveryMode Unreliable, sequenced, reliable or ordered.
--- @return SyncEventType event This declaration for chaining.
function EventType:delivery(mode)
    self:_assertMutable()
    assert(mode == "unreliable" or mode == "sequenced" or mode == "reliable" or mode == "ordered",
        "invalid_event_delivery")
    self._mode = mode
    return self
end

--- Selects an explicit named stream for ordered or sequenced delivery.
--- @param name string? Named stream; nil restores the event-name default.
--- @return SyncEventType event This declaration for chaining.
function EventType:stream(name)
    self:_assertMutable()
    assert(name == nil or StreamMap._validName(name), "invalid_event_stream")
    local addedBytes = (name and #name or 0) - (self._stream and #self._stream or 0)
    assert(addedBytes <= self._schema._maximumBytes - self._schema._usedBytes, "schema_declaration_bytes_full")
    self._stream = name
    self._schema._usedBytes = self._schema._usedBytes + addedBytes
    return self
end

--- Reads the exact semantic name while the owner remains live.
--- @return string? name Declared event name, absent after schema retirement.
--- @return string? reason schema_closed after retirement begins.
function EventType:getName()
    if self._schema._closed then return nil, "schema_closed" end
    return self._name
end

--- Reads the number of ordered payload attributes.
--- @return integer? count Payload attributes, absent after schema retirement.
--- @return string? reason schema_closed after retirement begins.
function EventType:getAttributeCount()
    return Component.getAttributeCount(self)
end

--- Reads one payload attribute and its encoded explicit default.
--- @param index any One-based payload attribute position.
--- @return string? name Semantic name, absent on failure.
--- @return SyncWireType|string wireType Qualified type or stable failure reason.
--- @return string? defaultBytes Canonical explicit default, or nil when omitted.
function EventType:getAttribute(index)
    local name, wireType, _, _, defaultBytes = Component.getAttribute(self, index)
    return name, wireType, defaultBytes
end

--- Reads the publisher and delivery selection without exposing mutable storage.
--- @return string? publisher Selected publisher, absent before selection or after retirement.
--- @return string? mode Delivery mode, or schema_closed after retirement.
--- @return string? stream Named selector or nil for unstreamed modes.
function EventType:getPolicy()
    if self._schema._closed then return nil, "schema_closed" end
    local streamed = self._mode == "ordered" or self._mode == "sequenced"
    return self._publisher, self._mode, streamed and (self._stream or self._name) or self._stream
end

--- Validates the network declaration and builds a tentative payload format.
--- @return SyncFormat format Immutable tentative payload format.
--- @return string? stream Validated named stream or nil for unstreamed delivery.
function EventType:_prepare()
    assert(self._publisher ~= nil, "event_publisher_required")
    local streamed = self._mode == "ordered" or self._mode == "sequenced"
    assert(streamed or self._stream == nil, "event_stream_not_applicable")
    assert(not streamed or self._stream ~= nil or self._name ~= "entity", "event_stream_not_applicable")
    return Component._prepareFormat(self), streamed and (self._stream or self._name) or nil
end

--- Borrows the immutable positional format after whole-schema freeze.
--- @return SyncFormat? format Borrowed format, valid while the schema remains live.
--- @return string? reason schema_not_frozen or schema_closed.
function EventType:getFormat()
    return Component.getFormat(self)
end

--- Retires payload storage and admission after the parent fences access.
--- @return nil
function EventType:_retire()
    self._stream = nil
    Component._retire(self)
end

return EventType

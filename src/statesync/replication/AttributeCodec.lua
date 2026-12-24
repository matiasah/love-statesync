--- Encodes and decodes selected, audience-checked entity attributes.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local Entity = require("statesync.world.Entity")
local EntityClass = require("statesync.schema.EntityClass")

--- @class SyncReplicationAttributeDescriptor
--- @field name string Resolved attribute name.
--- @field wireType SyncWireType Qualified attribute codec.

local AttributeCodec = {}

--- Validates a complete ordered slot selection before any value is read or written.
--- @param entityClass SyncEntityClass Frozen entity declaration.
--- @param slots integer[] Strictly increasing resolved attribute slots.
--- @param audience "owner"|"other"|"server" Authenticated recipient category.
--- @param phase "initial"|"change" Initial state or subsequent change.
--- @return SyncReplicationAttributeDescriptor[]? fields Ordered attribute descriptors.
--- @return string? reason Stable validation or authorization failure.
function AttributeCodec._select(entityClass, slots, audience, phase)
    if not Class.isInstance(entityClass, EntityClass) then return nil, "invalid_entity_class" end
    local maximum, reason = entityClass:getResolvedAttributeCount()
    if not maximum then return nil, reason end
    if audience ~= "owner" and audience ~= "other" and audience ~= "server" then
        return nil, "invalid_replication_audience"
    end
    if phase ~= "initial" and phase ~= "change" then return nil, "invalid_replication_phase" end
    if type(slots) ~= "table" or getmetatable(slots) ~= nil then
        return nil, "invalid_attribute_slots"
    end
    local count = 0
    for key in next, slots do
        count = count + 1
        if count > maximum or type(key) ~= "number" or key < 1
            or key > maximum or key % 1 ~= 0 then return nil, "invalid_attribute_slots" end
    end
    if count == 0 and phase == "change" then return nil, "invalid_attribute_slots" end
    local fields, last, decodedItems = {}, 0, 0
    for index = 1, count do
        local slot = rawget(slots, index)
        if type(slot) ~= "number" or slot <= last or slot > maximum or slot % 1 ~= 0 then
            return nil, "invalid_attribute_slots"
        end
        local name, wireType, fieldAudience, send = entityClass:getResolvedAttribute(slot)
        if audience ~= "server" and fieldAudience ~= "all"
            and not (audience == "owner" and fieldAudience == "owner")
            and not (audience == "other" and fieldAudience == "others") then
            return nil, "attribute_not_visible"
        end
        if phase == "change" and send == "initial" then return nil, "attribute_initial_only" end
        decodedItems = decodedItems + wireType:getMaximumDecodedItems()
        if decodedItems > Limits.bootstrap():get("codecDecodedItems") then
            return nil, "attribute_decode_capacity"
        end
        fields[index] = { name = name, wireType = wireType }
        last = slot
    end
    return fields
end

--- Serializes selected attributes into one bounded value payload.
--- The caller must bind the selection to authorized identity and exposure metadata.
--- @param entity SyncEntity Live source entity.
--- @param slots integer[] Strictly increasing resolved attribute slots.
--- @param audience "owner"|"other"|"server" Authenticated recipient category.
--- @param phase "initial"|"change" Initial state or subsequent change.
--- @param writer SyncByteWriter Borrowed output owner; reset by this call.
--- @return string? bytes Canonical payload, absent on failure.
--- @return string? reason Stable validation or encoding failure.
function AttributeCodec.encode(entity, slots, audience, phase, writer)
    if not Class.isInstance(entity, Entity) or not entity:isAlive() then
        return nil, "invalid_replication_entity"
    end
    if not Class.isInstance(writer, Writer) then return nil, "invalid_replication_writer" end
    local fields, reason = AttributeCodec._select(entity.class, slots, audience, phase)
    if not fields then return nil, reason end
    local reset, resetReason = writer:reset()
    if not reset then return nil, resetReason end
    for _, field in ipairs(fields) do
        local value, valueReason = entity:get(field.name)
        if valueReason then return nil, valueReason end
        local written, writeReason = field.wireType:write(writer, value)
        if not written then return nil, writeReason end
    end
    return writer:finish()
end

--- Decodes a complete payload without mutating an entity.
--- The caller must validate identity, exposure, staleness and authorization before applying values.
--- @param entityClass SyncEntityClass Frozen entity declaration.
--- @param slots integer[] Strictly increasing resolved attribute slots.
--- @param audience "owner"|"other"|"server" Authenticated recipient category.
--- @param phase "initial"|"change" Initial state or subsequent change.
--- @param reader SyncByteReader Borrowed input owner; reset by this call.
--- @param bytes string Complete canonical value payload.
--- @return table? values Positional values with explicit `n`, absent on failure.
--- @return string? reason Stable validation or decoding failure.
function AttributeCodec.decode(entityClass, slots, audience, phase, reader, bytes)
    if not Class.isInstance(reader, Reader) then return nil, "invalid_replication_reader" end
    local fields, reason = AttributeCodec._select(entityClass, slots, audience, phase)
    if not fields then return nil, reason end
    local reset, resetReason = reader:reset(bytes)
    if not reset then return nil, resetReason end
    local values = { n = #fields }
    for index, field in ipairs(fields) do
        values[index] = field.wireType:read(reader)
        if not reader:ok() then return nil, reader:getError() end
    end
    local finished = reader:finish()
    if not finished.ok then return nil, finished.error end
    return values
end

return AttributeCodec

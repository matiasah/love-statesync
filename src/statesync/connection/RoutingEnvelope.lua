--- Classifies bounded routing prefixes without extracting tokens or allocating connection state.

local Class = require("statesync.core.Class")
local Limits = require("statesync.core.Limits")

--- @class SyncRoutingEnvelope
--- @field private _bootstrapMaximum integer Complete bootstrap datagram byte ceiling.
local Envelope = Class.define("SyncRoutingEnvelope")
Envelope._bootstrapMaximum = Limits.bootstrap():get("bootstrapDatagramBytes")

--- Inspects only the fixed common prefix inside the supplied enclosing datagram slice.
--- @param bytes any Borrowed immutable datagram string, never retained or copied.
--- @param offset integer? One-based slice start; defaults to one.
--- @param length integer? Enclosing slice bytes; defaults to the remainder.
--- @return "bootstrap"|"connected"|nil kind Recognized prefix, absent on drop/refusal.
--- @return integer? tokenOffset Absolute token start for connected packets, otherwise nil.
--- @return integer? tokenLength Connected token bytes or zero for bootstrap, absent on refusal.
--- @return integer? payloadOffset Absolute first byte after the routing prefix.
--- @return string? reason Finite invalid/truncated/oversize refusal or inert_probe drop classification.
function Envelope.inspect(bytes, offset, length)
    if type(bytes) ~= "string" then return nil, nil, nil, nil, "invalid_datagram" end
    if offset == nil then offset = 1 end
    if type(offset) ~= "number" or offset < 1 or offset > #bytes + 1 or offset % 1 ~= 0 then
        return nil, nil, nil, nil, "invalid_envelope_slice"
    end
    if length == nil then length = #bytes - offset + 1 end
    if type(length) ~= "number" or length < 0 or length > #bytes - offset + 1 or length % 1 ~= 0 then
        return nil, nil, nil, nil, "invalid_envelope_slice"
    end
    if length == 0 then return nil, nil, nil, nil, "truncated_envelope" end
    local byte = bytes:byte(offset)
    if byte % 16 ~= 13 then return nil, nil, nil, nil, "invalid_envelope" end
    local kind, code = math.floor(byte / 16) % 4, math.floor(byte / 64)
    if kind == 2 and code == 0 then return nil, nil, nil, nil, "inert_probe" end
    if kind == 0 and code == 0 then
        if length > Envelope._bootstrapMaximum then return nil, nil, nil, nil, "bootstrap_too_large" end
        return "bootstrap", nil, 0, offset + 1, nil
    end
    if kind ~= 1 then return nil, nil, nil, nil, "invalid_envelope" end
    local tokenLength = 4 * (code + 1)
    if length < 1 + tokenLength then return nil, nil, nil, nil, "truncated_envelope" end
    return "connected", offset + 1, tokenLength, offset + 1 + tokenLength, nil
end

--- Preflights a complete prefix and rejects insertion into an already started datagram.
--- @param writer SyncByteWriter Selected bounded fresh output owner.
--- @param length integer Complete prefix bytes.
--- @return boolean accepted Whether prefix writing may begin without partial output.
--- @return string? reason Sticky writer lifetime/capacity or semantic refusal.
function Envelope._begin(writer, length)
    if not writer:checkCapacity(length) then return false, writer:getError() end
    if writer:getLength() ~= 0 then return writer:reject() end
    return true
end

--- Starts a bootstrap datagram without inventing a bootstrap body or sending it.
--- @param writer SyncByteWriter Fresh bounded output owner.
--- @return boolean accepted Whether the one-byte prefix was written.
--- @return string? reason Sticky writer refusal.
function Envelope.writeBootstrap(writer)
    if not Envelope._begin(writer, 1) then return false, writer:getError() end
    return writer:writeUnsigned(13, 1)
end

--- Starts a connected datagram after complete binary-token and capacity admission.
--- @param writer SyncByteWriter Fresh bounded output owner.
--- @param token any Exact binary routing token of four, eight, twelve or sixteen bytes.
--- @return boolean accepted Whether the complete prefix and token were written.
--- @return string? reason Sticky writer refusal; malformed tokens reject as invalid_value.
function Envelope.writeConnected(writer, token)
    if not writer:ok() then return false, writer:getError() end
    if type(token) ~= "string" or #token < 4 or #token > 16 or #token % 4 ~= 0 then
        return writer:reject()
    end
    if not Envelope._begin(writer, #token + 1) then return false, writer:getError() end
    if not writer:writeUnsigned(29 + (#token / 4 - 1) * 64, 1) then return false, writer:getError() end
    return writer:writeBytes(token)
end

--- Starts an explicitly requested inert probe without networking, padding or automatic replies.
--- @param writer SyncByteWriter Fresh bounded output owner.
--- @return boolean accepted Whether the one-byte inert prefix was written.
--- @return string? reason Sticky writer refusal.
function Envelope.writeProbe(writer)
    if not Envelope._begin(writer, 1) then return false, writer:getError() end
    return writer:writeUnsigned(45, 1)
end

return Envelope

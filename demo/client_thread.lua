--- Runs a UDP client mirror in a dedicated LÖVE thread.

local UdpTransport = require("statesync.transport.UdpTransport")
local Address = require("statesync.transport.Address")
local socket = require("socket")

local logChannel = love.thread.getChannel("udp-demo-log")
local mirrorChannel = love.thread.getChannel("udp-demo-mirror")
local stopChannel = love.thread.getChannel("udp-demo-client-stop")

--- Pushes a terminal-visible client line.
--- @param detail string Status detail.
--- @return nil
local function log(detail)
    logChannel:push("[Client Thread] " .. detail)
end

local transport = UdpTransport:new({ maximumDatagramBytes = 1200 })
local bound = transport:bind("127.0.0.1", 0)
assert(bound.ok, bound.error)
local serverAddress = Address:new("127.0.0.1", 22122)
assert(transport:send("HELLO", serverAddress).ok)

local mirrorX = 360
local mirrorY = 300
local mirrorTick = 0
local packetCount = 0
local lastLogCount = 0
local helloStart = os.clock()
local lastHello = 0

log(string.format("UDP bound to %s:%d", bound.value.ip, bound.value.port))
log("sent HELLO to 127.0.0.1:22122")

while stopChannel:pop() ~= true do
    local now = os.clock()
    if now - helloStart >= 0.25 and now - lastHello >= 0.25
        and packetCount == 0 then
        lastHello = now
        local sent = transport:send("HELLO", serverAddress)
        if not sent.ok then log("hello resend failed: " .. sent.error) end
    end
    while true do
        local datagram, source, reason = transport:receive()
        if reason then break end
        if not datagram then break end
        local kind, tickText, xText, yText =
            datagram:match("^([^|]+)|([^|]+)|([^|]+)|([^|]+)$")
        if kind == "PLAYER" then
            mirrorTick = tonumber(tickText) or mirrorTick
            mirrorX = tonumber(xText) or mirrorX
            mirrorY = tonumber(yText) or mirrorY
            packetCount = packetCount + 1
            mirrorChannel:push(string.format("%d|%.2f|%.2f|%d",
                mirrorTick, mirrorX, mirrorY, packetCount))
            if packetCount == 1 or packetCount - lastLogCount >= 30 then
                lastLogCount = packetCount
                log(string.format("received Player#1 x=%.0f y=%.0f tick=%d packets=%d",
                    mirrorX, mirrorY, mirrorTick, packetCount))
            end
        end
    end
    socket.sleep(0.001)
end

transport:close()
log("UDP client stopped")

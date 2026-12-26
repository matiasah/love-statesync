--- Exercises connection state transitions and bounded terminal cleanup.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Address = require("statesync.transport.Address")
local Connection = require("statesync.connection.Connection")

--- Registers deterministic connection lifecycle cases.
--- @return nil
describe("Connection", function()
    local budget, connection

    --- Creates one bounded disconnected connection owner.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 8 }) })
        connection = Connection:new({
            budget = budget,
            peer = Address.new(Address, "peer", 22122),
            now = 0,
            connectTimeout = 5,
        })
    end)

    --- Retires the connection and borrowed budget.
    --- @return nil
    after_each(function()
        assert.is_true(connection:dispose())
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- The client state follows request, challenge, accept and failure transitions.
    --- @return nil
    it("advances through the connection state machine", function()
        assert.is_true(connection:connect(0))
        assert.equals("requesting", connection:getState())
        assert.is_true(connection:challenge(1))
        assert.equals("responding", connection:getState())
        assert.is_true(connection:accept(2))
        assert.equals("connected", connection:getState())
        assert.is_true(connection:disconnect(3, "application"))
        assert.equals("disconnecting", connection:getState())
    end)

    --- A request that reaches connectTimeout is terminal and cannot resume.
    --- @return nil
    it("times out a stalled request without advancing another clock", function()
        assert.is_true(connection:connect(0))
        assert.same({ false, "connect_timeout" }, { connection:update(5, 1) })
        assert.equals("timed_out", connection:getState())
        assert.same({ false, "invalid_connection_transition" }, { connection:connect(6) })
    end)

    --- Regular updates and a challenge must not extend the original deadline.
    --- @return nil
    it("times out responding connections despite frequent updates", function()
        assert.is_true(connection:connect(0))
        for time = 1, 3 do assert.is_true(connection:update(time, 1)) end
        assert.is_true(connection:challenge(4))
        assert.is_true(connection:update(4.5, 1))
        assert.same({ false, "connect_timeout" }, { connection:update(5, 1) })
        assert.equals("timed_out", connection:getState())
    end)

    --- Late handshake transitions cannot bypass the deadline between updates.
    --- @return nil
    it("rejects a challenge at the deadline", function()
        assert.is_true(connection:connect(0))
        assert.same({ false, "connect_timeout" }, { connection:challenge(5) })
        assert.equals("timed_out", connection:getState())
    end)

    --- An accept received after a valid challenge remains subject to the same deadline.
    --- @return nil
    it("rejects an accept at the deadline", function()
        assert.is_true(connection:connect(0))
        assert.is_true(connection:challenge(1))
        assert.same({ false, "connect_timeout" }, { connection:accept(5) })
        assert.equals("timed_out", connection:getState())
    end)
end)

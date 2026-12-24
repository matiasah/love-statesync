--- Exercises bounded handshake state and transcript validation.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Handshake = require("statesync.connection.Handshake")

--- Registers deterministic handshake lifecycle cases.
--- @return nil
describe("Handshake", function()
    local budget, handshake

    --- Creates one bounded client handshake owner.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 8 }) })
        handshake = Handshake:new({
            budget = budget,
            role = "client",
            protocolId = 0x53594E43,
            minimumVersion = 1,
            maximumVersion = 3,
        })
    end)

    --- Retires the handshake and accounting owner.
    --- @return nil
    after_each(function()
        assert.is_true(handshake:dispose())
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- A client can stage and accept one bounded profile transcript.
    --- @return nil
    it("advances from request to challenge to connected", function()
        assert.is_true(handshake:beginRequest({
            protocolId = 0x53594E43,
            minimumVersion = 1,
            maximumVersion = 3,
            capabilities = 5,
            profile = "balanced",
        }, "hello"))
        assert.equals("requesting", handshake:getState())
        assert.is_true(handshake:receiveChallenge("nonce", "cookie"))
        assert.equals("responding", handshake:getState())
        assert.is_true(handshake:respond({ cookie = "cookie", nonce = "nonce", hello = "hello" }))
        assert.is_true(handshake:accept({
            protocolVersion = 2,
            slots = {},
            features = 5,
        }, "\001\002\003\004"))
        assert.equals("connected", handshake:getState())
        local request, challenge, response, selection, token = handshake:getTranscript()
        assert.equals("hello", request.hello)
        assert.equals("cookie", challenge.cookie)
        assert.equals("nonce", response.nonce)
        assert.equals(2, selection.protocolVersion)
        assert.equals("\001\002\003\004", token)
    end)

    --- Invalid offers and routing tokens never mutate the handshake state.
    --- @return nil
    it("rejects invalid offers and tokens", function()
        assert.same({ false, "invalid_handshake_offer" }, {
            handshake:beginRequest({
                protocolId = 7,
                minimumVersion = 1,
                maximumVersion = 3,
            })
        })
        assert.is_true(handshake:beginRequest({
            protocolId = 0x53594E43,
            minimumVersion = 1,
            maximumVersion = 3,
        }))
        assert.same({ false, "invalid_handshake_routing_token" }, {
            handshake:accept({ protocolVersion = 2, slots = {}, features = 0 }, "short")
        })
        assert.equals("requesting", handshake:getState())
    end)
end)

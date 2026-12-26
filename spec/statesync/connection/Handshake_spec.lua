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
        budget = Budget:new({ limits = Limits:new({ items = 512, bytes = 4096 }) })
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
            profile = { { minimum = 1, maximum = 8, ceiling = 255, required = 10 } },
        }, "hello"))
        assert.equals("requesting", handshake:getState())
        assert.is_true(handshake:receiveChallenge("nonce", "cookie"))
        assert.equals("responding", handshake:getState())
        assert.is_true(handshake:respond({ cookie = "cookie", nonce = "nonce", hello = "hello" }))
        assert.is_true(handshake:accept({
            protocolVersion = 2,
            slots = { { width = 8, ceiling = 255 } },
            features = 5,
        }, "\001\002\003\004"))
        assert.equals("connected", handshake:getState())
        local request, challenge, response, selection, token = handshake:getTranscript()
        assert.equals("hello", request.hello)
        assert.equals("cookie", challenge.cookie)
        assert.equals("nonce", response.nonce)
        assert.equals(2, selection.protocolVersion)
        assert.equals(255, selection.slots[1].ceiling)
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
            capabilities = 0,
            profile = { { minimum = 1, maximum = 8, ceiling = 255 } },
        }))
        assert.same({ false, "invalid_handshake_routing_token" }, {
            handshake:accept({ protocolVersion = 2, slots = {}, features = 0 }, "short")
        })
        assert.equals("requesting", handshake:getState())
    end)

    --- Invalid fixed-width versions are refused before any request is staged.
    --- @return nil
    it("rejects noninteger and nonfinite offer versions", function()
        for _, version in ipairs({ 1.5, math.huge, 0 / 0, 4294967296 }) do
            assert.same({ false, "invalid_handshake_offer" }, {
                handshake:beginRequest({
                    protocolId = 0x53594E43,
                    minimumVersion = version,
                    maximumVersion = 3,
                    capabilities = 0,
                    profile = { { minimum = 1, maximum = 8, ceiling = 255 } },
                })
            })
        end
        assert.equals("disconnected", handshake:getState())
    end)

    --- A client selection requires an echoed challenge and the advertised version.
    --- @return nil
    it("enforces challenge state and the offered version range", function()
        local selection, token = { protocolVersion = 2,
            slots = { { width = 8, ceiling = 255 } }, features = 0 }, "1234"
        assert.same({ false, "invalid_handshake_transition" }, { handshake:accept(selection, token) })
        assert.is_true(handshake:beginRequest({
            protocolId = 0x53594E43, minimumVersion = 1, maximumVersion = 1, capabilities = 1,
            profile = { { minimum = 1, maximum = 8, ceiling = 255 } },
        }, "hello"))
        assert.is_true(handshake:receiveChallenge("nonce", "cookie"))
        assert.same({ false, "invalid_handshake_transition" }, { handshake:accept(selection, token) })
        assert.same({ false, "invalid_handshake_response" }, {
            handshake:respond({ cookie = "other", nonce = "nonce", hello = "hello" })
        })
        assert.same({ false, "invalid_handshake_response" }, {
            handshake:respond({ cookie = "cookie", nonce = "nonce", hello = "other" })
        })
        assert.is_true(handshake:respond({ cookie = "cookie", nonce = "nonce", hello = "hello" }))
        assert.same({ false, "invalid_handshake_selection" }, { handshake:accept(selection, token) })
        assert.equals("responding", handshake:getState())
        selection.protocolVersion = 1
        assert.is_true(handshake:accept(selection, token))
        assert.is_true(handshake:accept(selection, token))
    end)

    --- Exposing a transcript must not permit state or nested profile mutation.
    --- @return nil
    it("returns independent transcript records and profile entries", function()
        assert.is_true(handshake:beginRequest({
            protocolId = 0x53594E43, minimumVersion = 1, maximumVersion = 2, capabilities = 0,
            profile = { { minimum = 1, maximum = 8, ceiling = 255 } },
        }, "hello"))
        assert.is_true(handshake:receiveChallenge("nonce", "cookie"))
        local request, challenge = handshake:getTranscript()
        request.maximumVersion, request.profile[1].maximum, challenge.cookie = 3, 48, "tampered"
        assert.same({ false, "invalid_handshake_response" }, {
            handshake:respond({ cookie = "tampered", nonce = "nonce", hello = "hello" })
        })
        assert.is_true(handshake:respond({ cookie = "cookie", nonce = "nonce", hello = "hello" }))
        assert.same({ false, "invalid_handshake_selection" }, {
            handshake:accept({ protocolVersion = 3, slots = { { width = 8, ceiling = 255 } },
                features = 0 }, "1234")
        })
    end)

    --- Each selection is checked against the captured numeric offers and capability bitmap.
    --- @return nil
    it("validates and freezes the offered numeric vector and capability set", function()
        local profile = { { minimum = 4, maximum = 8, ceiling = 200, required = 100 } }
        assert.is_true(handshake:beginRequest({
            protocolId = 0x53594E43, minimumVersion = 1, maximumVersion = 3,
            capabilities = 5, profile = profile,
        }))
        profile[1].maximum, profile[1].ceiling = 48, 1000
        assert.is_true(handshake:receiveChallenge("n", "c"))
        assert.is_true(handshake:respond({ nonce = "n", cookie = "c" }))
        for _, invalid in ipairs({
            { protocolVersion = 1, features = 2, slots = { { width = 8, ceiling = 200 } } },
            { protocolVersion = 1, features = 1, slots = { { width = 9, ceiling = 200 } } },
            { protocolVersion = 1, features = 1, slots = { { width = 8, ceiling = 201 } } },
            { protocolVersion = 1, features = 1, slots = { { width = 8, ceiling = 99 } } },
            { protocolVersion = 1, features = 1, slots = { { width = 7, ceiling = 200 } } },
            { protocolVersion = 1, features = 1, slots = {} },
        }) do
            assert.same({ false, "invalid_handshake_selection" }, { handshake:accept(invalid, "1234") })
        end
        local selected = { protocolVersion = 1, features = 1, slots = { { width = 8, ceiling = 200 } } }
        assert.is_true(handshake:accept(selected, "1234"))
        selected.slots[1].ceiling = 199
        assert.same({ false, "invalid_handshake_transition" }, { handshake:accept(selected, "1234") })
        selected.slots[1].ceiling = 200
        assert.is_true(handshake:accept(selected, "1234"))
        assert.same({ false, "invalid_handshake_transition" }, { handshake:accept(selected, "5678") })
        local _, _, _, transcript = handshake:getTranscript()
        transcript.slots[1].ceiling = 150
        assert.is_true(handshake:accept(selected, "1234"))
    end)

    --- Sparse, extended or malformed offers never stage a request.
    --- @return nil
    it("rejects malformed or oversized numeric profile vectors", function()
        for _, profile in ipairs({
            {}, { [2] = { minimum = 1, maximum = 8, ceiling = 10 } },
            { { minimum = 1, maximum = 8, ceiling = 256 } },
            { { minimum = 1, maximum = 8, ceiling = 10, required = 11 } },
            { { minimum = 1, maximum = 8, ceiling = 10, extra = true } },
        }) do
            assert.same({ false, "invalid_handshake_offer" }, { handshake:beginRequest({
                protocolId = 0x53594E43, minimumVersion = 1, maximumVersion = 3,
                capabilities = 0, profile = profile,
            }) })
        end
        assert.equals("disconnected", handshake:getState())
    end)

    --- Server installation is validated structurally and exact retries do not replace it.
    --- @return nil
    it("accepts only identical server-side retries", function()
        assert.is_true(handshake:dispose())
        handshake = Handshake:new({
            budget = budget, role = "server", protocolId = 0x53594E43,
            minimumVersion = 1, maximumVersion = 3,
        })
        local selection = { protocolVersion = 2, features = 1,
            slots = { { width = 8, ceiling = 255 } } }
        assert.is_true(handshake:accept(selection, "1234"))
        assert.is_true(handshake:accept({
            protocolVersion = 2, features = 1, slots = { { width = 8, ceiling = 255 } },
        }, "1234"))
        selection.slots[1].ceiling = 254
        assert.same({ false, "invalid_handshake_transition" }, { handshake:accept(selection, "1234") })
    end)

    --- The maximum-sized profile and top capability bit remain exact.
    --- @return nil
    it("validates all 32 numeric slots and the high capability bit", function()
        local profile, slots = {}, {}
        for index = 1, 32 do
            profile[index] = { minimum = 1, maximum = 48, ceiling = 2 ^ 48 - 1 }
            slots[index] = { width = 48, ceiling = 2 ^ 48 - 1 }
        end
        assert.is_true(handshake:beginRequest({
            protocolId = 0x53594E43, minimumVersion = 1, maximumVersion = 3,
            capabilities = 2 ^ 31, profile = profile,
        }))
        assert.is_true(handshake:receiveChallenge("n", "c"))
        assert.is_true(handshake:respond({ nonce = "n", cookie = "c" }))
        assert.is_true(handshake:accept({ protocolVersion = 3, features = 2 ^ 31, slots = slots }, "1234"))
    end)

    --- Profile and transcript storage are admitted before an owner is published.
    --- @return nil
    it("refuses insufficient item or byte budgets without retaining a reservation", function()
        for _, limits in ipairs({ { items = 384, bytes = 2800 }, { items = 385, bytes = 2799 } }) do
            local small = Budget:new({ limits = Limits:new(limits) })
            assert.has_error(function()
                Handshake:new({ budget = small, role = "client", protocolId = 1,
                    minimumVersion = 1, maximumVersion = 1 })
            end, "handshake_capacity_unavailable")
            assert.equals(0, small:getActiveReservations())
            assert.is_true(small:dispose().ok)
        end
    end)
end)

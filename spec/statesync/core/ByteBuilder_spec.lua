--- Qualifies nominal bounded-byte ports and their real codec implementations without widening layer imports.

local Builder = require("statesync.core.ByteBuilder")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local ByteWriter = require("statesync.codec.ByteWriter")

--- Registers role-boundary and concrete storage conformance checks.
--- @return nil
describe("ByteBuilder", function()
    local budget, writers

    --- Creates fixture-owned admission without implicit platform output.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ bytes = 1024, items = 1024 }) })
        writers = {}
    end)

    --- Retires every concrete output owner even after an assertion failure.
    --- @return nil
    after_each(function()
        for _, writer in ipairs(writers) do writer:dispose() end
        assert.is_true(budget:dispose().ok)
    end)

    --- Abstract identities and structural lookalikes must never become qualified output ports.
    --- @return nil
    it("rejects abstract instances and method-shaped nonroles", function()
        assert.is_false(pcall(Builder.new, Builder))
        assert.is_false(pcall(Builder.validate, setmetatable({}, Builder)))
        assert.is_false(pcall(Builder.validate, { writeBytes = ByteWriter.writeBytes }))
    end)

    --- Actual reserved storage must satisfy the neutral port and preserve its sticky failure contract.
    --- @return nil
    it("uses the same bounded port on both actual codec backends", function()
        for _, backend in ipairs({ "pure", "ffi" }) do
            local writer = ByteWriter:new({ budget = budget, capacity = 3, backend = backend })
            writers[#writers + 1] = writer
            assert.equals(writer, Builder.validate(writer))
            assert.is_true(writer:writeBytes("abc"))
            assert.is_false(writer:writeBytes("d"))
            assert.equals("writer_capacity", writer:getError())
            assert.is_nil(writer:finish())
            assert.is_true(writer:reset())
            assert.is_true(writer:writeBytes("a"))
            assert.is_false(writer:reject())
            assert.is_nil(writer:finish())
        end
    end)
end)

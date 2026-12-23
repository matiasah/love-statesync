--- Verifies immutable result envelopes and explicit failure codes.

local Result = require("statesync.core.Result")

--- Registers result ownership and validation scenarios.
--- @return nil
describe("Result", function()
    --- Preserves false/nil payloads without inventing terminal semantics.
    --- @return nil
    it("preserves successful payloads and failure codes", function()
        local payload = {}
        local success = Result.success(payload)
        local failure = Result.failure("busy")
        assert.is_true(success.ok)
        assert.equals(payload, success.value)
        assert.is_nil(success.error)
        assert.is_false(Result.success(false).value)
        assert.is_nil(Result.success().value)
        assert.is_false(failure.ok)
        assert.equals("busy", failure.error)
        assert.is_nil(failure.value)
        assert.is_true(success:typeOf("SyncResult"))
    end)

    --- Failure details must remain accessible without relabeling uncertain work as successful.
    --- @return nil
    it("carries explicit failure evidence without copying or coercing it", function()
        local evidence = { unknownRecords = 3 }
        local result = Result.failure("delivery_unknown", evidence)
        assert.is_false(result.ok)
        assert.equals("delivery_unknown", result.error)
        assert.equals(evidence, result.value)
        assert.is_false(Result.failure("rejected", false).value)
        evidence.result = result
        assert.equals(result, result.value.result)
    end)

    --- Prevents callers from overwriting envelope metadata.
    --- @return nil
    it("rejects assignment and malformed failure codes", function()
        local result = Result.failure("busy")
        --- Attempts to relabel failure as success.
        --- @return nil
        local function overwrite() result.ok = true end
        --- Attempts to inject unreviewed exception prose as a code.
        --- @return nil
        local function invalidCode() Result.failure("unsafe detail!") end
        assert.has_error(overwrite)
        assert.has_error(invalidCode)
        assert.is_false(result.ok)
        assert.equals("busy", result.error)
    end)

    --- Ensures caller-owned payload cycles cannot pin an otherwise unreachable result.
    --- @return nil
    it("releases unreachable payload cycles", function()
        local observed = setmetatable({}, { __mode = "v" })
        do
            local payload = {}
            local result = Result.success(payload)
            payload.result = result
            observed[1] = result
        end
        collectgarbage("collect")
        collectgarbage("collect")
        assert.is_nil(observed[1])
    end)
end)

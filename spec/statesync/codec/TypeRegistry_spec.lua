--- Exercises local named type registration, bounds and retryable accounting.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Reservation = require("statesync.core.Reservation")
local LoggerFactory = require("statesync.core.LoggerFactory")
local Format = require("statesync.codec.Format")
local Compiler = require("statesync.codec.FormatCompiler")
local Reader = require("statesync.codec.ByteReader")
local Writer = require("statesync.codec.ByteWriter")
local Registry = require("statesync.codec.TypeRegistry")
local T = require("statesync.codec.WireTypes")

--- Registers focused name, lifecycle and interoperability cases.
--- @return nil
describe("TypeRegistry", function()
    local budget, registry, success, release, derive

    --- Creates a small registry and saves the real accounting entry points.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 32, bytes = 4096 }) })
        registry = Registry:new({ budget = budget, maximumEntries = 2, maximumSignatureBytes = 256 })
        success, release = require("statesync.core.Result").success, Reservation.release
        derive = LoggerFactory.derive
    end)

    --- Restores injected methods and retires all owners after each case.
    --- @return nil
    after_each(function()
        require("statesync.core.Result").success, Reservation.release = success, release
        LoggerFactory.derive = derive
        assert.is_true(registry:dispose().ok)
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- A registered type compiles as an ordinary qualified local composition on either backend.
    --- @return nil
    it("registers independent named compositions and round-trips them", function()
        local child = T.struct({ { "x", T.uint16 }, { "visible", T.bool } })
        local registered = registry:register("Transform", child)
        assert.is_true(registered.ok)
        assert.equals(registered.value, registry:get("Transform").value)
        assert.equals(T.named("Transform", child):getSignature(), registered.value:getSignature())
        assert.equals(3, budget:getUsage("items"))
        assert.equals(256, budget:getUsage("bytes"))
        assert.equals(#"Transform" + #registered.value:getSignature(), registry:status().signatureBytes)
        for _, backend in ipairs({ "pure", "ffi" }) do
            local compiler = Compiler:new({ budget = budget })
            local codec = assert(compiler:compile(Format:new({ { "value", registered.value } })).value)
            local writer = Writer:new({ budget = budget, capacity = 3, backend = backend })
            local reader = Reader:new({ budget = budget, maximumBytes = 3 })
            assert.is_true(codec:write(writer, { x = 513, visible = true }))
            assert.equals("\1\2\1", writer:finish())
            assert.is_true(reader:reset(writer:finish()))
            assert.same({ x = 513, visible = true }, codec:readExact(reader))
            reader:dispose()
            writer:dispose()
            assert.is_true(codec:dispose().ok)
            assert.is_true(compiler:dispose().ok)
        end
        assert.is_true(registry:dispose().ok)
        assert.is_true(registered.value:validate({ x = 1, visible = true }))
    end)

    --- Duplicate, malformed and unqualified names never alter the admitted catalogue.
    --- @return nil
    it("rejects duplicate names, unqualified values and exhausted slots", function()
        assert.is_true(registry:register("One", T.bool).ok)
        assert.equals("type_name_taken", registry:register("One", T.uint8).error)
        assert.equals("invalid_named_type_name", registry:register("bad name", T.bool).error)
        local fake = setmetatable({}, { __metatable = getmetatable(T.bool) })
        assert.equals("unqualified_registry_type", registry:register("Fake", fake).error)
        assert.is_true(registry:register("Two", T.uint8).ok)
        assert.equals("type_registry_full", registry:register("Three", T.bool).error)
        assert.equals("type_name_not_found", registry:get("Missing").error)
        assert.equals(2, registry:status().count)
    end)

    --- Full byte accounting refuses registration without leaving a partial entry.
    --- @return nil
    it("refuses insufficient signature capacity without retaining an entry", function()
        assert.is_true(registry:dispose().ok)
        registry = Registry:new({ budget = budget, maximumEntries = 2, maximumSignatureBytes = 23 })
        assert.equals("type_registry_bytes_full", registry:register("Full", T.bool).error)
        assert.equals(0, registry:status().count)
        assert.equals("type_name_not_found", registry:get("Full").error)
        assert.is_true(registry:register("X", T.bool).ok)
    end)

    --- An exact byte ceiling admits a complete name and its complete named descriptor.
    --- @return nil
    it("admits a composition exactly at the signature byte ceiling", function()
        assert.is_true(registry:dispose().ok)
        registry = Registry:new({ budget = budget, maximumEntries = 1, maximumSignatureBytes = 18 })
        assert.is_true(registry:register("X", T.bool).ok)
        assert.equals(18, registry:status().signatureBytes)
    end)

    --- Invalid limits and explicit invalid loggers fail before any capacity is reserved.
    --- @return nil
    it("validates constructor bounds and explicit logger selection", function()
        local cases = {
            { maximumEntries = 0 }, { maximumEntries = 257 },
            { maximumSignatureBytes = -1 }, { maximumSignatureBytes = 1.5 },
            { maximumSignatureBytes = 16 * (65535 + 64) + 1 }, { logger = false },
        }
        for _, options in ipairs(cases) do
            options.budget = budget
            --- Attempts construction with invalid options.
            --- @return nil
            assert.has_error(function() Registry:new(options) end)
        end
        assert.equals(1, budget:getActiveReservations())
    end)

    --- Constructor rollback returns a fenced owner if its capacity release also fails.
    --- @return nil
    it("retains a failed constructor rollback for explicit cleanup", function()
        local expected = budget._nextId
        --- Rejects registry diagnostic creation.
        --- @param _parent SyncLogger Borrowed parent.
        --- @param _component string Diagnostic component.
        --- @return SyncLogger child Never returned.
        LoggerFactory.derive = function(_parent, _component) error("injected_logger_failure") end
        --- Rejects cleanup for the newly admitted registry reservation.
        --- @param owner SyncReservation Candidate reservation.
        --- @return SyncResult result Normal release for unrelated reservations.
        Reservation.release = function(owner)
            if owner._id == expected then error("injected_release_failure") end
            return release(owner)
        end
        local ok, partial = pcall(Registry.new, Registry, {
            budget = budget, maximumEntries = 1, maximumSignatureBytes = 32,
        })
        assert.is_false(ok)
        LoggerFactory.derive, Reservation.release = derive, release
        assert.equals("closing", partial:status().state)
        assert.equals(2, budget:getActiveReservations())
        assert.is_true(partial:dispose().ok)
        assert.equals(1, budget:getActiveReservations())
    end)

    --- An exception before slot commit leaves the registry unchanged and usable.
    --- @return nil
    it("does not commit an entry if result creation fails", function()
        local Result = require("statesync.core.Result")
        --- Fails result construction for a newly composed type.
        --- @param value any Candidate result payload.
        --- @return SyncResult result Normal result when the payload is not a named type.
        Result.success = function(value)
            if require("statesync.codec.WireType").isNamed(value) then error("injected_result_failure") end
            return success(value)
        end
        assert.equals("type_registry_registration_failed", registry:register("Interrupted", T.bool).error)
        Result.success = success
        assert.equals(0, registry:status().count)
        assert.equals("type_name_not_found", registry:get("Interrupted").error)
        assert.is_true(registry:register("Interrupted", T.bool).ok)
    end)

    --- Cleanup failure preserves accounting and fences all subsequent registration and lookup.
    --- @return nil
    it("retries failed entry release without reopening the registry", function()
        assert.is_true(registry:register("One", T.bool).ok)
        local capability = registry._reservation
        local failures = 1
        --- Fails the selected registry reservation once.
        --- @param owner SyncReservation Candidate reservation.
        --- @return SyncResult result Normal release after the injected failure.
        Reservation.release = function(owner)
            if rawequal(owner, capability) and failures > 0 then
                failures = failures - 1
                error("injected_release_failure")
            end
            return release(owner)
        end
        assert.equals("type_registry_disposal_failed", registry:dispose().error)
        assert.equals("closing", registry:status().state)
        assert.equals("type_registry_closed", registry:get("One").error)
        assert.equals("type_registry_closed", registry:register("Two", T.bool).error)
        assert.equals(1, budget:getActiveReservations())
        assert.is_true(registry:dispose().ok)
    end)
end)

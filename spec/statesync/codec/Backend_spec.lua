--- Exercises identical storage/ownership contracts on actual portable and FFI backends.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local ByteBackend = require("statesync.codec.backend.ByteBackend")
local PureBackend = require("statesync.codec.backend.PureBackend")
local FfiBackend = require("statesync.codec.backend.FfiBackend")
local AllocationProbe = require("spec.support.AllocationProbe")

--- @class SyncFailingByteBackend:SyncPureBackend
local FailingBackend = Class.define("SyncFailingByteBackend", PureBackend)

--- Injects a failure after admission but before storage initialization.
--- @param _self SyncFailingByteBackend Fixture, ignored.
--- @return nil
function FailingBackend._allocate(_self)
    error("injected_byte_allocation_failure")
end

for _, backendClass in ipairs({ PureBackend, FfiBackend }) do
    --- Registers shared conformance cases for one actual storage implementation.
    --- @return nil
    describe(backendClass.__type, function()
        local budget, scopes, buffers

        --- Creates and tracks one backend without hiding an unsupported implementation.
        --- @param capacity integer Reserved bytes.
        --- @param scope SyncBudget? Accounting scope; defaults to the small fixture.
        --- @return SyncByteBackend backend Open concrete backend.
        local function create(capacity, scope)
            local backend = backendClass:new({ budget = scope or budget, capacity = capacity })
            buffers[#buffers + 1] = backend
            return backend
        end

        --- Establishes a finite shared scope with room for two byte stores.
        --- @return nil
        before_each(function()
            budget = Budget:new({ limits = Limits:new({ items = 512, bytes = 512 }) })
            scopes, buffers = { budget }, {}
        end)

        --- Releases exactly fixture-owned storage and accounting handles.
        --- @return nil
        after_each(function()
            for _, backend in ipairs(buffers) do backend:dispose() end
            for _, scope in ipairs(scopes) do assert.is_true(scope:dispose().ok) end
        end)

        --- Covers every byte, zero initialization and immutable finalized snapshots.
        --- @return nil
        it("preserves all 256 byte values and independent output snapshots", function()
            local backend = create(256)
            assert.equals(string.rep("\0", 256), backend:finish(256))
            for value = 0, 255 do
                assert.is_true(backend:writeByte(value + 1, value))
                assert.equals(value, backend:readByte(value + 1))
            end
            local snapshot = backend:finish(256)
            for value = 0, 255 do assert.equals(value, snapshot:byte(value + 1)) end
            assert.is_true(backend:writeByte(1, 255))
            assert.equals(0, snapshot:byte(1))
            assert.equals(255, backend:readByte(1))
            assert.equals("", backend:finish(0))
            backend:dispose()
            assert.equals(256, #snapshot)
        end)

        --- Verifies checks precede any pointer/table access or numeric narrowing.
        --- @return nil
        it("rejects malformed positions, values and output lengths without mutation", function()
            local backend = create(4)
            assert.is_true(backend:writeByte(1, 42))
            for _, position in ipairs({ 0, -1, 5, 1.5, math.huge, 0 / 0, "1", false, {} }) do
                local value, reason = backend:readByte(position)
                assert.is_nil(value)
                assert.equals("invalid_byte_position", reason)
                local written, writeReason = backend:writeByte(position, 1)
                assert.is_false(written)
                assert.equals(reason, writeReason)
            end
            for _, value in ipairs({ -1, 256, 1.5, math.huge, 0 / 0, "1", false, {} }) do
                local written, reason = backend:writeByte(1, value)
                assert.is_false(written)
                assert.equals("invalid_byte", reason)
            end
            for _, length in ipairs({ -1, 5, 1.5, math.huge, 0 / 0, "1", false, {} }) do
                local bytes, reason = backend:finish(length)
                assert.is_nil(bytes)
                assert.equals("invalid_byte_length", reason)
            end
            assert.equals("\42\0\0\0", backend:finish(4))
        end)

        --- Ensures capacity remains charged until explicitly retired.
        --- @return nil
        it("releases capacity once and rejects all storage access after disposal", function()
            local backend = create(16)
            assert.equals(16, budget:getUsage("bytes"))
            assert.equals(16, budget:getUsage("items"))
            assert.equals("budget_in_use", budget:dispose().error)
            backend:dispose()
            backend:dispose()
            assert.equals(0, budget:getActiveReservations())
            assert.equals(0, budget:getUsage("bytes"))
            assert.equals(0, budget:getUsage("items"))
            local value, readReason = backend:readByte(1)
            assert.is_nil(value)
            assert.equals("backend_closed", readReason)
            local written, writeReason = backend:writeByte(1, 0)
            assert.is_false(written)
            assert.equals("backend_closed", writeReason)
            local bytes, finishReason = backend:finish(1)
            assert.is_nil(bytes)
            assert.equals("backend_closed", finishReason)
        end)

        --- Exercises the largest supported initialized array and its last valid position.
        --- @return nil
        it("bounds and initializes the full 262144-byte storage profile", function()
            local scope = Budget:new({ limits = Limits:new({ items = 262144, bytes = 262144 }) })
            scopes[#scopes + 1] = scope
            local backend = create(262144, scope)
            assert.equals(262144, backend:getCapacity())
            assert.equals(0, backend:readByte(262144))
            assert.is_true(backend:writeByte(262144, 255))
            local bytes = backend:finish(262144)
            assert.equals(262144, #bytes)
            assert.equals(0, bytes:byte(262143))
            assert.equals(255, bytes:byte(262144))
            assert.is_false(backend:writeByte(262145, 1))
        end)

        --- Rejects failed admission/construction without retaining any reservation.
        --- @return nil
        it("rejects unsupported capacity and rolls back a failed allocator", function()
            for _, capacity in ipairs({ 0, 0.5, 262145, 513 }) do
                --- Attempts an invalid declaration or an exhausted fixture scope.
                --- @return nil
                local function failed()
                    create(capacity)
                end
                assert.has_error(failed)
                assert.equals(0, budget:getActiveReservations())
            end
            --- Attempts construction with an explicitly failing class-owned allocator.
            --- @return nil
            local function allocationFailure()
                FailingBackend:new({ budget = budget, capacity = 16 })
            end
            assert.has_error(allocationFailure)
            assert.equals(0, budget:getActiveReservations())
            --- Rejects unimplemented role construction before reserving any storage.
            --- @return nil
            local function abstract()
                ByteBackend:new({ budget = budget, capacity = 16 })
            end
            assert.has_error(abstract)
            assert.equals(0, budget:getActiveReservations())
        end)

        --- Bounds both Lua-heap and real process memory, excluding final output allocation.
        --- @return nil
        it("keeps 10000 warmed scalar storage cycles below 4 KiB of Lua-heap growth", function()
            local backend = create(16)
            local expected = "\4\3\2\1"
            --- Mutates and reads reusable slots without producing a datagram string.
            --- @param count integer Fixed number of cycles.
            --- @return nil
            local function cycle(count)
                for _ = 1, count do
                    for index = 1, 4 do
                        local byte = expected:byte(index)
                        if not backend:writeByte(index, byte) or backend:readByte(index) ~= byte then
                            error("backend_scalar_mismatch")
                        end
                    end
                end
            end
            local ok, growth, residentDelta, peakDelta = AllocationProbe.measure(cycle, 10000, true)
            assert.is_true(ok)
            assert.is_true(growth <= 4, ("scalar byte storage grew %.3f KiB; limit 4 KiB"):format(growth))
            assert.is_true(residentDelta <= 8388608, "storage RSS grew above 8 MiB")
            assert.is_true(peakDelta <= 8388608, "storage process high-water grew above 8 MiB")
            assert.equals(expected, backend:finish(4))
            print(("%s storage probe: 10000 cycles; %.3f KiB Lua-heap growth; limit 4 KiB")
                :format(backendClass.__type, growth))
            print(("%s process memory: RSS delta %.3f KiB; reported high-water delta %.3f KiB; limits 8 MiB")
                :format(backendClass.__type, residentDelta / 1024, peakDelta / 1024))
        end)
    end)
end

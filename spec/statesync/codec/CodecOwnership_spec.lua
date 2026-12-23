--- Exercises retryable codec resource cleanup and nested constructor ownership.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local NoopLogger = require("statesync.core.NoopLogger")
local ByteReader = require("statesync.codec.ByteReader")
local ByteWriter = require("statesync.codec.ByteWriter")
local PureBackend = require("statesync.codec.backend.PureBackend")
local FfiBackend = require("statesync.codec.backend.FfiBackend")
local NativeInteger64 = require("statesync.codec.backend.NativeInteger64")

--- @class SyncCodecOwnershipLogger:SyncNoopLogger
--- @field private failComponent string? Diagnostic child selected for construction failure.
--- @field private target table? Owner used for nested retirement.
--- @field private targetComponent string? Diagnostic scope selected for reentrancy.
--- @field private nestedOk boolean? Nested retirement admission.
--- @field private nestedError string? Nested retirement failure.
--- @diagnostic disable-next-line: assign-type-mismatch
local Fault = Class.define("SyncCodecOwnershipLogger", NoopLogger)

--- @class SyncCodecReentrantBackend:SyncPureBackend
--- @field private nestedOk boolean? Nested retirement admission.
--- @field private nestedError string? Nested retirement failure.
--- @diagnostic disable-next-line: assign-type-mismatch
local ReentrantBackend = Class.define("SyncCodecReentrantBackend", PureBackend)

--- Attempts to retire storage during allocation before initializing the real slots.
--- @return nil
function ReentrantBackend:_allocate()
    ReentrantBackend.nestedOk, ReentrantBackend.nestedError = pcall(self.dispose, self)
    PureBackend._allocate(self)
end

--- Derives fixture diagnostics or fails one selected nested construction.
--- @param component string Requested child component.
--- @param context table? Additional context; defaults to none.
--- @return SyncLogger logger Dedicated fixture child.
function Fault:child(component, context)
    if component == Fault.failComponent then error("injected_codec_logger_failure") end
    return setmetatable(NoopLogger.child(self, component, context), Fault)
end

--- Attempts nested retirement from a selected owned diagnostic handle.
--- @return nil
function Fault:dispose()
    local component = Fault.targetComponent
    if Fault.target and component and self._scope:sub(-#component) == component then
        Fault.nestedOk, Fault.nestedError = pcall(Fault.target.dispose, Fault.target)
    end
    NoopLogger.dispose(self)
end

--- Registers focused codec ownership and failure-fencing cases.
--- @return nil
describe("codec nested ownership", function()
    local budget, parent, owner, release

    --- Creates finite accounting and borrowed diagnostic roots.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 4096 }) })
        parent = setmetatable(NoopLogger:new({ component = "Test" }), Fault)
        owner, release, Fault.failComponent = nil, Budget._release, nil
        Fault.target, Fault.targetComponent, Fault.nestedOk, Fault.nestedError = nil, nil, nil, nil
    end)

    --- Restores the injected accounting boundary and retires only fixture owners.
    --- @return nil
    after_each(function()
        Budget._release, Fault.failComponent, Fault.target = release, nil, nil
        if owner then owner:dispose() end
        parent:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Refuses exactly one owner-local reservation without changing any accounting.
    --- @param reservation SyncReservation Chosen active capability.
    --- @return nil
    local function refuse(reservation)
        local id = reservation._id
        --- Refuses the chosen release and delegates all other accounting.
        --- @param target SyncBudget Accounting scope.
        --- @param candidate integer Reservation identity.
        --- @return SyncResult result Explicit failure or normal release.
        Budget._release = function(target, candidate)
            if target == budget and candidate == id then return Result.failure("invalid_reservation") end
            return release(target, candidate)
        end
    end

    for _, backendClass in ipairs({ PureBackend, FfiBackend }) do
        --- Both concrete byte stores preserve refused accounting and fence storage.
        --- @return nil
        it("retains a failed " .. backendClass.__type .. " cleanup", function()
            owner = backendClass:new({ budget = budget, logger = parent, capacity = 32 })
            local reservation = owner._reservation
            refuse(reservation)
            assert.has_error(function() owner:dispose() end, "backend_disposal_failed")
            assert.is_true(reservation:isActive())
            assert.equals("backend_closed", select(2, owner:readByte(1)))
            Budget._release = release
            owner:dispose()
            assert.is_false(reservation:isActive())
        end)
    end

    --- Construction cannot return a backend whose allocation callback retired it.
    --- @return nil
    it("refuses backend retirement during concrete allocation", function()
        owner = ReentrantBackend:new({ budget = budget, logger = parent, capacity = 32 })
        assert.is_false(ReentrantBackend.nestedOk)
        assert.matches("backend_in_use", ReentrantBackend.nestedError)
        assert.is_true(owner:writeByte(1, 42))
        assert.equals(42, owner:readByte(1))
    end)

    for _, fixture in ipairs({
        { class = PureBackend, options = { capacity = 32 }, scope = "SyncPureBackend", error = "backend_in_use" },
        { class = NativeInteger64, options = {}, scope = "NativeInteger64", error = "integer64_in_use" },
        { class = ByteReader, options = { maximumBytes = 32 }, scope = "ByteReader", error = "reader_in_use" },
        { class = ByteWriter, options = { capacity = 32 }, scope = "ByteWriter", error = "writer_in_use" },
    }) do
        --- A diagnostic callback cannot reenter an owner whose cleanup is active.
        --- @return nil
        it("refuses reentrant " .. fixture.scope .. " retirement", function()
            fixture.options.budget, fixture.options.logger = budget, parent
            owner = fixture.class:new(fixture.options)
            Fault.target, Fault.targetComponent = owner, fixture.scope
            owner:dispose()
            assert.is_false(Fault.nestedOk)
            assert.matches(fixture.error, Fault.nestedError)
        end)
    end

    --- Native workspace cleanup retains accounting and refuses later scalar access.
    --- @return nil
    it("retains a failed native workspace cleanup", function()
        owner = NativeInteger64:new({ budget = budget, logger = parent })
        local reservation = owner._reservation
        refuse(reservation)
        assert.has_error(function() owner:dispose() end, "integer64_disposal_failed")
        assert.is_true(reservation:isActive())
        assert.equals("integer64_closed", select(2, owner:join(0, 0)))
        Budget._release = release
        owner:dispose()
        assert.is_false(reservation:isActive())
    end)

    --- A reader keeps its own admission while an owned native workspace cannot retire.
    --- @return nil
    it("retains nested reader workspace after a failed cleanup", function()
        owner = ByteReader:new({ budget = budget, logger = parent, maximumBytes = 32, integer64 = "cdata" })
        local reservation = owner._integer64Adapter._reservation
        refuse(reservation)
        assert.has_error(function() owner:dispose() end, "reader_disposal_failed")
        assert.is_true(reservation:isActive())
        assert.equals("reader_closed", select(2, owner:reset("x")))
        assert.equals(2, budget:getActiveReservations())
        Budget._release = release
        owner:dispose()
    end)

    --- A writer cannot drop or reuse its backend while its accounting remains charged.
    --- @return nil
    it("retains nested writer storage after a failed cleanup", function()
        owner = ByteWriter:new({ budget = budget, logger = parent, capacity = 32 })
        local reservation = owner._backend._reservation
        refuse(reservation)
        assert.has_error(function() owner:dispose() end, "writer_disposal_failed")
        assert.is_true(reservation:isActive())
        assert.equals("writer_closed", select(2, owner:reset()))
        Budget._release = release
        owner:dispose()
    end)

    --- A native writer retains both its pending workspace and independent byte backend.
    --- @return nil
    it("retains nested writer workspace after a failed cleanup", function()
        owner = ByteWriter:new({ budget = budget, logger = parent, capacity = 32, integer64 = "cdata" })
        local reservation = owner._integer64Adapter._reservation
        refuse(reservation)
        assert.has_error(function() owner:dispose() end, "writer_disposal_failed")
        assert.is_true(reservation:isActive())
        assert.equals(2, budget:getActiveReservations())
        assert.equals("writer_closed", select(2, owner:reset()))
        Budget._release = release
        owner:dispose()
    end)

    --- Reader-level accounting is retained even after successful nested retirement.
    --- @return nil
    it("retains a failed reader reservation", function()
        owner = ByteReader:new({ budget = budget, logger = parent, maximumBytes = 32 })
        local reservation = owner._reservation
        refuse(reservation)
        assert.has_error(function() owner:dispose() end, "reader_disposal_failed")
        assert.is_true(reservation:isActive())
        Budget._release = release
        owner:dispose()
    end)

    --- A failing child constructor propagates its unreleased owner to the enclosing object.
    --- @param class SyncClass Enclosing reader or writer class.
    --- @param options table Constructor options excluding fixture budget and logger.
    --- @param component string Selected child logger.
    --- @param bytes integer Child reservation size that fails release.
    --- @return nil
    local function expectNestedRollback(class, options, component, bytes)
        options.budget, options.logger = budget, parent
        Fault.failComponent = component
        --- Refuses only the selected nested reservation.
        --- @param target SyncBudget Accounting scope.
        --- @param id integer Reservation identity.
        --- @return SyncResult result Explicit failure or normal release.
        Budget._release = function(target, id)
            local amounts = target._leases[id]
            if target == budget and amounts and amounts.bytes == bytes then
                return Result.failure("invalid_reservation")
            end
            return release(target, id)
        end
        local ok, failedOwner = pcall(class.new, class, options)
        assert.is_false(ok)
        assert.is_true(Class.isInstance(failedOwner, class))
        owner = failedOwner
        assert.is_true(budget:getActiveReservations() > 0)
        Budget._release, Fault.failComponent = release, nil
        owner:dispose()
    end

    --- Failed native construction cannot orphan accounting inside a reader.
    --- @return nil
    it("retains failed native reader constructor ownership", function()
        expectNestedRollback(ByteReader, { maximumBytes = 32, integer64 = "cdata" }, "NativeInteger64", 8)
    end)

    --- Failed native construction cannot orphan accounting inside a writer.
    --- @return nil
    it("retains failed native writer constructor ownership", function()
        expectNestedRollback(ByteWriter, { capacity = 32, integer64 = "cdata" }, "NativeInteger64", 8)
    end)

    --- Failed backend construction cannot orphan its reservation inside a writer.
    --- @return nil
    it("retains failed writer backend constructor ownership", function()
        expectNestedRollback(ByteWriter, { capacity = 32 }, "SyncPureBackend", 32)
    end)

    --- The FFI backend follows the same nested rollback ownership contract.
    --- @return nil
    it("retains failed FFI writer backend constructor ownership", function()
        expectNestedRollback(ByteWriter, { capacity = 32, backend = "ffi" }, "SyncFfiBackend", 32)
    end)
end)

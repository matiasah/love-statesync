--- Verifies multidimensional ancestor admission, capability generations and disposal.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local NoopLogger = require("statesync.core.NoopLogger")

--- Registers hierarchical resource-accounting scenarios.
--- @return nil
describe("Budget", function()
    local budgets, reservations, loggers = {}, {}, {}

    --- Creates and tracks an accounting node for reverse-order teardown.
    --- @param options table Budget options.
    --- @return SyncBudget budget Tracked node.
    local function create(options)
        local budget = Budget:new(options)
        budgets[#budgets + 1] = budget
        return budget
    end

    --- Tracks a successful admission for unconditional release.
    --- @param result SyncResult Expected successful reservation admission.
    --- @return SyncReservation reservation Tracked immutable capability.
    local function admitted(result)
        assert.is_true(result.ok)
        reservations[#reservations + 1] = result.value
        return result.value
    end

    --- Releases capabilities before retiring their accounting nodes and parents.
    --- @return nil
    after_each(function()
        for _, reservation in ipairs(reservations) do assert.is_true(reservation:release().ok) end
        for index = #budgets, 1, -1 do assert.is_true(budgets[index]:dispose().ok) end
        for _, logger in ipairs(loggers) do logger:dispose() end
        budgets, reservations, loggers = {}, {}, {}
    end)

    --- Demonstrates all-or-none dimensions and sibling contention at an ancestor.
    --- @return nil
    it("reserves atomically against every dimension and ancestor", function()
        local limits = Limits:new({ bytes = 10, items = 5 })
        local root = create({ limits = limits })
        local left = create({ limits = limits, parent = root })
        local right = create({ limits = limits, parent = root })
        local first = admitted(left:reserve({ bytes = 6, items = 1 }))
        local failed = right:reserve({ bytes = 5, items = 1 })
        assert.is_false(failed.ok)
        assert.equals("capacity_exhausted", failed.error)
        assert.equals(6, root:getUsage("bytes"))
        assert.equals(1, root:getUsage("items"))
        assert.equals(0, right:getUsage("items"))
        assert.equals(1, root:getActiveReservations())
        admitted(right:reserve({ bytes = 4, items = 1 }))
        assert.equals(10, root:getUsage("bytes"))
        assert.is_true(first:release().ok)
        assert.is_true(first:release().ok)
        assert.equals(4, root:getUsage("bytes"))
        assert.equals(1, root:getActiveReservations())
    end)

    --- Ensures zero-byte accounting still consumes finite reservation metadata.
    --- @return nil
    it("caps zero-amount reservations independently of resource units", function()
        local root = create({ limits = Limits:new({ items = 0 }), maximumReservations = 2 })
        local first = admitted(root:reserve({ items = 0 }))
        admitted(root:reserve({ items = 0 }))
        assert.equals("reservation_capacity", root:reserve({ items = 0 }).error)
        assert.equals(0, root:getUsage("items"))
        first:release()
        admitted(root:reserve({ items = 0 }))
        assert.equals(2, root:getActiveReservations())
    end)

    --- Rejects malformed or unknown requests without side effects or conversion.
    --- @return nil
    it("rejects invalid requests explicitly without charging any scope", function()
        local root = create({ limits = Limits:new({ items = 10 }) })
        local values = {
            {}, { items = -1 }, { items = 0.5 }, { items = math.huge },
            { items = 0 / 0 }, { items = "1" },
            setmetatable({}, { __index = error, __pairs = error }),
        }
        for _, request in ipairs(values) do
            assert.equals("invalid_reservation", root:reserve(request).error)
        end
        assert.equals("unknown_resource", root:reserve({ missing = 1 }).error)
        assert.equals(0, root:getUsage("items"))
        assert.equals(0, root:getActiveReservations())
    end)

    --- Stops stale released tokens from releasing a newer reservation.
    --- @return nil
    it("keeps immutable capabilities isolated across later admissions", function()
        local root = create({ limits = Limits:new({ items = 2 }) })
        local old = admitted(root:reserve({ items = 1 }))
        old:release()
        local current = admitted(root:reserve({ items = 1 }))
        assert.is_false(old:isActive())
        assert.is_true(current:isActive())
        old:release()
        assert.equals(1, root:getUsage("items"))
        --- Attempts to retarget an old capability.
        --- @return nil
        local function mutate() old._id = current._id end
        assert.has_error(mutate)
    end)

    --- Injects the last legal id to test exhaustion without an impractical loop.
    --- @return nil
    it("never wraps an exhausted owner-local admission counter", function()
        local root = create({ limits = Limits:new({ items = 2 }) })
        root._nextId = 281474976710655
        admitted(root:reserve({ items = 1 }))
        assert.equals("counter_exhausted", root:reserve({ items = 1 }).error)
        assert.equals(1, root:getUsage("items"))
    end)

    --- Preserves live ownership and parent ports throughout rejected retirement.
    --- @return nil
    it("refuses disposal with live children or reservations and owns its logger", function()
        local parentLogger = NoopLogger:new({ component = "Host" })
        loggers[#loggers + 1] = parentLogger
        local limits = Limits:new({ items = 1 })
        local root = create({ limits = limits, logger = parentLogger })
        local child = create({ limits = limits, parent = root })
        local token = admitted(child:reserve({ items = 1 }))
        assert.equals("Host.Budget", root.logger:getScope())
        assert.not_equals(parentLogger, root.logger)
        assert.equals("budget_in_use", root:dispose().error)
        assert.equals("budget_in_use", child:dispose().error)
        token:release()
        assert.is_true(child:dispose().ok)
        assert.is_true(root:dispose().ok)
        assert.equals("budget_closed", root:reserve({ items = 0 }).error)
        assert.is_true(parentLogger:site({
            name = "host.still_alive", level = "info", message = "", fields = {},
        }):emit().ok)
    end)

    --- Checks the exact ancestry ceiling and validates child dimensions at construction.
    --- @return nil
    it("bounds hierarchy depth and rejects incompatible child ceilings", function()
        local limits = Limits:new({ items = 1 })
        local parent = create({ limits = limits })
        --- Attempts a child bound that its parent can never fulfill.
        --- @return nil
        local function oversized() create({ limits = Limits:new({ items = 2 }), parent = parent }) end
        assert.has_error(oversized)
        for _ = 2, 8 do parent = create({ limits = limits, parent = parent }) end
        --- Attempts the first node beyond the finite ancestry ceiling.
        --- @return nil
        local function tooDeep() create({ limits = limits, parent = parent }) end
        assert.has_error(tooDeep)
    end)
end)

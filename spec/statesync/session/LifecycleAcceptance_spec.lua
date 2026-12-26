--- Exercises reconnect, time sync, snapshots and confirmed operation requests.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Result = require("statesync.core.Result")
local TimeSync = require("statesync.session.TimeSync")
local Reconnect = require("statesync.session.Reconnect")
local SessionState = require("statesync.session.SessionState")
local OperationRequest = require("statesync.session.OperationRequest")

--- Registers focused L3 lifecycle acceptance cases.
--- @return nil
describe("L3 lifecycle acceptance", function()
    local budget

    --- Creates isolated request accounting.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 1024, bytes = 4096 }) })
    end)

    --- Retires request accounting.
    --- @return nil
    after_each(function()
        assert.is_true(budget:dispose().ok)
    end)

    --- Resume credentials use the exact credential and expire after grace.
    --- @return nil
    it("adopts, detaches and resumes a session credential", function()
        local reconnect = Reconnect:new("resume-credential-123456", 0, 5)
        assert.is_true(reconnect:detach(1))
        assert.is_false(reconnect:resume("wrong-credential", 2))
        assert.is_true(reconnect:resume("resume-credential-123456", 2))
        assert.is_false(reconnect:isUsable(3))
        assert.is_true(reconnect:dispose())
    end)

    --- Time sync smooths explicit server observations.
    --- @return nil
    it("estimates server tick from explicit observations", function()
        local sync = TimeSync:new(0)
        assert.is_true(sync:observe(10, 12, 360, 14))
        local tick = sync:getServerTick(16, 30)
        assert.equals(480, tick)
        assert.is_true(sync:dispose())
    end)

    --- State snapshots reject stale revisions and converge on newer state.
    --- @return nil
    it("rejects stale session-state snapshots", function()
        local state = SessionState:new({
            values = { name = "Ana" },
            privacy = { name = "owner" },
        })
        local revision, initial = state:getSnapshot(true)
        assert.equals(0, revision)
        assert.same({ name = "Ana" }, initial)
        assert.is_true(state:applySnapshot(1, { name = "Pat" }))
        assert.same({ name = "Pat" }, state:view(true))
        assert.is_true(state:set("name", "Mia").ok)
        assert.is_false(state:applySnapshot(0, { name = "old" }))
        assert.is_true(state:applySnapshot(3, { name = "Mia" }))
        assert.same({ name = "Mia" }, state:view(true))
    end)

    --- Operation requests coalesce and retain confirmed application receipts.
    --- @return nil
    it("coalesces and confirms operation requests", function()
        local requests = OperationRequest:new({ budget = budget,
            maximumRequests = 8, coalesce = true })
        local operation = {}
        local receiver = {}
        local submittedA = requests:submit(operation, receiver, { "hello" })
        local submittedB = requests:submit(operation, receiver, { "hello" })
        assert.is_true(submittedA.ok)
        assert.is_true(submittedB.ok)
        assert.equals(submittedA.value, submittedB.value)
        local confirmed = requests:confirm(submittedA.value, Result.success("ok"))
        assert.is_true(confirmed.ok)
        local receipt = requests:get(submittedA.value)
        assert.equals("ok", receipt.result.value)
        assert.is_true(requests:dispose())
    end)

    --- Pending requests and retained receipts share finite capacity until explicitly taken.
    --- @return nil
    it("bounds and retires local request receipts", function()
        local requests = OperationRequest:new({ budget = budget, maximumRequests = 2, coalesce = true })
        local operation, receiver = {}, {}
        local first = requests:submit(operation, receiver, { "first" }).value
        local second = requests:submit(operation, receiver, { "second" }).value
        assert.equals(first, requests:submit(operation, receiver, { "first" }).value)
        assert.equals("operation_request_overflow",
            requests:submit(operation, receiver, { "third" }).error)
        local confirmed = requests:confirm(first, Result.success("done"))
        assert.is_true(confirmed.ok)
        assert.equals("operation_request_overflow",
            requests:submit(operation, receiver, { "third" }).error)
        local taken = requests:take(first)
        assert.equals(confirmed.value, taken)
        assert.is_nil(requests:get(first))
        local missing, reason = requests:take(first)
        assert.is_nil(missing)
        assert.equals("operation_receipt_not_found", reason)
        local third = requests:submit(operation, receiver, { "third" })
        assert.is_true(third.ok)
        assert.is_true(third.value > second)
        assert.is_true(requests:dispose())
        local closed, closedReason = requests:take(first)
        assert.is_nil(closed)
        assert.equals("operation_request_closed", closedReason)
    end)
end)

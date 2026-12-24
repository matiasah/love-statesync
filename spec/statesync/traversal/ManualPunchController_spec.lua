--- Exercises manual-punch provider selection before target cancellation.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local ManualPunchController = require("statesync.traversal.ManualPunchController")

--- Registers the manual-punch provider selection test.
--- @return nil
describe("ManualPunchController", function()
    --- Provider selection is available immediately and rejects unknown models.
    --- @return nil
    it("selects a supported provider without cancelling a target", function()
        local budget = Budget:new({ limits = Limits:new({ items = 32, bytes = 1024 }) })
        local controller = ManualPunchController:new({ budget = budget, transport = {} })
        assert.equals("deterministic-local", controller:getProviderModel())
        assert.equals("qualified-real-provider", controller:setProviderModel("qualified-real-provider"))
        assert.same({ nil, "unsupported_manual_punch_provider" },
            { controller:setProviderModel("unknown") })
        assert.equals("qualified-real-provider", controller:getProviderModel())
        assert.is_true(controller:dispose())
        assert.is_true(budget:dispose().ok)
    end)
end)

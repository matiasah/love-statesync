--- Exercises the partial public facade and canonical composition-root imports.

local sync = require("statesync")

--- Registers public composition-root cases.
--- @return nil
describe("statesync facade", function()
    --- Canonical imports and the facade must use the same class identities.
    --- @return nil
    it("preserves composition-root identities across import paths", function()
        assert.equals(sync.Server, require("statesync.Server"))
        assert.equals(sync.Client, require("statesync.Client"))
        assert.equals(sync.Class, require("statesync.core.Class"))
    end)

    --- The facade exposes the existing local composition without claiming replication.
    --- @return nil
    it("creates and retires a local server and client using facade declarations", function()
        local budget = sync.Budget:new({ limits = sync.Limits:new({ items = 4096, bytes = 65536 }) })
        local schema = sync.Schema:new({ budget = budget, maximumFields = 2,
            maximumEntityClasses = 1, maximumBytes = 4096 })
        local entityClass = schema:entityClass("Example"):attribute("value", sync.types.uint8)
        assert.is_true(schema:freeze())
        local server = sync.Server:new({ budget = budget, schema = schema })
        local client = sync.Client:new({ budget = budget, schema = schema })
        assert.is_true(server:start().ok)
        local session = assert(server:join({ name = "example" }))
        local entity = assert(server.world:spawn(entityClass, { value = 7 }))
        assert.equals(7, entity:get("value"))
        assert.is_true(client:connect("client", 22122).ok)
        assert.is_true(client:join(nil, session.world).ok)
        assert.equals(server.world, client.world)
        assert.is_true(client:disconnect().ok)
        assert.is_true(client:dispose().ok)
        assert.is_true(server:stop("test").ok)
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Default composition must own and retire its implicit schema and budget.
    --- @return nil
    it("starts and retires a server with default options", function()
        local server = sync.Server:new()
        local budget = server._budget
        assert.is_true(server:start().ok)
        assert.is_true(server:stop().ok)
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget._disposed)
    end)

    --- An implicit schema is owned even when its accounting scope is borrowed.
    --- @return nil
    it("releases an implicit schema without disposing a borrowed budget", function()
        local budget = sync.Budget:new({ limits = sync.Limits:new({ items = 8192, bytes = 262144 }) })
        local server = sync.Server:new({ budget = budget })
        assert.is_true(server:stop().ok)
        assert.equals(0, budget:getActiveReservations())
        assert.is_false(budget._disposed)
        assert.is_true(budget:dispose().ok)
    end)

    --- A retained schema must remain reachable until the binding is retired.
    --- @return nil
    it("allows retrying stop after a schema binding is released", function()
        local server = sync.Server:new()
        local budget = server._budget
        local MessageBinding = require("statesync.schema.MessageBinding")
        local binding = MessageBinding:new({
            schema = server.schema, budget = budget, maximumTypeId = 15,
            maximumUnreliableBytes = 0, maximumReliableBytes = 0,
        })
        assert.equals("server_schema_disposal_failed", server:stop().error)
        assert.is_false(budget._disposed)
        binding:dispose()
        assert.is_true(server:stop().ok)
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget._disposed)
    end)

    --- Owned budget cleanup can be retried after another reservation is retired.
    --- @return nil
    it("allows retrying stop after a budget reservation is released", function()
        local server = sync.Server:new()
        local budget = server._budget
        local reservation = assert(budget:reserve({ items = 1 }).value)
        assert.is_false(server:stop().ok)
        assert.is_false(budget._disposed)
        assert.is_true(reservation:release().ok)
        assert.is_true(server:stop().ok)
        assert.is_true(budget._disposed)
    end)

    --- A failed world cleanup must not destroy the resources it may still use.
    --- @return nil
    it("preserves owned resources until world cleanup succeeds", function()
        local server = sync.Server:new()
        local world, schema, budget = server.world, server.schema, server._budget
        local dispose = world.dispose
        world.dispose = function() return false, "test_world_disposal_failed" end
        assert.equals("test_world_disposal_failed", server:stop().error)
        assert.is_false(schema._closed)
        assert.is_false(budget._disposed)
        world.dispose = dispose
        assert.is_true(server:stop().ok)
        assert.is_true(budget._disposed)
    end)

    --- Invalid configuration must not retain an implicit schema or budget.
    --- @return nil
    it("rolls back implicit resources after constructor validation fails", function()
        local nodes, reservations = sync.Budget._nodeCount, sync.Budget._reservationCount
        local ok, failure = pcall(sync.Server.new, sync.Server, { port = -1 })
        assert.is_false(ok)
        assert.matches("invalid_server_port", failure, 1, true)
        assert.equals(nodes, sync.Budget._nodeCount)
        assert.equals(reservations, sync.Budget._reservationCount)
    end)

    --- Nested world construction must release its accounting and the server's.
    --- @return nil
    it("rolls back a server when world construction exhausts a borrowed budget", function()
        local schemaBudget = sync.Budget:new({ limits = sync.Limits:new({ items = 2048, bytes = 65536 }) })
        local schema = sync.Schema:new({ budget = schemaBudget, maximumFields = 1, maximumBytes = 1024 })
        assert.is_true(schema:freeze())
        local budget = sync.Budget:new({ limits = sync.Limits:new({ items = 630, bytes = 65536 }) })
        local ok, failure = pcall(sync.Server.new, sync.Server, { budget = budget, schema = schema })
        assert.is_false(ok)
        assert.matches("operation_router_capacity_unavailable", failure, 1, true)
        assert.equals(0, budget:getActiveReservations())
        assert.is_false(schema._closed)
        assert.is_true(budget:dispose().ok)
        schema:dispose()
        assert.is_true(schemaBudget:dispose().ok)
    end)

    --- A server preserves a partially constructed child when rollback fails.
    --- @return nil
    it("returns a fenced server for retry if nested rollback fails", function()
        local schemaBudget = sync.Budget:new({ limits = sync.Limits:new({ items = 2048, bytes = 65536 }) })
        local schema = sync.Schema:new({ budget = schemaBudget, maximumFields = 1, maximumBytes = 1024 })
        assert.is_true(schema:freeze())
        local budget = sync.Budget:new({ limits = sync.Limits:new({ items = 630, bytes = 65536 }) })
        local release = budget._release
        local Result = require("statesync.core.Result")
        --- Rejects a reservation release to exercise nested rollback failure.
        --- @param _target SyncBudget Accounting owner.
        --- @param _id integer Reservation identity.
        --- @return SyncResult result Injected failure.
        budget._release = function(_target, _id) return Result.failure("injected_release_failure") end
        local ok, partial = pcall(sync.Server.new, sync.Server, { budget = budget, schema = schema })
        budget._release = release
        assert.is_false(ok)
        assert.is_true(sync.Class.isInstance(partial, sync.Server))
        assert.is_true(partial._closed)
        assert.is_true(partial:stop().ok)
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
        schema:dispose()
        assert.is_true(schemaBudget:dispose().ok)
    end)

    --- Server shutdown can retry an actual child reservation failure.
    --- @return nil
    it("retries server cleanup after a child reservation release fails", function()
        local server = sync.Server:new()
        local budget = server._budget
        local release = budget._release
        local Result = require("statesync.core.Result")
        --- Rejects a reservation release to exercise shutdown failure.
        --- @param _target SyncBudget Accounting owner.
        --- @param _id integer Reservation identity.
        --- @return SyncResult result Injected failure.
        budget._release = function(_target, _id) return Result.failure("injected_release_failure") end
        assert.equals("world_disposal_failed", server:stop().error)
        assert.is_false(budget._disposed)
        budget._release = release
        assert.is_true(server:stop().ok)
        assert.is_true(budget._disposed)
    end)

    --- Default client disposal includes its implicit network and accounting scopes.
    --- @return nil
    it("retires the default client's owned network and budget", function()
        local nodes, reservations = sync.Budget._nodeCount, sync.Budget._reservationCount
        local client = sync.Client:new()
        assert.is_true(client:dispose().ok)
        assert.equals(nodes, sync.Budget._nodeCount)
        assert.equals(reservations, sync.Budget._reservationCount)
    end)

    --- Constructor validation after network creation must release all owned resources.
    --- @return nil
    it("rolls back client resources after invalid clock configuration", function()
        local nodes, reservations = sync.Budget._nodeCount, sync.Budget._reservationCount
        local ok = pcall(sync.Client.new, sync.Client, { tickRate = -1 })
        assert.is_false(ok)
        assert.equals(nodes, sync.Budget._nodeCount)
        assert.equals(reservations, sync.Budget._reservationCount)
    end)

    --- Client rollback must expose cleanup obligations instead of losing them.
    --- @return nil
    it("returns a fenced client for retry if constructor rollback fails", function()
        local budget = sync.Budget:new({ limits = sync.Limits:new({ items = 64 }) })
        local release = budget._release
        local Result = require("statesync.core.Result")
        --- Rejects a reservation release to exercise rollback failure.
        --- @param _target SyncBudget Accounting owner.
        --- @param _id integer Reservation identity.
        --- @return SyncResult result Injected failure.
        budget._release = function(_target, _id) return Result.failure("injected_release_failure") end
        local ok, partial = pcall(sync.Client.new, sync.Client, { budget = budget })
        budget._release = release
        assert.is_false(ok)
        assert.is_true(sync.Class.isInstance(partial, sync.Client))
        assert.is_true(partial._closed)
        assert.is_true(partial:dispose().ok)
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- A borrowed network remains the caller's resource after client disposal.
    --- @return nil
    it("preserves a borrowed client network", function()
        local MemoryNetwork = require("statesync.transport.MemoryNetwork")
        local network = MemoryNetwork:new()
        local client = sync.Client:new({ network = network })
        assert.is_true(client:dispose().ok)
        assert.is_false(network._disposed)
        assert.is_true(network:dispose().ok)
    end)

    --- Failed and reentrant client cleanup do not release its network prematurely.
    --- @return nil
    it("reports and retries client cleanup failures without reentrant success", function()
        local client = sync.Client:new()
        local budget, network = client._budget, client._network
        local release = budget._release
        local Result = require("statesync.core.Result")
        local reentrant
        --- Rejects a release after attempting recursive client disposal.
        --- @param _target SyncBudget Accounting owner.
        --- @param _id integer Reservation identity.
        --- @return SyncResult result Injected failure.
        budget._release = function(_target, _id)
            reentrant = client:dispose()
            return Result.failure("injected_release_failure")
        end
        assert.equals("dispatcher_disposal_failed", client:dispose().error)
        assert.equals("client_in_use", reentrant.error)
        assert.is_false(network._disposed)
        budget._release = release
        assert.is_true(client:dispose().ok)
        assert.is_true(network._disposed)
        assert.is_true(budget._disposed)
    end)
end)

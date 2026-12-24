--- Exercises session state, group admission and negotiation primitives.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Class = require("statesync.core.Class")
local Server = require("statesync.session.Server")
local Schema = require("statesync.schema.Schema")
local GroupAuthenticator = require("statesync.session.GroupAuthenticator")

--- Registers the remaining session-branch cases.
--- @return nil
describe("Session L3 completion", function()
    local budget, schema, server

    --- Creates a standalone server fixture.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 65536 }) })
        schema = Schema:new({ budget = budget, maximumEntityClasses = 2,
            maximumServices = 2, maximumFields = 4, maximumBytes = 4096 })
        assert.is_true(schema:freeze())
        server = Server:new({ budget = budget, schema = schema,
            sessionState = { values = { name = "Ana" },
                privacy = { name = "owner" } } })
    end)

    --- Retires fixture owners.
    --- @return nil
    after_each(function()
        if not server._closed then server:stop("test") end
        schema:dispose()
        assert.is_true(budget:dispose().ok)
    end)

    --- Session state snapshots enforce owner/all privacy.
    --- @return nil
    it("creates owner-only session state views", function()
        assert.is_true(server:start().ok)
        local session = server:join({ name = "Ana" })
        assert.is_table(session.state)
        assert.same({ name = "Ana" }, session.state:view(true))
        assert.same({}, session.state:view(false))
        assert.is_true(session.state:set("name", "Ana 2").ok)
        assert.same({ name = "Ana 2" }, session.state:view(true))
    end)

    --- Group providers must be valid subclasses with an authentication override.
    --- @return nil
    it("constructs and validates a concrete group authenticator", function()
        local Group = Class.define("ConcreteGroupAuthenticator", GroupAuthenticator)
        --- Accepts a group decision.
        --- @param _self SyncGroupAuthenticator Unused receiver.
        --- @param request SyncAuthRequest Authentication request.
        --- @return SyncResult result Admission decision.
        function Group.authenticate(_self, request)
            return request:accept(request.members)
        end
        local provider = Group:new()
        assert.equals(provider, GroupAuthenticator.validate(provider))
        assert.has_error(function() GroupAuthenticator:new() end)
        server:stop("fixture_replace")
        server = Server:new({ budget = budget, schema = schema,
            groupAuthenticator = provider, maxLocalSessionsPerConnection = 2 })
        assert.is_true(server:start().ok)
        local sessions, reason = server:joinGroup({ { name = "A" }, { name = "B" } })
        assert.is_table(sessions, reason)
        assert.equals(2, #sessions)
    end)

    --- Provider exceptions are reported as stable authentication failures.
    --- @return nil
    it("isolates group authenticator exceptions", function()
        server:stop("fixture_replace")
        server = Server:new({ budget = budget, schema = schema,
            groupAuthenticator = {
                authenticateGroup = function() error("provider exception") end,
            },
            maxLocalSessionsPerConnection = 2 })
        assert.is_true(server:start().ok)
        assert.same({ nil, "group_authentication_failed" },
            { server:joinGroup({ { name = "A" } }) })
    end)

    --- Fixed groups require the opt-in authenticator and admit atomically.
    --- @return nil
    it("admits fixed multi-session groups atomically", function()
        local Group = setmetatable({
            authenticateGroup = function(_self, request)
                if #request.members == 2 then
                    return require("statesync.core.Result").success(true)
                end
                return require("statesync.core.Result").failure("group_rejected")
            end,
        }, {
            __index = GroupAuthenticator,
        })
        if not server._closed then server:stop("fixture_replace") end
        server._closed = true
        server = Server:new({ budget = budget, schema = schema,
            groupAuthenticator = Group,
            maxLocalSessionsPerConnection = 2 })
        assert.is_true(server:start().ok)
        local sessions = server:joinGroup({ { name = "A" }, { name = "B" } })
        assert.equals(2, #sessions)
        server:kick(sessions[1].peer, "test")
        assert.is_false(sessions[1].peer:isConnected())
        assert.is_true(sessions[2]:isOpen())
    end)
end)

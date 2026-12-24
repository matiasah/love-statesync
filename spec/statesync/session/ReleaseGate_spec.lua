--- Exercises the standalone L3 release-gate contracts in one focused fixture.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Class = require("statesync.core.Class")
local T = require("statesync.codec.WireTypes")
local Schema = require("statesync.schema.Schema")
local Server = require("statesync.session.Server")
local Authenticator = require("statesync.session.Authenticator")
local GroupAuthenticator = require("statesync.session.GroupAuthenticator")
local SessionStateClass = require("statesync.session.SessionStateClass")
local SessionStateInitializer = require("statesync.session.SessionStateInitializer")

--- Registers the standalone L3 release-gate acceptance cases.
--- @return nil
describe("L3 release gate", function()
    local budget, schema, server

    --- Creates a complete standalone fixture.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 4096, bytes = 65536 }) })
        schema = Schema:new({ budget = budget, maximumMessages = 16,
            maximumFields = 16, maximumComponents = 8, maximumEntityClasses = 8,
            maximumServices = 8, maximumEvents = 8, maximumBytes = 8192,
            poolSize = 8 })
        local chat = schema:service("Chat")
        chat:operation("send")
            :runsOn("server")
            :param("text", T.string(1, 64))
            :returns(T.string(1, 64))
            :coalesce("text")
            :overflow("drop")
        schema:entityClass("Player")
            :attribute("health", T.uint16, { default = 100 })
        assert.is_true(schema:freeze())
    end)

    --- Retires fixture owners.
    --- @return nil
    after_each(function()
        if server and not server._closed then server:stop("test") end
        if schema and not schema._closed then schema:dispose() end
        assert.is_true(budget:dispose().ok)
    end)

    --- Authenticator and session-state interfaces admit one complete session.
    --- @return nil
    it("uses injected authenticator and session-state providers", function()
        local GameAuth = Class.define("ReleaseGameAuth", Authenticator)
        --- Accepts the fixture identity.
        --- @param _self SyncAuthenticator Unused receiver.
        --- @param request SyncAuthRequest Authentication request.
        --- @return SyncResult result Admission decision.
        function GameAuth.authenticate(_self, request)
            return request:accept({
                name = request.credentials.name or "guest",
                identityKey = "release-key",
            })
        end
        local stateClass = SessionStateClass:new("ReleaseState")
        stateClass:attribute("name", T.string(1, 64), {
            default = "Ana",
            audience = "owner",
        })
        local Initializer = Class.define("ReleaseStateInitializer", SessionStateInitializer)
        --- Initializes the fixture state.
        --- @param _self SyncSessionStateInitializer Unused receiver.
        --- @param request SyncAuthRequest Initialization request.
        --- @return SyncResult result Initialization decision.
        function Initializer.initialize(_self, request)
            return request:accept({ name = "Mia" })
        end
        server = Server:new({
            budget = budget,
            schema = schema,
            authenticator = GameAuth:new(),
            sessionStateClass = stateClass,
            sessionStateInitializer = Initializer:new(),
            worlds = {
                { name = "lobby" },
                { name = "match" },
            },
            defaultWorld = "match",
        })
        assert.is_true(server:start().ok)
        local session = server:join({ name = "Ana" })
        assert.is_table(session)
        assert.equals("match", session.world.name)
        assert.same({ name = "Mia" }, session.state:view(true))
        assert.is_true(session:enableReconnect("release-resume-credential", 0, 5))
        assert.is_true(session:detach(1))
        assert.is_true(session:resume("release-resume-credential", 2))
    end)

    --- Fixed groups and the legacy bridge remain atomic and isolated.
    --- @return nil
    it("adopts fixed groups through the provider interface", function()
        local GameGroup = setmetatable({
            authenticateGroup = function(_self, request)
                if #request.members == 2 then
                    return request:accept({ { name = "A" }, { name = "B" } })
                end
                return request:reject("invalid_group")
            end,
        }, {
            __index = GroupAuthenticator,
        })
        server = Server:new({
            budget = budget,
            schema = schema,
            groupAuthenticator = GameGroup,
            maxLocalSessionsPerConnection = 2,
        })
        assert.is_true(server:start().ok)
        local sessions, groupReason = server:joinGroup({ { name = "A" }, { name = "B" } })
        assert.is_table(sessions, groupReason)
        assert.equals(2, #sessions)
        assert.is_true(server:kick(sessions[1].peer, "revoked"))
        assert.is_false(sessions[1]:isOpen())
        assert.is_true(sessions[2]:isOpen())
    end)

    --- Operation declarations preserve confirmed result and overflow metadata.
    --- @return nil
    it("declares confirmed results, coalesce and overflow", function()
        local chat = schema:getService("Chat")
        local operation = chat:getOperation(1)
        local format, coalesceKey, overflow = operation:getDeliveryPolicy()
        assert.is_table(format)
        assert.equals("text", coalesceKey)
        assert.equals("drop", overflow)
    end)

    --- World/basic-root and atomic lifetimes remain bounded.
    --- @return nil
    it("provisions the basic root and commits atomic state", function()
        server = Server:new({
            budget = budget,
            schema = schema,
            worlds = { { name = "default" } },
        })
        assert.is_true(server:start().ok)
        assert.equals("default", server.world.name)
        assert.equals("BasicStiWorldEntity", server.world.worldEntity.name)
        local playerClass = schema:getEntityClass("Player")
        assert.is_table(playerClass)
        local entity = server.world:spawn(playerClass)
        assert.is_true(entity ~= nil)
        local committed = server.world:atomic({
            execute = function(_command, scope)
                assert.is_true(scope:set(entity, "health", 50))
                assert.equals(100, entity:get("health"))
                return true
            end,
        })
        assert.is_true(committed.ok)
        assert.equals(50, entity:get("health"))
    end)
end)

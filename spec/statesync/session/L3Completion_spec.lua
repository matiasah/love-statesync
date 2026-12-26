--- Exercises session state, group admission and negotiation primitives.

local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local Class = require("statesync.core.Class")
local Server = require("statesync.Server")
local Schema = require("statesync.schema.Schema")
local GroupAuthenticator = require("statesync.session.GroupAuthenticator")
local Authenticator = require("statesync.session.Authenticator")
local Result = require("statesync.core.Result")
local SessionStateClass = require("statesync.session.SessionStateClass")
local SessionStateInitializer = require("statesync.session.SessionStateInitializer")
local T = require("statesync.codec.WireTypes")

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
        --- @class ConcreteGroupAuthenticator:SyncGroupAuthenticator
        --- @diagnostic disable-next-line: assign-type-mismatch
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
                --- Raises an exception for the fixture.
                --- @return SyncResult result Unreachable.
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
            --- Accepts a two-member fixture group.
            --- @param _self SyncGroupAuthenticator Unused receiver.
            --- @param request SyncAuthRequest Authentication request.
            --- @return SyncResult result Admission decision.
            authenticateGroup = function(_self, request)
                if #request.members == 2 then
                    return request:accept(request.members)
                end
                return request:reject("group_rejected")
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

    --- Group admission uses the identities established by the group provider.
    --- @return nil
    it("uses verified group identities rather than requested credentials", function()
        --- @class VerifiedGroupAuthenticator:SyncGroupAuthenticator
        --- @diagnostic disable-next-line: assign-type-mismatch
        local Group = Class.define("VerifiedGroupAuthenticator", GroupAuthenticator)
        --- Accepts server-verified identities.
        --- @param _self SyncGroupAuthenticator Unused receiver.
        --- @param request SyncAuthRequest Authentication request.
        --- @return SyncResult result Accepted identities.
        function Group.authenticate(_self, request)
            return request:accept({ { name = "verified-a" }, { name = "verified-b" } })
        end
        server:stop("fixture_replace")
        server = Server:new({ budget = budget, schema = schema,
            groupAuthenticator = Group:new(), maxLocalSessionsPerConnection = 2 })
        assert.is_true(server:start().ok)
        local sessions = assert(server:joinGroup({ { name = "claim-a" }, { name = "claim-b" } }))
        assert.equals("verified-a", sessions[1].peer.identity.name)
        assert.equals("verified-b", sessions[2].peer.identity.name)
    end)

    --- A success-shaped return without an accepted decision does not admit a group.
    --- @return nil
    it("rejects a group without an accepted authentication decision", function()
        --- @class UndecidedGroupAuthenticator:SyncGroupAuthenticator
        --- @diagnostic disable-next-line: assign-type-mismatch
        local Group = Class.define("UndecidedGroupAuthenticator", GroupAuthenticator)
        --- Returns success without deciding the request.
        --- @param _self SyncGroupAuthenticator Unused receiver.
        --- @param _request SyncAuthRequest Authentication request.
        --- @return SyncResult result Unrelated success.
        function Group.authenticate(_self, _request)
            return Result.success(true)
        end
        server:stop("fixture_replace")
        server = Server:new({ budget = budget, schema = schema,
            groupAuthenticator = Group:new(), maxLocalSessionsPerConnection = 2 })
        assert.is_true(server:start().ok)
        local sessions, reason = server:joinGroup({ { name = "claim" } })
        assert.is_nil(sessions)
        assert.equals("group_authentication_failed", reason)
        assert.equals(0, #server:peersSnapshot())
    end)

    --- Group inputs must be a dense array before the provider runs.
    --- @return nil
    it("rejects extra group request entries", function()
        --- @class StrictGroupRequestAuthenticator:SyncGroupAuthenticator
        --- @diagnostic disable-next-line: assign-type-mismatch
        local Group = Class.define("StrictGroupRequestAuthenticator", GroupAuthenticator)
        --- Accepts the requested group.
        --- @param _self SyncGroupAuthenticator Unused receiver.
        --- @param request SyncAuthRequest Authentication request.
        --- @return SyncResult result Accepted identities.
        function Group.authenticate(_self, request)
            return request:accept(request.members)
        end
        server:stop("fixture_replace")
        server = Server:new({ budget = budget, schema = schema,
            groupAuthenticator = Group:new(), maxLocalSessionsPerConnection = 2 })
        assert.is_true(server:start().ok)
        local sessions, reason = server:joinGroup({ { name = "a" }, extra = { name = "b" } })
        assert.is_nil(sessions)
        assert.equals("invalid_group_request", reason)
        assert.equals(0, #server:peersSnapshot())
    end)

    --- Later provider calls cannot alter another member's captured identity.
    --- @return nil
    it("captures verified group identities before individual authentication", function()
        local second = { name = "verified-b" }
        --- @class CapturedGroupAuthenticator:SyncGroupAuthenticator
        --- @diagnostic disable-next-line: assign-type-mismatch
        local Group = Class.define("CapturedGroupAuthenticator", GroupAuthenticator)
        --- Returns verified identities.
        --- @param _self SyncGroupAuthenticator Unused receiver.
        --- @param request SyncAuthRequest Authentication request.
        --- @return SyncResult result Accepted identities.
        function Group.authenticate(_self, request)
            return request:accept({ { name = "verified-a" }, second })
        end
        --- @class CapturedSingleAuthenticator:SyncAuthenticator
        --- @diagnostic disable-next-line: assign-type-mismatch
        local Single = Class.define("CapturedSingleAuthenticator", Authenticator)
        --- Accepts each identity while mutating the provider's original record.
        --- @param _self SyncAuthenticator Unused receiver.
        --- @param request SyncAuthRequest Authentication request.
        --- @return SyncResult result Accepted identity.
        function Single.authenticate(_self, request)
            if request.credentials.name == "verified-a" then second.name = "changed" end
            return request:accept(request.credentials)
        end
        server:stop("fixture_replace")
        server = Server:new({ budget = budget, schema = schema,
            groupAuthenticator = Group:new(), authenticator = Single:new(),
            maxLocalSessionsPerConnection = 2 })
        assert.is_true(server:start().ok)
        local sessions = assert(server:joinGroup({ { name = "claim-a" }, { name = "claim-b" } }))
        assert.equals("verified-b", sessions[2].peer.identity.name)
    end)

    --- Mismatched identity counts are rejected before any member is admitted.
    --- @return nil
    it("rejects an incomplete verified group", function()
        --- @class IncompleteGroupAuthenticator:SyncGroupAuthenticator
        --- @diagnostic disable-next-line: assign-type-mismatch
        local Group = Class.define("IncompleteGroupAuthenticator", GroupAuthenticator)
        --- Accepts fewer identities than requested.
        --- @param _self SyncGroupAuthenticator Unused receiver.
        --- @param request SyncAuthRequest Authentication request.
        --- @return SyncResult result Incomplete decision.
        function Group.authenticate(_self, request)
            return request:accept({ { name = "only-one" } })
        end
        server:stop("fixture_replace")
        server = Server:new({ budget = budget, schema = schema,
            groupAuthenticator = Group:new(), maxLocalSessionsPerConnection = 2 })
        assert.is_true(server:start().ok)
        local sessions, reason = server:joinGroup({ { name = "a" }, { name = "b" } })
        assert.is_nil(sessions)
        assert.equals("invalid_group_identity", reason)
        assert.equals(0, #server:peersSnapshot())
    end)

    --- A later admission failure restores all peer slots.
    --- @return nil
    it("releases capacity after a group member is rejected", function()
        local observed
        --- @class RollbackGroupAuthenticator:SyncGroupAuthenticator
        --- @diagnostic disable-next-line: assign-type-mismatch
        local Group = Class.define("RollbackGroupAuthenticator", GroupAuthenticator)
        --- Accepts the requested group.
        --- @param _self SyncGroupAuthenticator Unused receiver.
        --- @param request SyncAuthRequest Authentication request.
        --- @return SyncResult result Accepted identities.
        function Group.authenticate(_self, request)
            return request:accept(request.members)
        end
        --- @class RollbackSingleAuthenticator:SyncAuthenticator
        --- @diagnostic disable-next-line: assign-type-mismatch
        local Single = Class.define("RollbackSingleAuthenticator", Authenticator)
        --- Rejects the named fixture identity.
        --- @param _self SyncAuthenticator Unused receiver.
        --- @param request SyncAuthRequest Authentication request.
        --- @return SyncResult result Admission decision.
        function Single.authenticate(_self, request)
            if request.credentials.name == "reject" then
                observed = server:peersSnapshot()
                return request:reject("auth")
            end
            return request:accept(request.credentials)
        end
        server:stop("fixture_replace")
        server = Server:new({ budget = budget, schema = schema,
            groupAuthenticator = Group:new(), authenticator = Single:new(),
            maxLocalSessionsPerConnection = 2, maximumPeers = 3 })
        assert.is_true(server:start().ok)
        local existing = assert(server:join({ name = "existing" }))
        local sessions, reason = server:joinGroup({ { name = "first" }, { name = "reject" } })
        assert.is_nil(sessions)
        assert.equals("group_admission_failed", reason)
        assert.same({ existing.peer }, observed)
        assert.same({ existing.peer }, server:peersSnapshot())
        local later = assert(server:join({ name = "later-a" }))
        assert.equals(existing.peer.id + 1, later.peer.id)
        assert.is_not_nil(server:join({ name = "later-b" }))
    end)

    --- Initializer rejection prevents the entire group from being published.
    --- @return nil
    it("rejects a group when a session-state initializer rejects", function()
        --- @class InitializerGroupAuthenticator:SyncGroupAuthenticator
        --- @diagnostic disable-next-line: assign-type-mismatch
        local Group = Class.define("InitializerGroupAuthenticator", GroupAuthenticator)
        --- Accepts the requested group.
        --- @param _self SyncGroupAuthenticator Unused receiver.
        --- @param request SyncAuthRequest Authentication request.
        --- @return SyncResult result Accepted identities.
        function Group.authenticate(_self, request)
            return request:accept(request.members)
        end
        --- @class RejectingSessionInitializer:SyncSessionStateInitializer
        --- @diagnostic disable-next-line: assign-type-mismatch
        local Initializer = Class.define("RejectingSessionInitializer", SessionStateInitializer)
        --- Rejects one member's initial state.
        --- @param _self SyncSessionStateInitializer Unused receiver.
        --- @param request SyncAuthRequest Initial state request.
        --- @return SyncResult result Initialization decision.
        function Initializer.initialize(_self, request)
            if request.credentials.name == "reject" then return request:reject("state_denied") end
            return request:accept({ name = request.credentials.name })
        end
        local stateClass = SessionStateClass:new("GroupInitialState")
        stateClass:attribute("name", T.string(1, 32), { default = "default", audience = "owner" })
        server:stop("fixture_replace")
        server = Server:new({ budget = budget, schema = schema,
            groupAuthenticator = Group:new(), sessionStateClass = stateClass,
            sessionStateInitializer = Initializer:new(), maxLocalSessionsPerConnection = 2,
            maximumPeers = 2 })
        assert.is_true(server:start().ok)
        local sessions, reason = server:joinGroup({ { name = "first" }, { name = "reject" } })
        assert.is_nil(sessions)
        assert.equals("group_admission_failed", reason)
        assert.equals(0, #server:peersSnapshot())
        local session = assert(server:join({ name = "later" }))
        assert.equals(1, session.peer.id)
        assert.same({ name = "later" }, session.state:view(true))
    end)

    --- Initializer exceptions cannot silently admit a default-valued session.
    --- @return nil
    it("reports a session-state initializer exception", function()
        --- @class RaisingSessionInitializer:SyncSessionStateInitializer
        --- @diagnostic disable-next-line: assign-type-mismatch
        local Initializer = Class.define("RaisingSessionInitializer", SessionStateInitializer)
        --- Raises a fixture exception.
        --- @param _self SyncSessionStateInitializer Unused receiver.
        --- @param _request SyncAuthRequest Initial state request.
        --- @return SyncResult result Unreachable.
        function Initializer.initialize(_self, _request)
            error("initializer failure")
        end
        local stateClass = SessionStateClass:new("FailedInitialState")
        stateClass:attribute("name", T.string(1, 32), { default = "default", audience = "owner" })
        server:stop("fixture_replace")
        server = Server:new({ budget = budget, schema = schema,
            sessionStateClass = stateClass, sessionStateInitializer = Initializer:new() })
        assert.is_true(server:start().ok)
        local session, reason = server:join({ name = "a" })
        assert.is_nil(session)
        assert.equals("session_state_initializer_failed", reason)
        assert.equals(0, #server:peersSnapshot())
    end)

    --- Pending initialization does not admit a default-valued session.
    --- @return nil
    it("reports pending session-state initialization", function()
        --- @class PendingSessionInitializer:SyncSessionStateInitializer
        --- @diagnostic disable-next-line: assign-type-mismatch
        local Initializer = Class.define("PendingSessionInitializer", SessionStateInitializer)
        --- Defers initial state.
        --- @param _self SyncSessionStateInitializer Unused receiver.
        --- @param request SyncAuthRequest Initial state request.
        --- @return SyncResult result Pending decision.
        function Initializer.initialize(_self, request)
            return request:defer()
        end
        local stateClass = SessionStateClass:new("PendingInitialState")
        stateClass:attribute("name", T.string(1, 32), { default = "default", audience = "owner" })
        server:stop("fixture_replace")
        server = Server:new({ budget = budget, schema = schema,
            sessionStateClass = stateClass, sessionStateInitializer = Initializer:new() })
        assert.is_true(server:start().ok)
        local session, reason = server:join({ name = "a" })
        assert.is_nil(session)
        assert.equals("session_state_initializer_pending", reason)
        assert.equals(0, #server:peersSnapshot())
    end)

    --- A malformed identity returned by an individual provider is refused cleanly.
    --- @return nil
    it("rejects malformed individual authentication identities", function()
        --- @class InvalidIdentityAuthenticator:SyncAuthenticator
        --- @diagnostic disable-next-line: assign-type-mismatch
        local Single = Class.define("InvalidIdentityAuthenticator", Authenticator)
        --- Returns an array instead of an identity record.
        --- @param _self SyncAuthenticator Unused receiver.
        --- @param request SyncAuthRequest Authentication request.
        --- @return SyncResult result Malformed identity.
        function Single.authenticate(_self, request)
            return request:accept({ "invalid" })
        end
        server:stop("fixture_replace")
        server = Server:new({ budget = budget, schema = schema, authenticator = Single:new() })
        assert.is_true(server:start().ok)
        local invalid, invalidReason = server:join("not-a-record")
        assert.is_nil(invalid)
        assert.equals("invalid_peer_identity", invalidReason)
        local session, reason = server:join({ name = "a" })
        assert.is_nil(session)
        assert.equals("invalid_peer_identity", reason)
        assert.equals(0, #server:peersSnapshot())
    end)

    --- Capacity is checked again after provider callbacks can admit another peer.
    --- @return nil
    it("rechecks peer capacity before publishing a group", function()
        local outside
        --- @class ReentrantGroupAuthenticator:SyncGroupAuthenticator
        --- @diagnostic disable-next-line: assign-type-mismatch
        local Group = Class.define("ReentrantGroupAuthenticator", GroupAuthenticator)
        --- Accepts the requested group.
        --- @param _self SyncGroupAuthenticator Unused receiver.
        --- @param request SyncAuthRequest Authentication request.
        --- @return SyncResult result Accepted identities.
        function Group.authenticate(_self, request)
            return request:accept(request.members)
        end
        --- @class ReentrantSingleAuthenticator:SyncAuthenticator
        --- @diagnostic disable-next-line: assign-type-mismatch
        local Single = Class.define("ReentrantSingleAuthenticator", Authenticator)
        --- Admits an independent peer during one member's preparation.
        --- @param _self SyncAuthenticator Unused receiver.
        --- @param request SyncAuthRequest Authentication request.
        --- @return SyncResult result Accepted identity.
        function Single.authenticate(_self, request)
            if request.credentials.name == "first" then
                outside = assert(server:join({ name = "outside" }))
            end
            return request:accept(request.credentials)
        end
        server:stop("fixture_replace")
        server = Server:new({ budget = budget, schema = schema,
            groupAuthenticator = Group:new(), authenticator = Single:new(),
            maxLocalSessionsPerConnection = 2, maximumPeers = 2 })
        assert.is_true(server:start().ok)
        local sessions, reason = server:joinGroup({ { name = "first" }, { name = "second" } })
        assert.is_nil(sessions)
        assert.equals("peer_capacity", reason)
        assert.same({ outside.peer }, server:peersSnapshot())
    end)

    --- Shutdown during group authentication stops later provider calls.
    --- @return nil
    it("does not prepare group members after shutdown", function()
        local singleCalls = 0
        --- @class ShutdownGroupAuthenticator:SyncGroupAuthenticator
        --- @diagnostic disable-next-line: assign-type-mismatch
        local Group = Class.define("ShutdownGroupAuthenticator", GroupAuthenticator)
        --- Stops the server before accepting the fixture group.
        --- @param _self SyncGroupAuthenticator Unused receiver.
        --- @param request SyncAuthRequest Authentication request.
        --- @return SyncResult result Accepted identities.
        function Group.authenticate(_self, request)
            assert.is_true(server:stop("provider_shutdown").ok)
            return request:accept(request.members)
        end
        --- @class ShutdownSingleAuthenticator:SyncAuthenticator
        --- @diagnostic disable-next-line: assign-type-mismatch
        local Single = Class.define("ShutdownSingleAuthenticator", Authenticator)
        --- Counts unexpected individual authentication.
        --- @param _self SyncAuthenticator Unused receiver.
        --- @param request SyncAuthRequest Authentication request.
        --- @return SyncResult result Accepted identity.
        function Single.authenticate(_self, request)
            singleCalls = singleCalls + 1
            return request:accept(request.credentials)
        end
        server:stop("fixture_replace")
        server = Server:new({ budget = budget, schema = schema,
            groupAuthenticator = Group:new(), authenticator = Single:new(),
            maxLocalSessionsPerConnection = 2 })
        assert.is_true(server:start().ok)
        local sessions, reason = server:joinGroup({ { name = "first" } })
        assert.is_nil(sessions)
        assert.equals("server_closed", reason)
        assert.equals(0, singleCalls)
    end)
end)

--- Exercises host-provided digest verification and verified remote message binding.

local Class = require("statesync.core.Class")
local Budget = require("statesync.core.Budget")
local Limits = require("statesync.core.Limits")
local ByteWriter = require("statesync.codec.ByteWriter")
local T = require("statesync.codec.WireTypes")
local Schema = require("statesync.schema.Schema")
local CatalogWriter = require("statesync.schema.MessageCatalogWriter")
local DigestProvider = require("statesync.schema.DigestProvider")
local CatalogHashVerifier = require("statesync.schema.CatalogHashVerifier")
local RemoteMessageBinding = require("statesync.schema.RemoteMessageBinding")

--- Test-only provider; finalization uses LÖVE's SHA-256 on a small in-memory fixture.
--- It is not a production nonblocking streaming provider.
--- @class TestCatalogDigest:SyncDigestProvider
--- @field private _chunks string[]? Retained fixture fragments.
--- @field private _failReset boolean Injected reset failure.
--- @field private _failUpdate boolean Injected update failure.
--- @diagnostic disable-next-line: assign-type-mismatch
local TestDigest = Class.define("TestCatalogDigest", DigestProvider)

--- Constructs the test-only SHA-256 adapter.
--- @return TestCatalogDigest provider Concrete fixture.
function TestDigest:new()
    local provider = DigestProvider.new(self)
    provider._failReset, provider._failUpdate = false, false
    return provider
end

--- Starts an empty fixture digest.
--- @return boolean started Whether initialization succeeded.
function TestDigest:begin()
    self._chunks = {}
    return true
end

--- Captures one bounded fixture slice.
--- @param bytes string Borrowed input.
--- @param offset integer One-based slice start.
--- @param length integer Slice length.
--- @return boolean accepted Whether the complete fixture slice was accepted.
function TestDigest:update(bytes, offset, length)
    if self._failUpdate then error("injected_provider_failure") end
    self._chunks[#self._chunks + 1] = bytes:sub(offset, offset + length - 1)
    return true
end

--- Computes the fixture digest using the LÖVE-provided SHA-256 implementation.
--- @return string digest Raw fixture digest.
function TestDigest:finish()
    return love.data.hash("sha256", table.concat(self._chunks))
end

--- Discards fixture fragments unless reset failure is injected.
--- @return boolean reset Whether retirement succeeded.
function TestDigest:reset()
    if self._failReset then return false end
    self._chunks = nil
    return true
end

--- Registers focused host-verification scenarios.
--- @return nil
describe("CatalogHashVerifier", function()
    local budget, provider, verifier, schema, output, encoder, binding

    --- Creates an independent accounting scope and test-only provider.
    --- @return nil
    before_each(function()
        budget = Budget:new({ limits = Limits:new({ items = 300000, bytes = 2000000 }) })
        provider = TestDigest:new()
    end)

    --- Retires all resources in dependency order.
    --- @return nil
    after_each(function()
        provider._failReset, provider._failUpdate = false, false
        if binding then binding:dispose(); binding = nil end
        if verifier then verifier:dispose(); verifier = nil end
        if encoder then encoder:dispose(); encoder = nil end
        if output then output:dispose(); output = nil end
        if schema then schema:dispose(); schema = nil end
        provider:dispose()
        assert.equals(0, budget:getActiveReservations())
        assert.is_true(budget:dispose().ok)
    end)

    --- Advances the verifier until success or failure.
    --- @param owner SyncCatalogHashVerifier Pending verifier.
    --- @return string? state Ready state or nil on failure.
    --- @return integer|string outcome Work count or stable failure.
    local function verify(owner)
        local state, outcome = "pending", 0
        local total = 0
        while state == "pending" do
            state, outcome = owner:step(1)
            total = total + 1
            assert.is_true(total < 1000)
        end
        return state, outcome
    end

    --- Creates and encodes a small catalog for staged binding tests.
    --- @param generated boolean? Include a generated event payload; defaults to false.
    --- @return string bytes Complete immutable catalog.
    local function catalog(generated)
        schema = Schema:new({ budget = budget, maximumMessages = 1, maximumFields = 1, maximumBytes = 256 })
        schema:message("Value", "reliable"):field("value", T.uint16)
        if generated then schema:event("Signal"):attribute("value", T.uint8):publishedBy("server") end
        schema:freeze()
        output = ByteWriter:new({ budget = budget, capacity = 256 })
        encoder = CatalogWriter:new({ schema = schema, writer = output, budget = budget,
            includeServiceEvents = generated })
        local state = "pending"
        while state == "pending" do state = encoder:step(1) end
        assert.equals("ready", state)
        return assert(output:finish())
    end

    --- A known SHA-256 vector is not exposed until all bounded chunks are consumed.
    --- @return nil
    it("verifies the known SHA-256 digest before exposing bytes", function()
        local expected = string.char(0xba, 0x78, 0x16, 0xbf, 0x8f, 0x01, 0xcf, 0xea,
            0x41, 0x41, 0x40, 0xde, 0x5d, 0xae, 0x22, 0x23,
            0xb0, 0x03, 0x61, 0xa3, 0x96, 0x17, 0x7a, 0x9c,
            0xb4, 0x10, 0xff, 0x61, 0xf2, 0x00, 0x15, 0xad)
        verifier = CatalogHashVerifier:new({ bytes = "abc", expectedDigest = expected, provider = provider,
            budget = budget, chunkBytes = 1 })
        assert.same({ nil, "catalog_hash_pending" }, { verifier:getBytes() })
        assert.has_error(function() provider:dispose() end, "digest_provider_in_use")
        assert.equals("ready", verify(verifier))
        assert.equals("abc", verifier:getBytes())
        assert.same({ "ready", 0 }, { verifier:step(1) })
    end)

    --- A mismatched digest and a failing provider never publish the input.
    --- @return nil
    it("fails closed on mismatch and provider errors", function()
        verifier = CatalogHashVerifier:new({ bytes = "abd", expectedDigest = love.data.hash("sha256", "abc"),
            provider = provider, budget = budget, chunkBytes = 2 })
        assert.same({ nil, "catalog_hash_mismatch" }, { verify(verifier) })
        assert.same({ nil, "catalog_hash_mismatch" }, { verifier:getBytes() })
        verifier:dispose()
        provider._failUpdate = true
        verifier = CatalogHashVerifier:new({ bytes = "abc", expectedDigest = love.data.hash("sha256", "abc"),
            provider = provider, budget = budget })
        assert.same({ nil, "catalog_hash_provider_failed" }, { verify(verifier) })
        assert.same({ nil, "catalog_hash_provider_failed" }, { verifier:getBytes() })
    end)

    --- A provider whose cleanup fails remains exclusively borrowed until retry succeeds.
    --- @return nil
    it("retains provider ownership across failed cleanup", function()
        local expected = love.data.hash("sha256", "abc")
        verifier = CatalogHashVerifier:new({ bytes = "abc", expectedDigest = expected, provider = provider,
            budget = budget })
        assert.same({ "pending", 1 }, { verifier:step(1) })
        provider._failReset = true
        assert.has_error(function() verifier:dispose() end, "catalog_hash_disposal_failed")
        assert.same({ nil, "catalog_hash_closed" }, { verifier:getBytes() })
        assert.has_error(function()
            CatalogHashVerifier:new({ bytes = "abc", expectedDigest = expected, provider = provider, budget = budget })
        end, "digest_provider_in_use")
        provider._failReset = false
        verifier:dispose()
    end)

    --- Verified input can subsequently be reconstructed and bound without local declarations.
    --- @return nil
    it("gates remote message binding on independently verified catalog bytes", function()
        local bytes = catalog()
        verifier = CatalogHashVerifier:new({ bytes = bytes, expectedDigest = love.data.hash("sha256", bytes),
            provider = provider, budget = budget, chunkBytes = 7 })
        assert.equals("ready", verify(verifier))
        binding = RemoteMessageBinding:new({ bytes = verifier:getBytes(), budget = budget, maximumTypeId = 16,
            maximumUnreliableBytes = 8, maximumReliableBytes = 8 })
        local state = "pending"
        while state == "pending" do state = binding:step(1) end
        assert.equals("ready", state)
        assert.equals(16, binding:getId("Value"))
    end)

    --- Integrated verification precedes parsing, and failed provider cleanup is retryable.
    --- @return nil
    it("verifies and cleans up before parsing or publishing a remote binding", function()
        local bytes = catalog(true)
        binding = RemoteMessageBinding:new({ bytes = bytes, expectedDigest = love.data.hash("sha256", bytes),
            digestProvider = provider, budget = budget, chunkBytes = 7, maximumTypeId = 17,
            maximumUnreliableBytes = 8, maximumReliableBytes = 8 })
        assert.same({ nil, "remote_message_binding_pending" }, { binding:getId("Value") })
        while binding._phase ~= "hash_cleanup" do
            assert.same({ "pending", 1 }, { binding:step(1) })
            assert.equals("header", binding._reader._phase)
        end
        provider._failReset = true
        assert.same({ nil, "remote_catalog_hash_cleanup_failed" }, { binding:step(1) })
        assert.equals("header", binding._reader._phase)
        assert.same({ nil, "remote_message_binding_pending" }, { binding:getId("Value") })
        assert.has_error(function() provider:dispose() end, "digest_provider_in_use")
        provider._failReset = false
        assert.same({ "pending", 1 }, { binding:step(1) })
        assert.is_false(provider._active)
        local state = "pending"
        while state == "pending" do state = assert(binding:step(1)) end
        assert.equals("ready", state)
        assert.equals(16, binding:getId("Value"))
        assert.equals(17, binding:getEventId("Signal"))
    end)

    --- Invalid digests and provider failures cannot expose or parse tentative catalog data.
    --- @return nil
    it("fences integrated binding on digest mismatch or provider failure", function()
        local bytes = catalog()
        local options = { bytes = bytes, expectedDigest = love.data.hash("sha256", "wrong"),
            digestProvider = provider, budget = budget, maximumTypeId = 16,
            maximumUnreliableBytes = 8, maximumReliableBytes = 8 }
        binding = RemoteMessageBinding:new(options)
        local state, reason = "pending", nil
        while state == "pending" do state, reason = binding:step(1) end
        assert.same({ nil, "catalog_hash_mismatch" }, { state, reason })
        assert.equals("header", binding._reader._phase)
        assert.same({ nil, "catalog_hash_mismatch" }, { binding:getId("Value") })
        binding:dispose()
        options.expectedDigest = love.data.hash("sha256", bytes)
        provider._failUpdate = true
        binding = RemoteMessageBinding:new(options)
        state = "pending"
        while state == "pending" do state, reason = binding:step(1) end
        assert.same({ nil, "catalog_hash_provider_failed" }, { state, reason })
        assert.equals("header", binding._reader._phase)
    end)

    --- Hash options must be paired rather than silently skipping requested verification.
    --- @return nil
    it("rejects incomplete integrated verification options", function()
        local bytes = catalog()
        local options = { bytes = bytes, expectedDigest = love.data.hash("sha256", bytes), budget = budget,
            maximumTypeId = 16, maximumUnreliableBytes = 8, maximumReliableBytes = 8 }
        assert.has_error(function() RemoteMessageBinding:new(options) end, "invalid_remote_catalog_hash_options")
        options.expectedDigest, options.digestProvider = nil, provider
        assert.has_error(function() RemoteMessageBinding:new(options) end, "invalid_remote_catalog_hash_options")
        options.digestProvider, options.chunkBytes = nil, 1
        assert.has_error(function() RemoteMessageBinding:new(options) end, "invalid_remote_catalog_hash_options")
    end)
end)

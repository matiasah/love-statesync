--- Verifies scoped no-output ports, declaration admission and bounded retirement.

local Class = require("statesync.core.Class")
local Logger = require("statesync.core.Logger")
local LogSite = require("statesync.core.LogSite")
local NoopLogger = require("statesync.core.NoopLogger")

--- Registers no-output diagnostic ownership scenarios.
--- @return nil
describe("NoopLogger", function()
    local owned = {}

    --- Creates and tracks a dedicated fixture handle for unconditional retirement.
    --- @param options table Logger construction options.
    --- @return SyncNoopLogger logger Tracked handle.
    local function create(options)
        local logger = NoopLogger:new(options)
        owned[#owned + 1] = logger
        return logger
    end

    --- Retires all fixture handles even after an assertion failure.
    --- @return nil
    after_each(function()
        for _, logger in ipairs(owned) do logger:dispose() end
        owned = {}
    end)

    --- Demonstrates inert admission even for objects that would throw on inspection.
    --- @return nil
    it("returns shared immutable filtered metadata without traversing values", function()
        local logger = create({ component = "Probe" })
        local site = logger:site({
            name = "probe.filtered", level = "info", message = "Work observed",
            fields = { count = { type = "number" } },
        })
        assert.equals(logger, Logger.validate(logger))
        assert.equals(site, LogSite.validate(site))
        assert.is_false(site:isEnabled())
        local values = setmetatable({}, { __index = error, __pairs = error, __tostring = error })
        local first, second = site:emit(values), site:emit()
        assert.equals(first, second)
        assert.is_true(first.ok)
        assert.equals("filtered", first.value.outcome)
        assert.equals(0, first.value.admittedRoutes)
        --- Attempts to mutate the shared outcome rather than just its envelope.
        --- @return nil
        local function mutate() first.value.outcome = "accepted" end
        assert.has_error(mutate)
    end)

    --- Checks independent handles, inherited collision detection and parent retirement.
    --- @return nil
    it("derives private scopes and lets children outlive their parent", function()
        local parent = create({ component = "Server", context = { worldId = 1 } })
        local child = parent:child("World", { zoneId = 2 })
        owned[#owned + 1] = child
        local contextual = parent:withContext({ admission = 3 })
        owned[#owned + 1] = contextual
        assert.equals("Server", parent:getScope())
        assert.equals("Server.World", child:getScope())
        assert.equals("Server", contextual:getScope())
        assert.not_equals(parent, contextual)
        --- Attempts an inherited binding overwrite.
        --- @return nil
        local function collide() child:withContext({ worldId = 2 }) end
        assert.has_error(collide)
        parent:dispose()
        local site = child:site({ name = "world.alive", level = "debug", message = "", fields = {} })
        assert.is_true(site:emit().ok)
    end)

    --- Checks copied declarations and family-local conflict detection.
    --- @return nil
    it("freezes declarations without conflating independent logger families", function()
        local logger = create({ component = "One" })
        local descriptor = {
            name = "probe.copy", level = "warn", message = "Original",
            fields = { reason = { type = "string", maxBytes = 32 } },
        }
        local site = logger:site(descriptor)
        descriptor.fields.reason.maxBytes = 64
        --- Attempts to change an already interned declaration.
        --- @return nil
        local function conflict() logger:site(descriptor) end
        assert.has_error(conflict)
        descriptor.fields.reason.maxBytes = 32
        assert.equals(site, logger:site(descriptor))
        local other = create({ component = "Two" })
        descriptor.message = "Independent"
        assert.is_not_nil(other:site(descriptor))
    end)

    --- Verifies bounded declaration input and library-only presentation selection.
    --- @return nil
    it("rejects unsafe context, malformed sites and object-level formats", function()
        --- Attempts a logger-local presentation override.
        --- @return nil
        local function format() create({ component = "Probe", format = "jsonl" }) end
        --- Attempts a raw credential binding.
        --- @return nil
        local function secret() create({ component = "Probe", context = { password = "hidden" } }) end
        --- Attempts a nonfinite scalar binding.
        --- @return nil
        local function infinite() create({ component = "Probe", context = { count = math.huge } }) end
        assert.has_error(format)
        assert.has_error(secret)
        assert.has_error(infinite)
        local logger = create({ component = "Probe" })
        --- Attempts an unbounded string declaration.
        --- @return nil
        local function unbounded()
            logger:site({ name = "probe.invalid", level = "info", message = "", fields = { reason = { type = "string" } } })
        end
        assert.has_error(unbounded)
    end)

    --- Checks the actual family descriptor threshold and retirement reclamation.
    --- @return nil
    it("caps family declarations and releases metadata after the last owner", function()
        local logger = create({ component = "Capacity" })
        for index = 1, 256 do
            logger:site({ name = "capacity.site" .. index, level = "info", message = "", fields = {} })
        end
        --- Attempts the first declaration beyond the finite family ceiling.
        --- @return nil
        local function overflow()
            logger:site({ name = "capacity.overflow", level = "info", message = "", fields = {} })
        end
        assert.has_error(overflow)
        local observer = setmetatable({ logger._registry }, { __mode = "v" })
        logger:dispose()
        collectgarbage("collect")
        collectgarbage("collect")
        assert.is_nil(observer[1])
        for index = 1, 300 do
            local transient = NoopLogger:new({ component = "Churn" })
            transient:site({ name = "churn.site" .. index, level = "info", message = "", fields = {} })
            transient:dispose()
        end
    end)

    --- Checks idempotent retirement and explicit failure instead of filtered success.
    --- @return nil
    it("fails post-disposal emissions without touching their values", function()
        local logger = create({ component = "Closed" })
        local site = logger:site({ name = "probe.closed", level = "error", message = "", fields = {} })
        logger:dispose()
        logger:dispose()
        local result = site:emit(setmetatable({}, { __index = error }))
        assert.is_false(result.ok)
        assert.equals("logging_closed", result.error)
        --- Attempts to allocate a handle after its owner's retirement.
        --- @return nil
        local function child() logger:child("Late") end
        assert.has_error(child)
    end)

    --- Rejects a missing class override before a component retains the logger.
    --- @return nil
    it("rejects incomplete or name-spoofed logger roles", function()
        local Incomplete = Class.define("SyncIncompleteLogger", Logger)
        --- Attempts to bind an inherited abstract implementation.
        --- @return nil
        local function incomplete() Logger.validate(setmetatable({}, Incomplete)) end
        local Impostor = Class.define("SyncLogger")
        --- Attempts to pass an unrelated object with the role's display name.
        --- @return nil
        local function impostor() Logger.validate(setmetatable({}, Impostor)) end
        assert.has_error(incomplete)
        assert.has_error(impostor)
    end)
end)

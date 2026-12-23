--- Verifies the class bootstrap and inherited instance inspection.

local Class = require("statesync.core.Class")

--- Registers class-bootstrap scenarios.
--- @return nil
describe("Class", function()
    --- Checks inheritance without introducing an implicit constructor.
    --- @return nil
    it("inherits methods and reports the full type chain", function()
        local Base = Class.define("SyncBase")
        local Child = Class.define("SyncChild", Base)
        local instance = setmetatable({}, Child)
        assert.equals("SyncChild", instance:type())
        assert.is_true(instance:typeOf("SyncBase"))
        assert.is_true(instance:typeOf("SyncChild"))
        assert.is_false(instance:typeOf("SyncOther"))
        assert.equals(Base, Child.super)
    end)

    --- Checks class-owned callable bindings with independent per-instance state.
    --- @return nil
    it("dispatches callable objects without per-instance function closures", function()
        --- @class SyncCallableProbe
        --- @field private _scale number Bound multiplier.
        local Callable = Class.define("SyncCallableProbe")
        --- Applies the receiving instance's bound multiplier.
        --- @param value number Input value.
        --- @return number scaled Scaled value.
        function Callable:__call(value)
            return self._scale * value
        end
        local first = setmetatable({ _scale = 2 }, Callable)
        local second = setmetatable({ _scale = 3 }, Callable)
        assert.equals(6, first(3))
        assert.equals(9, second(3))
        assert.is_true(Class.isInstance(first, Callable))
    end)

    --- Checks declaration errors before any instance exists.
    --- @return nil
    it("rejects malformed class declarations", function()
        --- Attempts an unnamed declaration.
        --- @return nil
        local function unnamed() Class.define("") end
        --- Attempts an unrelated parent table.
        --- @return nil
        local function unrelated() Class.define("SyncChild", {}) end
        assert.has_error(unnamed)
        assert.has_error(unrelated)
    end)

    --- Rejects cyclic parent declarations and bounds inspection of corrupted metadata.
    --- @return nil
    it("bounds malformed ancestry rather than looping forever", function()
        local Corrupted = Class.define("SyncCorrupted")
        Corrupted.super = Corrupted
        --- Attempts to extend a cyclic class definition.
        --- @return nil
        local function cyclic() Class.define("SyncImpossible", Corrupted) end
        assert.has_error(cyclic)
        assert.is_false(setmetatable({}, Corrupted):typeOf("SyncAbsent"))
        assert.is_false(Class.typeOf(setmetatable({}, { __metatable = false }), "SyncAbsent"))
    end)
end)

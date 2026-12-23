--- Verifies the actual test interpreter and native module ABI.

--- Registers host-runtime qualification.
--- @return nil
describe("Runtime", function()
    --- Loads the actual native modules in the selected interpreter.
    --- @return nil
    it("runs Busted inside the selected LÖVE LuaJIT host", function()
        local major, minor, revision = love.getVersion()
        assert.equals(11, major)
        assert.equals(5, minor)
        assert.equals("Lua 5.1", _VERSION)
        assert.is_table(jit)
        assert.is_table(require("lfs"))
        assert.is_table(require("system"))
        assert.is_table(require("term"))
        assert.is_table(require("socket"))
        io.stdout:write(("Runtime: LOVE %d.%d.%d; %s; %s\n"):format(
            major, minor, revision, jit.version, _VERSION))
    end)
end)

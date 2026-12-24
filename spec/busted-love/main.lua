--- Launches isolated Busted specs and propagates runtime/startup failures.

--- Reports a test-host failure without opening an interactive error screen.
--- @param message string Host failure description.
--- @return nil
function love.errorhandler(message)
    io.stderr:write("statesync test host failed: " .. tostring(message) .. "\n")
    os.exit(1)
end

--- Runs the selected specs after LÖVE initializes its runtime.
--- @param arguments string[] Selected Busted paths.
--- @return nil
function love.load(arguments)
    package.path = "spec/?.lua;spec/?/init.lua;" .. package.path
    arg = { [0] = "busted" }
    for _, path in ipairs(arguments) do
        arg[#arg + 1] = path:gsub("\\", "/")
    end
    if os.getenv("STATESYNC_TEST_VERBOSE") == "1" then
        arg[#arg + 1] = "--output=TAP"
        arg[#arg + 1] = "--verbose"
    end
    if #arguments == 0 then
        arg[1] = "spec/statesync"
        arg[2] = "spec/love"
    end
    if os.getenv("STATESYNC_RUNNER_PROBE") == "StartupFailure" then
        error("intentional runner startup failure")
    end
    if os.getenv("STATESYNC_RUNNER_PROBE") == "TimeoutFailure" then
        return
    end
    --- Invokes Busted within the host's terminal error boundary.
    --- @return nil
    local function runTests()
        require("busted.runner")({ standalone = false })
    end
    local ok, message = pcall(runTests)
    if not ok then
        io.stderr:write("Busted failed: " .. (message and tostring(message)
            or "test failure; see the Busted report") .. "\n")
        love.event.quit(1)
        return
    end
    love.event.quit(0)
end

--- Configures a headless, uniquely isolated statesync test runtime.

--- Disables graphics and unrelated native modules before LÖVE initializes.
--- @param configuration table LÖVE configuration.
--- @return nil
function love.conf(configuration)
    configuration.identity = assert(os.getenv("STATESYNC_TEST_IDENTITY"))
    configuration.version = "11.5"
    configuration.console = true
    configuration.window = nil
    configuration.modules.window = false
    configuration.modules.graphics = false
    configuration.modules.audio = false
    configuration.modules.sound = false
    configuration.modules.physics = false
    configuration.modules.video = false
    configuration.modules.joystick = false
end

--- Configures the two-server client-driven replication showcase.

--- Configures the LÖVE window and save directory.
--- @param configuration table LÖVE application configuration.
--- @return nil
function love.conf(configuration)
    configuration.identity = "love-statesync-demo-two-servers"
    configuration.window.title = "Two servers / ten client-controlled players"
    configuration.window.width = 1100
    configuration.window.height = 850
    configuration.console = true
end

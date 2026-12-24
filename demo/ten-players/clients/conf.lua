--- Configures the ten-player UDP clients window.

--- Sets LÖVE configuration for this application.
--- @param t table LÖVE configuration.
--- @return nil
function love.conf(t)
    t.identity = "love-statesync-ten-players-clients"
    t.window.title = "love-statesync: 10 simulated clients"
    t.window.width = 960
    t.window.height = 640
    t.console = true
end

--- Configures the ten-player UDP server window.

--- Sets LÖVE configuration for this application.
--- @param t table LÖVE configuration.
--- @return nil
function love.conf(t)
    t.identity = "love-statesync-ten-players-server"
    t.window.title = "love-statesync: 10-player server"
    t.window.width = 960
    t.window.height = 640
    t.console = true
end

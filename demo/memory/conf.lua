--- Configures the in-memory demo window.

--- Sets LÖVE configuration for this application.
--- @param t table LÖVE configuration.
--- @return nil
function love.conf(t)
    t.identity = "love-statesync-demo-memory"
    t.window.title = "love-statesync in-memory demo"
    t.window.width = 960
    t.window.height = 640
    t.console = true
end

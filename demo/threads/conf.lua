--- Configures the threaded UDP demo window.

--- Sets LÖVE configuration for this application.
--- @param t table LÖVE configuration.
--- @return nil
function love.conf(t)
    t.identity = "love-statesync-demo-threads"
    t.window.title = "love-statesync threaded UDP demo"
    t.window.width = 960
    t.window.height = 640
    t.console = true
end

--- Configures the standalone UDP client demo window.

--- Sets LÖVE configuration for this application.
--- @param t table LÖVE configuration.
--- @return nil
function love.conf(t)
    t.identity = "love-statesync-demo-udp-client"
    t.window.title = "love-statesync UDP client"
    t.window.width = 960
    t.window.height = 640
    t.console = true
end

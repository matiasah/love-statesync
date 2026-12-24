--- Configures the launchable L3 terminal demo window.

function love.conf(t)
    t.identity = "love-statesync-l3-demo"
    t.window.title = "love-statesync server/client/entity demo"
    t.window.width = 960
    t.window.height = 640
    t.console = true
end

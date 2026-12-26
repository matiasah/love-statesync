--- Checks literal library imports against the documented layer graph.

local allowed = {
    core = {},
    codec = { core = true },
    telemetry = { core = true, telemetry = true },
    transport = { core = true, telemetry = true },
    connection = { core = true, telemetry = true, codec = true, transport = true },
    traversal = { core = true, telemetry = true, transport = true, connection = true, codec = true },
    schema = { core = true, codec = true },
    world = { core = true, telemetry = true, schema = true, codec = true },
    session = { core = true, telemetry = true, connection = true, transport = true, schema = true, codec = true },
    event = { core = true, telemetry = true, session = true, schema = true, codec = true },
    replication = { core = true, telemetry = true, session = true, world = true, schema = true, codec = true },
    prediction = { core = true, telemetry = true, session = true, world = true, schema = true, codec = true, replication = true },
    spatial = { core = true, world = true, schema = true, codec = true },
    physics = { core = true, telemetry = true, spatial = true, world = true, schema = true, codec = true },
    transfer = { core = true, telemetry = true, connection = true, session = true, schema = true, codec = true },
    persistence = { core = true, telemetry = true, world = true, schema = true, codec = true },
    durability = { core = true, telemetry = true, world = true, session = true, schema = true, codec = true },
    cluster = { core = true, telemetry = true, session = true, world = true, schema = true, codec = true, replication = true },
    integration = { core = true, world = true, schema = true, integration = true },
}

--- Visits every source file without loading any library module.
--- @param directory string Virtual source directory.
--- @param visitor fun(path: string) Per-file assertion callback.
--- @return nil
local function visit(directory, visitor)
    for _, name in ipairs(love.filesystem.getDirectoryItems(directory)) do
        local path = directory .. "/" .. name
        local info = assert(love.filesystem.getInfo(path))
        if info.type == "directory" then
            visit(path, visitor)
        elseif name:match("%.lua$") then
            visitor(path)
        end
    end
end

--- Registers literal-import architecture checks.
--- @return nil
describe("Layer dependencies", function()
    --- Scans source without executing forbidden modules.
    --- @return nil
    it("keeps literal imports within their owning layer", function()
        --- Validates imports in one source module.
        --- @param path string Virtual source path.
        --- @return nil
        visit("statesync", function(path)
            local source = assert(love.filesystem.read(path))
            local owner = path:match("^statesync/([^/]+)/")
            for imported in source:gmatch("require%s*%(%s*['\"]([^'\"]+)['\"]%s*%)") do
                assert.is_false(imported == "statesync.Class"
                    or imported == "statesync.session.Server"
                    or imported == "statesync.session.Client",
                    path .. " must import the canonical module instead of " .. imported)
                local dependency = imported:match("^statesync%.([^%.]+)%.")
                if dependency and dependency ~= owner and owner ~= "adapter" and owner then
                    assert.is_true(allowed[owner] and allowed[owner][dependency] == true,
                        path .. " may not require " .. imported)
                end
                local root = imported:match("^statesync%.([^%.]+)$")
                if owner and owner ~= "adapter" and (root or imported == "statesync") then
                    assert.is_true(false, path .. " may not require " .. imported)
                end
                if imported == "ffi" then
                    assert.is_truthy(path:match("^statesync/codec/backend/"), path)
                elseif imported == "socket" then
                    assert.is_true(path == "statesync/transport/UdpTransport.lua"
                        or path:match("^statesync/telemetry/exporter/") ~= nil, path)
                elseif imported == "love" then
                    assert.is_truthy(path:match("^statesync/adapter/love/"), path)
                end
            end
        end)
    end)
end)

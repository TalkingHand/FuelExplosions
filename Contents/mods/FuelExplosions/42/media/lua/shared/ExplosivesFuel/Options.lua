-- ExplosivesFuel: sandbox options (media/sandbox-options.txt), read at use time so a changed option applies at once.
Explosives = Explosives or {}
local E = Explosives

function E.opt(name, default)
    local t = SandboxVars and SandboxVars.FuelExplosions
    local v = t and t[name]
    if v == nil then return default end
    return v
end

-- every player the world change must see: on a dedicated server getSpecificPlayer() has none (those are the
-- local split-screen players), the connected ones are getOnlinePlayers()
function E.eachPlayer(fn)
    if isServer() then
        local list = getOnlinePlayers()
        if list then for i = 0, list:size() - 1 do fn(list:get(i)) end end
        return
    end
    for i = 0, getNumActivePlayers() - 1 do
        local pl = getSpecificPlayer(i)
        if pl then fn(pl) end
    end
end

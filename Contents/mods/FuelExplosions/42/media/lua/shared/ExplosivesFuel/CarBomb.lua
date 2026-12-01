-- Explosives: car bombs. A placeable vanilla bomb (CanBePlaced: remote, timer, sensor pipe bombs and other mods'
-- placeable bombs) goes into a vehicle; the vehicle's ModData keeps the bomb's numbers (ExplBomb). The bomb item
-- decides how it goes off:
--  * remote (remote control ID set): the vanilla remote "trigger" command (module 'object', 'triggerRemote')
--    also reaches OnClientCommand; vehicles in the controller's range with the same ID explode
--  * timer (ExplosionTimer > 0): armed by hand, counts down in real seconds
--  * sensor (SensorRange > 0): like the vanilla sensor trap (IsoTrap.updateVictimsInSensorRange): armed by hand,
--    waits its ExplosionTimer (5 s for V1-V3), then goes off when any visible character (zombie or player, the
--    one who armed it too) is within range on the same floor with a clear line (not Blocked / ClearThroughClosedDoor).
--    Range = SensorRange (V1 3, V2 4, V3 6) + half the vehicle's length, from the vehicle's centre (user 11-30).
-- Going off = the bomb's own vanilla blast (Explosives.blast) + the vehicle's fuel explosion at once (Fuel.explode).
-- Server / single player only for the world change (isClient() returns early).

require "ExplosivesFuel/Fuel"

local E = Explosives
local C = {}
E.CarBomb = C

local function log(msg) print("[Explosives] " .. tostring(msg)) end

-- numbers kept from the item, enough to rebuild it on removal and to blast without it
function C.statsOf(item)
    return {
        fullType = item:getFullType(),
        name = item:getDisplayName(),
        power = item:getExplosionPower(),
        range = item:getExplosionRange(),
        fireRange = item:getFireRange(),
        fireChance = item:getFireStartingChance(),
        noise = item:getNoiseRange(),
        sound = item:getExplosionSound(),
        remoteID = item:getRemoteControlID(),
        sensor = item:getSensorRange(),
        timer = item:getExplosionTimer(),
    }
end

function C.isCarBomb(item)
    return item ~= nil and instanceof(item, "HandWeapon") and item:canBePlaced()
end

function C.modeOf(b)
    if not b then return nil end
    if b.remoteID and b.remoteID > 0 then return "remote" end
    if b.sensor and b.sensor > 0 then return "sensor" end
    if b.timer and b.timer > 0 then return "timer" end
    return "remote" -- a remote bomb not yet linked to a controller (ID -1) waits for a link it can't get here
end

function C.bombOf(vehicle)
    local md = vehicle and vehicle:getModData()
    return md and md.ExplBomb or nil
end

function C.install(vehicle, item)
    local b = C.statsOf(item)
    b.armed = false
    vehicle:getModData().ExplBomb = b
    C.active[vehicle] = true
    vehicle:transmitModData()
    log("bomb installed in vehicle " .. tostring(vehicle:getId()) .. ": " .. tostring(b.fullType) .. " mode " .. C.modeOf(b))
    return b
end

-- take the bomb out again; returns a new item with the same numbers
function C.remove(vehicle)
    local b = C.bombOf(vehicle)
    if not b then return nil end
    vehicle:getModData().ExplBomb = nil
    vehicle:transmitModData()
    local item = instanceItem(b.fullType)
    if item then
        if b.remoteID and b.remoteID > 0 then item:setRemoteControlID(b.remoteID) end
        if b.timer and b.timer > 0 and item.setExplosionTimer then item:setExplosionTimer(b.timer) end
    end
    return item
end

function C.arm(vehicle)
    local b = C.bombOf(vehicle)
    if not b or b.armed then return false end
    b.armed = true
    local mode = C.modeOf(b)
    if mode == "timer" then b.goesOffAt = getTimestampMs() + b.timer * 1000 end
    if mode == "sensor" then
        b.sensesAt = getTimestampMs() + (b.timer or 0) * 1000 -- vanilla: the sensor waits ExplosionTimer first
        b.halfLen = C.halfLength(vehicle)
    end
    vehicle:transmitModData()
    log("bomb armed in vehicle " .. tostring(vehicle:getId()) .. " mode " .. C.modeOf(b))
    return true
end

C.lastDetonation = nil
function C.detonate(vehicle)
    local b = C.bombOf(vehicle)
    local sq = vehicle and vehicle:getSquare()
    if not b or not sq then return nil end
    vehicle:getModData().ExplBomb = nil
    E.blast(sq, { power = b.power, range = b.range, fireRange = b.fireRange, fireChance = b.fireChance,
        noise = b.noise, sound = b.sound })
    local id = vehicle:getId()
    local rec = E.Fuel.explode({ kind = "vehicle", obj = vehicle })
    E.Fuel.pending["v" .. id] = nil -- the bomb's blast queued its own car too (Fuel.onBlast); it just exploded
    C.lastDetonation = { vehicleId = id, bomb = b.fullType, fuel = rec }
    log("car bomb went off in vehicle " .. tostring(vehicle:getId()) .. " (" .. tostring(b.fullType) .. ")")
    return C.lastDetonation
end

-- vehicles with a bomb. getCell():getVehicles() is a java Set (no get(i) from Lua), so we keep our own list:
-- filled on install and when a vehicle with a bomb is loaded (OnSpawnVehicleEnd fires from createPhysics)
C.active = C.active or {}
function C.track(v)
    if v and C.bombOf(v) then C.active[v] = true end
end

local function eachVehicle(fn)
    for v in pairs(C.active) do
        if not C.bombOf(v) then C.active[v] = nil
        elseif v:getSquare() then fn(v) end
    end
end

-- half the vehicle's length in squares: farthest square the body covers, from the vehicle's centre
function C.halfLength(vehicle)
    local sq = vehicle:getSquare()
    if not sq then return 0 end
    local vx, vy, z = vehicle:getX(), vehicle:getY(), sq:getZ()
    local best = 0
    for x = sq:getX() - 5, sq:getX() + 5 do
        for y = sq:getY() - 5, sq:getY() + 5 do
            if vehicle:isIntersectingSquare(x, y, z) then
                local dx, dy = x + 0.5 - vx, y + 0.5 - vy
                local d = math.sqrt(dx * dx + dy * dy) + 0.5
                if d > best then best = d end
            end
        end
    end
    -- a dedicated server may have no body shape yet (MP test 12-01: 0, sensor radius 3): use the script's extents
    if best == 0 and vehicle:getScript() and vehicle:getScript():getExtents() then
        local ext = vehicle:getScript():getExtents()
        best = math.max(ext:x(), ext:z()) / 2 + 0.5
    end
    return best
end

function C.sensorRadius(b)
    return (b.sensor or 0) + (b.halfLen or 0)
end

local function clearLine(cell, x0, y0, z, x1, y1)
    if x0 == x1 and y0 == y1 then return true end
    local name = tostring(LosUtil.lineClear(cell, x0, y0, z, x1, y1, z, false))
    return name ~= "Blocked" and name ~= "ClearThroughClosedDoor"
end

-- the first visible character the sensor sees, or nil (vanilla: any non-invisible character, zombies and players)
function C.sensorVictim(vehicle, radius)
    local sq = vehicle:getSquare()
    if not sq then return nil end
    local cell = sq:getCell()
    local vx, vy, vz = vehicle:getX(), vehicle:getY(), sq:getZ()
    local r2 = radius * radius
    local function sees(c)
        if not c or c:isDead() or c:isInvisible() or math.floor(c:getZ()) ~= vz then return false end
        local dx, dy = c:getX() - vx, c:getY() - vy
        if dx * dx + dy * dy > r2 then return false end
        return clearLine(cell, sq:getX(), sq:getY(), vz, math.floor(c:getX()), math.floor(c:getY()))
    end
    local zl = cell:getZombieList()
    for i = 0, zl:size() - 1 do
        local z = zl:get(i)
        if sees(z) then return z end
    end
    local hit = nil
    E.eachPlayer(function(pl) if not hit and sees(pl) then hit = pl end end)
    return hit
end

-- remote: the vanilla trigger also reaches OnClientCommand (single player too)
function C.onRemote(player, id, range)
    if not player or not id or id <= 0 then return 0 end
    local px, py, pz = player:getX(), player:getY(), player:getZ()
    local hits = {}
    eachVehicle(function(v)
        local b = C.bombOf(v)
        if b and b.remoteID == id and math.abs(v:getX() - px) <= range and math.abs(v:getY() - py) <= range
            and math.abs(v:getZ() - pz) <= range / 2 then
            hits[#hits + 1] = v
        end
    end)
    for _, v in ipairs(hits) do C.detonate(v) end
    return #hits
end

local function onClientCommand(module, command, player, args)
    if module == "object" and command == "triggerRemote" and args then
        C.onRemote(player, tonumber(args.id), tonumber(args.range) or 0)
    end
end

local ticks = 0
function C.update()
    local now = getTimestampMs()
    local go = {}
    eachVehicle(function(v)
        local b = C.bombOf(v)
        if b and b.armed then
            local mode = C.modeOf(b)
            if mode == "timer" and b.goesOffAt and now >= b.goesOffAt then
                go[#go + 1] = v
            elseif mode == "sensor" and (not b.sensesAt or now >= b.sensesAt) and C.sensorVictim(v, C.sensorRadius(b)) then
                go[#go + 1] = v
            end
        end
    end)
    for _, v in ipairs(go) do C.detonate(v) end
end

local function onTick()
    if isClient() then return end
    ticks = ticks + 1
    if ticks % 30 ~= 0 then return end
    C.update()
end

Events.OnClientCommand.Add(onClientCommand)
Events.OnSpawnVehicleEnd.Add(function(v) if not isClient() then C.track(v) end end)
Events.OnTick.Add(onTick)

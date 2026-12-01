-- Explosives: fuel objects (vehicles, generators, gas pumps, propane barbecues, petrol drums/cans) explode when
-- fire stays on their squares.
-- Rules: _devnotes/Explosives/README.md "연료 오브젝트 규칙".
--  * watch: only objects near a square that OnNewFire reported (no fire = no cost)
--  * timer: first fire picks a target in [TIMER_MIN, TIMER_MAX] game minutes; progress runs while fire is on
--    any square the object occupies (all squares under a vehicle), falls back while not, cancels at 0
--  * blast: litres L -> radius R = sqrt(L) (cap 15), vanilla IsoTrap blast (Explosives.blast), plus N fires
--    (N ~ L) inside R; walls/doors get our structural damage through OnThrowableExplode
--  * after: vehicle -> burnt model, generator -> fuel 0, pump -> uses up to PUMP_LITRES once, rest stays
--  * fuel 0: no blast; a vehicle only turns burnt
-- Server / single player only (isClient() returns early).

require "ExplosivesFuel/Blast"

local E = Explosives
local F = {}
E.Fuel = F

F.TIMER_MIN = nil      -- game minutes; nil = 2..6 (tests set numbers)
F.TIMER_MAX = nil
F.SCAN = 4             -- cells around a new fire to look for fuel objects
F.R_MAX = 15
F.PUMP_LITRES = nil    -- one pump explosion uses at most this much; nil = sandbox PumpLitres (225)
F.PROPANE_FULL_MINUTES = 1200 -- vanilla barbecue propane tank, IsoBarbecue fuelAmountMinutes when full
F.PROPANE_FULL_LITRES = 10    -- a full barbecue propane tank explodes like 10 L of petrol (fixed, user 11-30)
F.FIRE_PER_LITRES = 5  -- one extra fire per 5 L
F.FIRES_MAX = 45
F.FIRE_ENERGY = 100
F.IDLE_DROP = 2         -- game minutes a watched object may wait for the fire to reach it

F.watch = {}           -- key -> entry
F.lastExplosion = nil

local function log(msg) print("[Explosives] " .. tostring(msg)) end
local function nowMinutes() return getGameTime():getWorldAgeHours() * 60 end
local function timerMin() return F.TIMER_MIN or 2 end
local function timerMax() return math.max(timerMin(), F.TIMER_MAX or 6) end
local function pumpLitres() return F.PUMP_LITRES or E.opt("PumpLitres", 225) end

-- ---------------------------------------------------------------- what burns
-- A fluid counts as fuel when (first match wins):
--   1. another mod registered it: Explosives.Fuel.registerFluid("ModFluidName", factor)
--   2. its fluid category is Fuel (vanilla Petrol; mods that tag their fluid as Fuel)
--   3. its name holds one of F.FUEL_WORDS (diesel, gasoline, propane, kerosene, ...; e.g. Roadworthy's RDO_Diesel
--      has no Fuel category)
-- A vehicle part counts when its container contentType holds one of F.FUEL_WORDS (vanilla GasTank "Gasoline",
-- tanker mods "Gasoline Storage" / "Propane Storage") or was registered with registerVehicleContent.
-- factor = litres of petrol one litre of it counts as (1 = same as petrol; user 11-30: diesel explodes like petrol).
F.FUEL_WORDS = { "petrol", "gasoline", "diesel", "propane", "butane", "kerosene", "ethanol", "naphtha", "fuel" }
F.fluidFactors = F.fluidFactors or {}
F.contentFactors = F.contentFactors or {}

function F.registerFluid(name, factor) F.fluidFactors[string.lower(name)] = factor or 1 end
function F.registerVehicleContent(contentType, factor) F.contentFactors[string.lower(contentType)] = factor or 1 end

local function wordFactor(name)
    local low = string.lower(name or "")
    for _, w in ipairs(F.FUEL_WORDS) do
        if string.find(low, w, 1, true) then return 1 end
    end
    return 0
end

local factorCache = {}
function F.fluidFactor(fluid)
    if not fluid then return 0 end
    local name = fluid:getFluidTypeString() or ""
    local low = string.lower(name)
    if F.fluidFactors[low] then return F.fluidFactors[low] end
    if factorCache[low] ~= nil then return factorCache[low] end
    local f = 0
    if fluid:isCategory(FluidCategory.Fuel) then f = 1 else f = wordFactor(name) end
    factorCache[low] = f
    return f
end

function F.contentFactor(contentType)
    if not contentType or contentType == "" then return 0 end
    local low = string.lower(contentType)
    if F.contentFactors[low] then return F.contentFactors[low] end
    return wordFactor(contentType)
end

-- petrol-equivalent litres of every burning fluid in a FluidContainer
local function fuelIn(fc)
    if not fc or fc:isEmpty() then return 0 end
    local sample = fc:createFluidSample()
    local total = 0
    for i = 0, sample:size() - 1 do
        local fluid = sample:getFluid(i)
        local k = F.fluidFactor(fluid)
        if k > 0 then total = total + fc:getSpecificFluidAmount(fluid) * k end
    end
    return total
end

-- take every burning fluid out of a FluidContainer
local function emptyFuel(fc)
    if not fc or fc:isEmpty() then return end
    local sample = fc:createFluidSample()
    local burn = {}
    for i = 0, sample:size() - 1 do
        local fluid = sample:getFluid(i)
        if F.fluidFactor(fluid) > 0 then burn[#burn + 1] = fluid end
    end
    for _, fluid in ipairs(burn) do fc:adjustSpecificFluidAmount(fluid, 0) end
end

local function itemFluid(it)
    return it and (it:getFluidContainer() or it:getFluidContainerFromSelfOrWorldItem())
end

-- Fuel items that are not fluids: litres of petrol a FULL item counts as, scaled by how full it is
-- (drainable uses). Vanilla propane tank = a full barbecue tank = PROPANE_FULL_LITRES. Mods:
-- Explosives.Fuel.registerItem("Module.Item", litresWhenFull).
F.itemLitres = F.itemLitres or {}
function F.registerItem(fullType, litres) F.itemLitres[fullType] = litres end

-- Bombs in a fire (vanilla never sets them off: IsoGridSquare.BurnWalls skips IsoTrap and counts no bomb items).
-- A bomb counts as litres of petrol = (its explosion radius, or fire radius)^2, so one pipe bomb alone (radius 7)
-- = 49 L explodes with its own vanilla radius. Smoke / noise bombs add no litres; their own vanilla effect goes off
-- once with the explosion. The strongest bomb's power is the lowest power of the explosion. (user 11-30)
local acc = nil -- while F.explode counts: { maxPower, specials = {HandWeapon...} }

local function bombLitres(w)
    local r = math.max(w:getExplosionPower() > 0 and w:getExplosionRange() or 0, w:getFireRange() or 0)
    return r * r
end

function F.isBomb(it)
    if not it or not instanceof(it, "HandWeapon") then return false end
    return it:getExplosionPower() > 0 or it:getFireRange() > 0 or it:getSmokeRange() > 0
        or (it:getNoiseRange() > 0 and it:canBePlaced())
end

local function noteBomb(w, weapon)
    if not acc then return end
    if w:getExplosionPower() > acc.maxPower then acc.maxPower = w:getExplosionPower() end
    if bombLitres(w) == 0 and weapon then acc.specials[#acc.specials + 1] = weapon end
end

-- petrol-equivalent litres in one item (its fluid, its drainable fuel, a bomb), bags opened
local function itemFuel(it)
    if not it then return 0 end
    local total = fuelIn(itemFluid(it))
    local full = F.itemLitres[it:getFullType()] or (it:getFullType() == "Base.PropaneTank" and F.PROPANE_FULL_LITRES) or nil
    if full then total = total + full * math.max(0, math.min(1, it:getCurrentUsesFloat())) end
    if F.isBomb(it) then
        total = total + bombLitres(it)
        noteBomb(it, it)
    end
    if instanceof(it, "InventoryContainer") then
        local inv = it:getInventory()
        local items = inv and inv:getItems()
        if items then for i = 0, items:size() - 1 do total = total + itemFuel(items:get(i)) end end
    end
    return total
end

local emptyContainer -- defined below (bags inside bags)

-- after the explosion: fuel emptied, bombs used up (returns true when the item itself must go)
local function emptyItem(it)
    if not it then return false end
    emptyFuel(itemFluid(it))
    if F.itemLitres[it:getFullType()] or it:getFullType() == "Base.PropaneTank" then it:setCurrentUsesFloat(0) end
    if instanceof(it, "InventoryContainer") and it:getInventory() then emptyContainer(it:getInventory()) end
    return F.isBomb(it)
end

local function containerFuel(cont)
    local total = 0
    local items = cont and cont:getItems()
    if items then for i = 0, items:size() - 1 do total = total + itemFuel(items:get(i)) end end
    return total
end

emptyContainer = function(cont)
    local items = cont and cont:getItems()
    if not items then return end
    local gone = {}
    for i = 0, items:size() - 1 do
        local it = items:get(i)
        if emptyItem(it) then gone[#gone + 1] = it end
    end
    for _, it in ipairs(gone) do cont:DoRemoveItem(it) end
end

-- furniture that is a fuel item standing in the world (vanilla propane tank tiles industry_03_105..115 carry
-- CustomItem = Base.PropaneTank): counts as a full item
local function furnitureLitres(o)
    local props = o:getSprite() and o:getSprite():getProperties()
    local ci = props and props:get("CustomItem")
    if not ci then return 0 end
    return F.itemLitres[ci] or (ci == "Base.PropaneTank" and F.PROPANE_FULL_LITRES) or 0
end

-- a placed bomb (IsoTrap) on the square
local function trapLitres(o)
    if not instanceof(o, "IsoTrap") then return 0 end
    local w = o:getHandWeapon()
    if not w then return 0 end
    noteBomb(w, w)
    return bombLitres(w)
end

-- everything on a square that is not a watched object itself: items on the ground, items in the square's
-- containers (shelves, crates, fridges ...; bags opened), fuel furniture, placed bombs
local function groundFuel(sq)
    local total = 0
    local wo = sq:getWorldObjects()
    for i = 0, wo:size() - 1 do total = total + itemFuel(wo:get(i):getItem()) end
    local objs = sq:getObjects()
    for i = 0, objs:size() - 1 do
        local o = objs:get(i)
        if instanceof(o, "IsoTrap") then
            total = total + trapLitres(o)
        elseif not instanceof(o, "IsoWorldInventoryObject") then
            for c = 0, o:getContainerCount() - 1 do total = total + containerFuel(o:getContainerByIndex(c)) end
            total = total + furnitureLitres(o)
        end
    end
    return total
end

local function emptyGround(sq)
    local gone = {}
    local wo = sq:getWorldObjects()
    for i = 0, wo:size() - 1 do
        if emptyItem(wo:get(i):getItem()) then gone[#gone + 1] = wo:get(i) end
    end
    local objs = sq:getObjects()
    for i = 0, objs:size() - 1 do
        local o = objs:get(i)
        if instanceof(o, "IsoTrap") then
            if o:getHandWeapon() and F.isBomb(o:getHandWeapon()) then gone[#gone + 1] = o end
        elseif not instanceof(o, "IsoWorldInventoryObject") then
            for c = 0, o:getContainerCount() - 1 do emptyContainer(o:getContainerByIndex(c)) end
            if furnitureLitres(o) > 0 then gone[#gone + 1] = o end -- the propane tank itself blew up
        end
    end
    for _, o in ipairs(gone) do sq:transmitRemoveItemFromSquare(o) end
end

-- fuel a character carries (inventory, bags, worn and held items: all in getInventory())
function F.characterFuel(c)
    if not c or not c:getInventory() then return 0 end
    return containerFuel(c:getInventory())
end

local function characterBurning(c)
    if not c or c:isDead() then return false end
    if c:isOnFire() then return true end
    local sq = c:getCurrentSquare()
    return sq ~= nil and sq:haveFire()
end

local function bbqLitres(o)
    if not o:hasPropaneTank() then return 0 end
    return o:getFuelAmount() / F.PROPANE_FULL_MINUTES * F.PROPANE_FULL_LITRES
end

-- ---------------------------------------------------------------- fuel objects

local function isPump(o)
    local sp = o and o:getSprite()
    local props = sp and sp:getProperties()
    return props and props:has("fuelAmount") or false
end

function F.isBurntScript(name)
    return name and string.find(name, "Burnt", 1, true) ~= nil
end

-- burnt script for a vehicle script: same name + "Burnt" if it exists, else the burnt car whose body length is
-- nearest (vanilla has 20 burnt models for 150+ cars)
local burntList = nil
local function burntScripts()
    if burntList then return burntList end
    burntList = {}
    local all = getScriptManager():getAllVehicleScripts()
    for i = 0, all:size() - 1 do
        local s = all:get(i)
        local n = s:getFullName()
        if F.isBurntScript(n) and s:getExtents() then
            burntList[#burntList + 1] = { name = n, len = s:getExtents():z(), lower = string.lower(n) }
        end
    end
    return burntList
end

function F.burntScriptFor(fullName)
    if not fullName or F.isBurntScript(fullName) then return nil end
    local list = burntScripts()
    local want = string.lower(fullName) .. "burnt"
    for _, b in ipairs(list) do if b.lower == want then return b.name end end
    local script = getScriptManager():getVehicle(fullName)
    local len = script and script:getExtents() and script:getExtents():z()
    if not len then return nil end
    local police = string.find(string.lower(fullName), "police", 1, true) ~= nil
    local best, bestD = nil, nil
    for _, b in ipairs(list) do
        local special = string.find(b.lower, "police", 1, true) or string.find(b.lower, "special", 1, true) or string.find(b.lower, "race", 1, true)
        if (not special) or (police and string.find(b.lower, "police", 1, true)) then
            local d = math.abs(b.len - len)
            if police and string.find(b.lower, "police", 1, true) then d = d - 1 end
            if not bestD or d < bestD then best, bestD = b.name, d end
        end
    end
    return best
end

local function eachFuelPart(v, fn)
    for i = 0, v:getPartCount() - 1 do
        local part = v:getPartByIndex(i)
        if part and part:getContainerCapacity() > 0 then
            local k = F.contentFactor(part:getContainerContentType())
            if k > 0 then fn(part, k) end
        end
    end
end

-- petrol-equivalent litres in the vehicle: its own tank and any cargo tank (tanker / propane mods)
local function vehicleLitres(v)
    local total = 0
    eachFuelPart(v, function(part, k) total = total + part:getContainerContentAmount() * k end)
    for i = 0, v:getPartCount() - 1 do
        local part = v:getPartByIndex(i)
        if part then total = total + containerFuel(part:getItemContainer()) end
    end
    return total
end

-- pump litres: vanilla rolls the stored amount only when the pump first gets power; a pump that never had power
-- has none, so we roll it the vanilla way (20000 x sandbox FuelStationGasMin..Max)
local function pumpUnits(o)
    local md = o:getModData()
    if md.fuelAmount == nil then
        local props = o:getSprite():getProperties()
        local full = tonumber(props:get("fuelAmount")) or 0
        local lo = SandboxVars and SandboxVars.FuelStationGasMin or 0
        local hi = SandboxVars and SandboxVars.FuelStationGasMax or 0.8
        if lo > hi then lo = hi end
        md.fuelAmount = math.floor(full * ZombRandFloat(lo, hi))
    end
    return o:getPipedFuelAmount()
end

-- A vanilla gas pump is one pump on two squares: tiles _12 (+ _13 one square north) and _14 (+ _15 one square
-- west), each square its own IsoObject with its own fuel. The pieces of one pump are found by the same tileset
-- with the paired index (12<->13, 14<->15) on a neighbouring square; the even piece comes first.
local NEIGHBOURS = { { 0, -1 }, { 0, 1 }, { -1, 0 }, { 1, 0 } }

function F.pumpParts(o)
    local name = o:getSprite() and o:getSprite():getName()
    if not name then return { o } end
    local set, idx = string.match(name, "^(.-)_(%d+)$") -- not "name and match(...)": that keeps one value
    idx = tonumber(idx)
    if not set or not idx then return { o } end
    local want = set .. "_" .. tostring(idx % 2 == 0 and idx + 1 or idx - 1)
    local sq = o:getSquare()
    for _, d in ipairs(NEIGHBOURS) do
        local s = sq and getCell():getGridSquare(sq:getX() + d[1], sq:getY() + d[2], sq:getZ())
        if s then
            local objs = s:getObjects()
            for i = 0, objs:size() - 1 do
                local q = objs:get(i)
                if isPump(q) and q:getSprite():getName() == want then
                    if idx % 2 == 0 then return { o, q } end
                    return { q, o }
                end
            end
        end
    end
    return { o }
end

-- ---------------------------------------------------------------- watch list

local function vehicleOnFire(v)
    local sq = v:getSquare()
    if not sq then return false end
    local cell = sq:getCell()
    local cx, cy, z = sq:getX(), sq:getY(), sq:getZ()
    for x = cx - 4, cx + 4 do
        for y = cy - 4, cy + 4 do
            local s = cell:getGridSquare(x, y, z)
            if s and s:haveFire() and v:isIntersectingSquare(x, y, z) then return true end
        end
    end
    return false
end

local function entryOnFire(e)
    if e.kind == "vehicle" then return vehicleOnFire(e.obj) end
    if e.kind == "carried" then return characterBurning(e.obj) end
    if e.kind == "ground" then return e.sq:haveFire() end
    if e.kind == "pump" then
        for _, part in ipairs(e.parts or { e.obj }) do
            local psq = part:getSquare()
            if psq and psq:haveFire() then return true end
        end
        return false
    end
    local sq = e.obj:getSquare()
    return sq ~= nil and sq:haveFire()
end

local function entryValid(e)
    if e.kind == "carried" then
        return e.obj:getCurrentSquare() ~= nil and not e.obj:isDead() and F.characterFuel(e.obj) > 0
    end
    if e.kind == "vehicle" then
        return e.obj:getSquare() ~= nil and not F.isBurntScript(e.obj:getScriptName())
    end
    if e.kind == "ground" then return groundFuel(e.sq) > 0 end
    local sq = e.obj:getSquare()
    if not sq or not sq:getObjects():contains(e.obj) then return false end
    if e.kind == "pump" then
        for _, part in ipairs(e.parts or { e.obj }) do
            if part:getModData().ExplPumpBroken then return false end
        end
        return true
    end
    if e.kind == "bbq" then return bbqLitres(e.obj) > 0 end
    if e.kind == "fluid" then return fuelIn(e.obj:getFluidContainer()) > 0 end
    return true
end

local function addEntry(key, kind, obj, sq, parts)
    if F.watch[key] then return end
    local e = { key = key, kind = kind, obj = obj, sq = sq, parts = parts, progress = 0, target = nil }
    if not entryValid(e) then return end
    F.watch[key] = e
end

function F.watchCharacter(c)
    if c and not c:isDead() and F.characterFuel(c) > 0 then addEntry("c" .. tostring(c), "carried", c) end
end

local function eachCharacter(fn)
    local zl = getCell() and getCell():getZombieList()
    if zl then for i = 0, zl:size() - 1 do fn(zl:get(i)) end end
    E.eachPlayer(fn)
end

function F.scanAround(square)
    if not square then return end
    local cell = square:getCell()
    local bx, by, z = square:getX(), square:getY(), square:getZ()
    eachCharacter(function(c)
        if math.abs(c:getX() - bx) <= F.SCAN and math.abs(c:getY() - by) <= F.SCAN and math.floor(c:getZ()) == z then
            F.watchCharacter(c)
        end
    end)
    for x = bx - F.SCAN, bx + F.SCAN do
        for y = by - F.SCAN, by + F.SCAN do
            local s = cell:getGridSquare(x, y, z)
            if s then
                local v = s:getVehicleContainer()
                if v then addEntry("v" .. v:getId(), "vehicle", v) end
                local objs = s:getObjects()
                for i = 0, objs:size() - 1 do
                    local o = objs:get(i)
                    local at = x .. "," .. y .. "," .. z
                    if instanceof(o, "IsoGenerator") then
                        addEntry("g" .. at, "generator", o)
                    elseif isPump(o) then
                        local parts = F.pumpParts(o)
                        local ps = parts[1]:getSquare()
                        addEntry("p" .. ps:getX() .. "," .. ps:getY() .. "," .. ps:getZ(), "pump", parts[1], nil, parts)
                    elseif instanceof(o, "IsoBarbecue") then
                        addEntry("b" .. at, "bbq", o)
                    elseif not instanceof(o, "IsoWorldInventoryObject") and fuelIn(o:getFluidContainer()) > 0 then
                        addEntry("f" .. at .. "#" .. i, "fluid", o)
                    end
                end
                if groundFuel(s) > 0 then
                    addEntry("i" .. x .. "," .. y .. "," .. z, "ground", nil, s)
                end
            end
        end
    end
end

-- ---------------------------------------------------------------- explosion

local function startFiresAround(square, radius, count)
    local cell = square:getCell()
    local bx, by, z = square:getX(), square:getY(), square:getZ()
    local started = 0
    for _ = 1, count * 3 do
        if started >= count then break end
        local a = ZombRandFloat(0, 6.2832)
        local r = math.sqrt(ZombRandFloat(0, 1)) * radius
        local s = cell:getGridSquare(math.floor(bx + 0.5 + math.cos(a) * r), math.floor(by + 0.5 + math.sin(a) * r), z)
        if s and s:getFloor() and not s:haveFire() then
            IsoFireManager.StartFire(cell, s, true, F.FIRE_ENERGY)
            started = started + 1
        end
    end
    return started
end

function F.radiusFor(litres)
    if litres <= 0 then return 0 end
    return math.min(F.R_MAX, math.sqrt(litres) * E.opt("FuelRadiusMultiplier", 1.0))
end

function F.powerFor(radius)
    return math.min(100, math.floor(60 + 3 * radius))
end

-- litres one explosion can use: the radius cap 15 = 225 L at multiplier 1. More than that explodes again with the
-- rest (user 11-30: "한계치만큼 연료를 빼고 다시 터지는" re-explosion), every REPEAT_MS, at most REPEAT_MAX
-- explosions; the last one takes all that is left. Gas pumps never do (one 225 L explosion, user decision).
F.REPEAT_MS = 1500
F.REPEAT_MAX = 5
F.queue = F.queue or {}

function F.capLitres()
    local m = E.opt("FuelRadiusMultiplier", 1.0)
    return (F.R_MAX / m) * (F.R_MAX / m)
end

-- one explosion of this many litres at sq; minPower = the strongest bomb in it. Returns radius, power, fires.
local function blastAt(sq, litres, minPower)
    local R = F.radiusFor(litres)
    local power = math.min(100, math.max(F.powerFor(R), minPower or 0))
    E.blast(sq, { power = power, range = math.max(1, math.floor(R + 0.5)), fireRange = 0, noise = math.floor(R * 3) })
    local n = math.min(F.FIRES_MAX, math.max(1, math.ceil(litres / F.FIRE_PER_LITRES)))
    return R, power, startFiresAround(sq, R, n)
end

local function runQueue()
    if #F.queue == 0 then return end
    local now = getTimestampMs()
    local keep = {}
    for _, q in ipairs(F.queue) do
        if now >= q.at then
            local cap = F.capLitres()
            local use = (q.left <= 1) and q.litres or math.min(q.litres, cap)
            blastAt(q.sq, use, q.minPower)
            q.litres = q.litres - use
            q.left = q.left - 1
            log(string.format("re-explosion at %d,%d,%d litres=%.1f, %.1f left", q.sq:getX(), q.sq:getY(), q.sq:getZ(), use, q.litres))
            if q.litres > 0 and q.left > 0 then
                q.at = now + F.REPEAT_MS
                keep[#keep + 1] = q
            end
        else
            keep[#keep + 1] = q
        end
    end
    F.queue = keep
end

-- put every item from the vehicle's part containers on the ground around it (user 11-30 "바닥에 떨어뜨려")
function F.dropCargo(v)
    local sq = v:getSquare()
    if not sq then return 0 end
    local cell, z = sq:getCell(), sq:getZ()
    local spots = {}
    for x = sq:getX() - 4, sq:getX() + 4 do
        for y = sq:getY() - 4, sq:getY() + 4 do
            local s = cell:getGridSquare(x, y, z)
            if s and s:getFloor() and not v:isIntersectingSquare(x, y, z) and not s:isSolid() then spots[#spots + 1] = s end
        end
    end
    if #spots == 0 then spots[1] = sq end
    local n = 0
    for i = 0, v:getPartCount() - 1 do
        local part = v:getPartByIndex(i)
        local cont = part and part:getItemContainer()
        local items = cont and cont:getItems()
        if items and items:size() > 0 then
            local list = {}
            for k = 0, items:size() - 1 do list[#list + 1] = items:get(k) end
            for _, it in ipairs(list) do
                cont:DoRemoveItem(it)
                local s = spots[ZombRand(#spots) + 1]
                s:AddWorldInventoryItem(it, ZombRandFloat(0.1, 0.9), ZombRandFloat(0.1, 0.9), 0)
                n = n + 1
            end
        end
    end
    if n > 0 then log("dropped " .. n .. " items from vehicle " .. tostring(v:getId())) end
    return n
end

local function burnVehicle(v)
    local name = v:getScriptName()
    local burnt = F.burntScriptFor(name)
    eachFuelPart(v, function(part) part:setContainerContentAmount(0) end)
    for i = 0, v:getPartCount() - 1 do
        local part = v:getPartByIndex(i)
        if part then emptyContainer(part:getItemContainer()) end
    end
    if not burnt then log("no burnt model for " .. tostring(name)); return nil end
    F.dropCargo(v) -- burnt models have no parts: the trunk, seats and glove box would vanish with their items
    if isServer() then
        -- a dedicated server cannot swap the model in place: scriptReloaded() calls Bullet.removeVehicle, which the
        -- server's physics library lacks (UnsatisfiedLinkError, MP test 12-01). Replace the car with a burnt one.
        local sq = v:getSquare()
        local ax, ay, az = v:getAngleX(), v:getAngleY(), v:getAngleZ()
        local dir = v:getDir()
        v:permanentlyRemove()
        local nv = sq and addVehicleDebug(burnt, dir, 0, sq)
        if not nv then log("could not place " .. burnt); return nil end
        nv:setAngles(ax, ay, az)
        for i = 0, nv:getPartCount() - 1 do
            local part = nv:getPartByIndex(i)
            if part and part:getItemContainer() then part:getItemContainer():removeAllItems() end
        end
        return burnt
    end
    v:setScriptName(burnt)
    v:setSkinIndex(0)
    v:transmitSkinIndex()
    v:scriptReloaded()
    return burnt
end

-- explode one fuel object now (also used by car bombs later). Returns a record.
function F.explode(e)
    local obj = e.obj
    local sq = e.sq or (e.kind == "carried" and obj:getCurrentSquare()) or obj:getSquare()
    if not sq then return nil end
    acc = { maxPower = 0, specials = {} }
    local litres = 0
    if e.kind == "carried" then
        litres = F.characterFuel(obj)
        -- empty it now: the blast may kill the character and move its inventory onto the corpse
        emptyContainer(obj:getInventory())
    elseif e.kind == "vehicle" then
        litres = vehicleLitres(obj)
    elseif e.kind == "generator" then
        litres = obj:getFuel()
    elseif e.kind == "pump" then
        e.parts = e.parts or F.pumpParts(obj)
        local units = 0
        for _, part in ipairs(e.parts) do units = units + math.max(0, pumpUnits(part)) end
        litres = math.min(pumpLitres(), units)
    elseif e.kind == "bbq" then
        litres = bbqLitres(obj)
    elseif e.kind == "fluid" then
        litres = fuelIn(obj:getFluidContainer())
    elseif e.kind == "ground" then
        litres = groundFuel(sq)
    end
    local found = acc
    acc = nil
    local rec = { kind = e.kind, x = sq:getX(), y = sq:getY(), z = sq:getZ(), litres = litres, radius = 0, fires = 0, blasts = 0 }
    if litres > 0 then
        local cap = F.capLitres()
        local first = litres
        if e.kind ~= "pump" and litres > cap then first = cap end
        rec.radius, rec.power, rec.fires = blastAt(sq, first, found.maxPower)
        rec.blasts = 1
        local rest = litres - first
        if rest > 0 then
            local more = math.min(F.REPEAT_MAX - 1, math.ceil(rest / cap))
            rec.blasts = 1 + more
            F.queue[#F.queue + 1] = { sq = sq, litres = rest, left = more, minPower = found.maxPower, at = getTimestampMs() + F.REPEAT_MS }
        end
    end
    -- smoke / noise bombs in the pile: their own vanilla effect, once each kind
    local seen = {}
    for _, w in ipairs(found.specials) do
        local t = w:getFullType()
        if not seen[t] then
            seen[t] = true
            local trap = IsoTrap.new(w, sq:getCell(), sq)
            trap:triggerExplosion()
        end
    end
    if e.kind == "carried" then
        -- already emptied before the blast
    elseif e.kind == "vehicle" then
        rec.burnt = burnVehicle(obj)
    elseif e.kind == "generator" then
        obj:setFuel(0)
        obj:setActivated(false)
    elseif e.kind == "pump" and litres > 0 then
        -- the explosion's litres come out of the pieces in turn; every piece is broken and keeps its rest
        local take = math.floor(litres)
        for _, part in ipairs(e.parts) do
            local have = math.max(0, part:getPipedFuelAmount())
            local used = math.min(have, take)
            take = take - used
            F.breakPump(part, have - used)
        end
    elseif e.kind == "bbq" then
        obj:setFuelAmount(0)
        obj:removePropaneTank()
    elseif e.kind == "fluid" then
        emptyFuel(obj:getFluidContainer())
    elseif e.kind == "ground" then
        emptyGround(sq)
    end
    log(string.format("fuel %s at %d,%d,%d litres=%.1f R=%.1f power=%s fires=%d blasts=%d %s", rec.kind, rec.x, rec.y, rec.z,
        rec.litres, rec.radius, tostring(rec.power or "-"), rec.fires, rec.blasts, rec.burnt and ("burnt=" .. rec.burnt) or ""))
    F.lastExplosion = rec
    return rec
end

-- ---------------------------------------------------------------- broken pump
-- A pump that exploded keeps the rest of its fuel in ModData (ExplPumpStored) and shows 0 to vanilla, so vanilla
-- (and other mods) cannot pump from it; a dark tint (custom colour) marks it. Repair (ExplRepairPump action) gives the fuel back.
F.BROKEN_TINT = { 0.30, 0.27, 0.25 }
F.DIRTY_OBJECT_MODIFY = 256 -- FBORenderChunk.DIRTY_OBJECT_MODIFY (42.22.2)

-- The tint is a custom colour. In multiplayer the server tells every client to tint the object itself: vanilla's
-- transmitCustomColorToClients (CustomColorPacket, 42.22.2) writes the floor as an int and reads it back as a byte,
-- so the index and colour arrive shifted (MP test 12-01: the pump stayed light on the client). Clients also tint
-- broken pumps when their square loads (ModData ExplPumpBroken comes with the object).
local function tint(obj, broken)
    local t = broken and F.BROKEN_TINT or { 1, 1, 1 }
    obj:setCustomColor(ColorInfo.new(t[1], t[2], t[3], 1))
    obj:invalidateRenderChunkLevel(F.DIRTY_OBJECT_MODIFY)
end

local function tellClients(obj, broken)
    if not isServer() then return end
    local sq = obj:getSquare()
    if not sq then return end
    sendServerCommand("Explosives", "pumpLook", { x = sq:getX(), y = sq:getY(), z = sq:getZ(),
        sprite = obj:getSprite() and obj:getSprite():getName() or "", broken = broken })
end

function F.applyBrokenLook(obj)
    tint(obj, true)
    tellClients(obj, true)
end

function F.clearBrokenLook(obj)
    tint(obj, false)
    tellClients(obj, false)
end

if isClient() then
    Events.OnServerCommand.Add(function(module, command, args)
        if module ~= "Explosives" or command ~= "pumpLook" or not args then return end
        local sq = getCell():getGridSquare(args.x, args.y, args.z)
        if not sq then return end
        local objs = sq:getObjects()
        for i = 0, objs:size() - 1 do
            local o = objs:get(i)
            if o:getSprite() and o:getSprite():getName() == args.sprite then tint(o, args.broken == true) end
        end
    end)
    Events.LoadGridsquare.Add(function(sq)
        local objs = sq:getObjects()
        for i = 0, objs:size() - 1 do
            local o = objs:get(i)
            if o:hasModData() and o:getModData().ExplPumpBroken == true then tint(o, true) end
        end
    end)
end

function F.breakPump(obj, keep)
    local md = obj:getModData()
    md.ExplPumpBroken = true
    md.ExplPumpStored = keep
    obj:setPipedFuelAmount(0)
    F.applyBrokenLook(obj)
    obj:transmitModData()
end

function F.isBrokenPump(obj)
    return obj ~= nil and isPump(obj) and obj:getModData().ExplPumpBroken == true
end

-- repair the whole pump (both squares)
function F.repairPump(obj)
    local any = false
    for _, part in ipairs(F.pumpParts(obj)) do
        if F.repairPumpPart(part) then any = true end
    end
    return any
end

function F.repairPumpPart(obj)
    local md = obj:getModData()
    if not md.ExplPumpBroken then return false end
    local keep = md.ExplPumpStored or 0
    md.ExplPumpBroken = nil
    md.ExplPumpStored = nil
    obj:setPipedFuelAmount(keep)
    F.clearBrokenLook(obj)
    obj:transmitModData()
    log("pump repaired, fuel back " .. tostring(keep))
    return true
end

-- a burning square can change its objects' look: put the broken look back
local function onGridBurnt(sq)
    if isClient() or not sq then return end
    local objs = sq:getObjects()
    for i = 0, objs:size() - 1 do
        local o = objs:get(i)
        if F.isBrokenPump(o) then F.applyBrokenLook(o) end
    end
end

-- ---------------------------------------------------------------- tick

local lastMin = nil
local tickCount = 0
function F.update()
    local now = nowMinutes()
    local dt = lastMin and (now - lastMin) or 0
    lastMin = now
    if dt <= 0 then return end
    local done = {}
    for key, e in pairs(F.watch) do
        if not entryValid(e) then
            done[#done + 1] = key
        elseif entryOnFire(e) then
            if not e.target then e.target = ZombRandFloat(timerMin(), timerMax()) end
            e.progress = e.progress + dt
            if e.progress >= e.target then
                done[#done + 1] = key
                F.explode(e)
            end
        else
            if e.target then
                e.progress = e.progress - dt
                if e.progress <= 0 then done[#done + 1] = key end
            else
                -- never on fire yet: keep it a while (the fire may not have reached its squares)
                e.idle = (e.idle or 0) + dt
                if e.idle > F.IDLE_DROP then done[#done + 1] = key end
            end
        end
    end
    for _, key in ipairs(done) do F.watch[key] = nil end
end

local function onTick()
    if isClient() then return end
    runQueue()
    tickCount = tickCount + 1
    if tickCount % 60 == 0 then
        eachCharacter(function(c) if c:isOnFire() then F.watchCharacter(c) end end)
    end
    if tickCount % 10 ~= 0 then return end
    local any = false
    for _ in pairs(F.watch) do any = true; break end -- Kahlua has no next()
    if not any then lastMin = nil; return end
    F.update()
end

local function onNewFire(fire)
    if isClient() then return end
    if fire then F.scanAround(fire:getSquare()) end
end

Events.OnNewFire.Add(onNewFire)
Events.OnGridBurnt.Add(onGridBurnt)
Events.OnTick.Add(onTick)

-- Explosives: context menus.
--  * vehicle (outside): install a placeable bomb from the inventory, remove it, arm a timer/sensor bomb
--    (wraps ISVehicleMenu.FillMenuOutsideVehicle, client/Vehicles/ISUI/ISVehicleMenu.lua:596; original always called)
--  * gas pump broken by an explosion: info line and "repair" (OnFillWorldObjectContextMenu)
require "ExplosivesFuel/TimedActions/ExplActions"

local E = Explosives
E.Menu = E.Menu or {}
local M = E.Menu

local function txt(key, ...) return getText("IGUI_Explosives_" .. key, ...) end

local function placeableBombs(playerObj)
    local list = {}
    local items = playerObj:getInventory():getItems()
    for i = 0, items:size() - 1 do
        local it = items:get(i)
        if E.CarBomb.isCarBomb(it) then list[#list + 1] = it end
    end
    return list
end

local function walkTo(playerObj, vehicle)
    ISTimedActionQueue.add(ISPathFindAction:pathToVehicleArea(playerObj, vehicle, "GasTank"))
end

function M.onInstall(playerObj, vehicle, item)
    walkTo(playerObj, vehicle)
    ISTimedActionQueue.add(ExplCarBombAction:new(playerObj, vehicle, "install", item))
end

function M.onRemove(playerObj, vehicle)
    walkTo(playerObj, vehicle)
    ISTimedActionQueue.add(ExplCarBombAction:new(playerObj, vehicle, "remove"))
end

function M.onArm(playerObj, vehicle)
    walkTo(playerObj, vehicle)
    ISTimedActionQueue.add(ExplCarBombAction:new(playerObj, vehicle, "arm"))
end

local function addTip(option, text)
    local tip = ISToolTip:new()
    tip:initialise()
    tip.description = text
    option.toolTip = tip
end

function M.fillVehicle(player, context, vehicle)
    local playerObj = getSpecificPlayer(player)
    if not playerObj or not vehicle then return end
    local b = E.CarBomb.bombOf(vehicle)
    if b then
        local mode = E.CarBomb.modeOf(b)
        local o = context:addOption(txt("RemoveBomb", b.name or b.fullType), playerObj, M.onRemove, vehicle)
        addTip(o, txt("BombTip_" .. mode, b.name or b.fullType))
        if mode ~= "remote" then
            if b.armed then
                local a = context:addOption(txt("BombArmed", b.name or b.fullType), nil, nil)
                a.notAvailable = true
            else
                local a = context:addOption(txt("ArmBomb", b.name or b.fullType), playerObj, M.onArm, vehicle)
                addTip(a, txt("BombTip_" .. mode, b.name or b.fullType))
            end
        end
        return
    end
    local bombs = placeableBombs(playerObj)
    if #bombs == 0 then return end
    local parent = context:addOption(txt("InstallBomb"), nil, nil)
    local sub = ISContextMenu:getNew(context)
    context:addSubMenu(parent, sub)
    local seen = {}
    for _, it in ipairs(bombs) do
        local key = it:getFullType() .. "#" .. tostring(it:getRemoteControlID())
        if not seen[key] then
            seen[key] = true
            local o = sub:addOption(it:getDisplayName(), playerObj, M.onInstall, vehicle, it)
            addTip(o, txt("BombTip_" .. E.CarBomb.modeOf(E.CarBomb.statsOf(it)), it:getDisplayName()))
        end
    end
end

-- wrap the vanilla vehicle menu once (true original kept in a global, see PZTestHarness README "Lua hot reload")
M.origFillOutside = M.origFillOutside or ISVehicleMenu.FillMenuOutsideVehicle
function ISVehicleMenu.FillMenuOutsideVehicle(player, context, vehicle, test)
    local r = M.origFillOutside(player, context, vehicle, test)
    if not test then M.fillVehicle(player, context, vehicle) end
    return r
end

-- ------------------------------------------------------------------ broken gas pump
function M.onRepairPump(playerObj, pump)
    local sq = pump:getSquare()
    if luautils.walkAdj(playerObj, sq, true) then
        ISTimedActionQueue.add(ExplRepairPump:new(playerObj, pump))
    end
end

local function findBrokenPump(worldobjects)
    for _, o in ipairs(worldobjects) do
        local sq = o:getSquare()
        if sq then
            local objs = sq:getObjects()
            for i = 0, objs:size() - 1 do
                local p = objs:get(i)
                if E.Fuel.isBrokenPump(p) then return p end
            end
        end
    end
    return nil
end

function M.fillWorld(player, context, worldobjects, test)
    if test then return end
    local pump = findBrokenPump(worldobjects)
    if not pump then return end
    local playerObj = getSpecificPlayer(player)
    local stored = pump:getModData().ExplPumpStored or 0
    local missing = E.pumpRepairMissing(playerObj)
    local o = context:addOption(txt("RepairPump"), playerObj, M.onRepairPump, pump)
    local r = E.PUMP_REPAIR
    local text = txt("PumpBroken", tostring(stored)) .. " <LINE> " .. txt("RepairNeeds", r.scrapCount, r.metalCount, r.electricity)
    if #missing > 0 then
        o.notAvailable = true
        text = text .. " <LINE> <RGB:1,0.3,0.3> " .. txt("RepairMissing")
    end
    addTip(o, text)
end

Events.OnFillWorldObjectContextMenu.Add(M.fillWorld)

-- Explosives: timed actions. Pattern of vanilla ISFixGenerator (shared/TimedActions/ISFixGenerator.lua):
-- the world change is in complete() (runs on the server in multiplayer, after perform in single player).
require "TimedActions/ISBaseTimedAction"
require "ExplosivesFuel/CarBomb"

local E = Explosives

-- ------------------------------------------------------------------ repair a gas pump broken by an explosion
E.PUMP_REPAIR = { tool = "Wrench", scrap = "ElectronicsScrap", scrapCount = 2, metal = "SheetMetal", metalCount = 1, electricity = 2 }

function E.pumpRepairMissing(character)
    local r = E.PUMP_REPAIR
    local inv = character:getInventory()
    local miss = {}
    if not inv:containsTypeRecurse(r.tool) then miss[#miss + 1] = "tool" end
    if inv:getCountTypeRecurse(r.scrap) < r.scrapCount then miss[#miss + 1] = "scrap" end
    if inv:getCountTypeRecurse(r.metal) < r.metalCount then miss[#miss + 1] = "metal" end
    if character:getPerkLevel(Perks.Electricity) < r.electricity then miss[#miss + 1] = "skill" end
    return miss
end

local function useUp(character, fullType, count)
    local inv = character:getInventory()
    for _ = 1, count do
        local it = inv:getFirstTypeRecurse(fullType)
        if not it then return false end
        character:removeFromHands(it)
        local cont = it:getContainer()
        cont:Remove(it)
        sendRemoveItemFromContainer(cont, it)
    end
    return true
end

ExplRepairPump = ISBaseTimedAction:derive("ExplRepairPump")

function ExplRepairPump:isValid()
    return self.pump:getObjectIndex() ~= -1 and E.Fuel.isBrokenPump(self.pump) and #E.pumpRepairMissing(self.character) == 0
end

function ExplRepairPump:waitToStart()
    self.character:faceThisObject(self.pump)
    return self.character:shouldBeTurning()
end

function ExplRepairPump:update()
    self.character:faceThisObject(self.pump)
    self.character:setMetabolicTarget(Metabolics.UsingTools)
end

function ExplRepairPump:start()
    self:setActionAnim("Loot")
    self.character:SetVariable("LootPosition", "Mid")
    self.sound = self.character:playSound("GeneratorRepair")
end

function ExplRepairPump:stop()
    self.character:stopOrTriggerSound(self.sound)
    ISBaseTimedAction.stop(self)
end

function ExplRepairPump:perform()
    self.character:stopOrTriggerSound(self.sound)
    ISBaseTimedAction.perform(self)
end

function ExplRepairPump:complete()
    local r = E.PUMP_REPAIR
    if #E.pumpRepairMissing(self.character) > 0 then return false end
    useUp(self.character, r.scrap, r.scrapCount)
    useUp(self.character, r.metal, r.metalCount)
    E.Fuel.repairPump(self.pump)
    addXp(self.character, Perks.Electricity, 10)
    return true
end

function ExplRepairPump:getDuration()
    if self.character:isTimedActionInstant() then return 1 end
    return 600 - self.character:getPerkLevel(Perks.Electricity) * 30
end

function ExplRepairPump:new(character, pump)
    local o = ISBaseTimedAction.new(self, character)
    o.pump = pump
    o.maxTime = o:getDuration()
    return o
end

-- ------------------------------------------------------------------ car bomb: install / remove / arm
ExplCarBombAction = ISBaseTimedAction:derive("ExplCarBombAction")

function ExplCarBombAction:isValid()
    local v = self.vehicle
    if not v or not v:getSquare() then return false end
    local b = E.CarBomb.bombOf(v)
    if self.mode == "install" then
        return b == nil and self.character:getInventory():contains(self.item)
    elseif self.mode == "remove" then
        return b ~= nil
    elseif self.mode == "arm" then
        return b ~= nil and not b.armed and E.CarBomb.modeOf(b) ~= "remote"
    end
    return false
end

function ExplCarBombAction:update()
    self.character:faceThisObject(self.vehicle)
    self.character:setMetabolicTarget(Metabolics.UsingTools)
end

function ExplCarBombAction:start()
    self:setActionAnim("Loot")
    self.character:SetVariable("LootPosition", "Low")
end

function ExplCarBombAction:perform()
    ISBaseTimedAction.perform(self)
end

function ExplCarBombAction:complete()
    local C = E.CarBomb
    if self.mode == "install" then
        local inv = self.character:getInventory()
        if not inv:contains(self.item) then return false end
        self.character:removeFromHands(self.item)
        inv:Remove(self.item)
        sendRemoveItemFromContainer(inv, self.item)
        C.install(self.vehicle, self.item)
    elseif self.mode == "remove" then
        local item = C.remove(self.vehicle)
        if item then
            self.character:getInventory():AddItem(item)
            sendAddItemToContainer(self.character:getInventory(), item)
        end
    elseif self.mode == "arm" then
        C.arm(self.vehicle)
    end
    return true
end

function ExplCarBombAction:getDuration()
    if self.character:isTimedActionInstant() then return 1 end
    if self.mode == "arm" then return 60 end
    return 200
end

function ExplCarBombAction:new(character, vehicle, mode, item)
    local o = ISBaseTimedAction.new(self, character)
    o.vehicle = vehicle
    o.mode = mode
    o.item = item
    o.maxTime = o:getDuration()
    return o
end

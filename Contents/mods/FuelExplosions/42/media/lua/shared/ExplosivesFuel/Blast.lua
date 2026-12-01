-- ExplosivesFuel: the vanilla blast with our own numbers (IsoTrap.new + triggerExplosion, never placed).
-- Damage to people is vanilla's; with ExplosivesWalls loaded the same blast also damages walls and doors.
require "ExplosivesFuel/Options"
Explosives = Explosives or {}
local E = Explosives

-- vanilla blast with our own numbers, no item placed in the world. opts: power, range, fireRange,
-- fireChance, noise, sound, attacker, fuel, also (a second square: the same blast goes off there too)
function E.blast(square, opts)
    opts = opts or {}
    if opts.also then
        local second = {}
        for k, v in pairs(opts) do if k ~= "also" then second[k] = v end end
        E.blast(opts.also, second)
    end
    local w = instanceItem("Base.PipeBomb")
    if not w or not square then return nil end
    if opts.power then w:setExplosionPower(opts.power) end
    if opts.range then w:setExplosionRange(opts.range) end
    if opts.fireRange then w:setFireRange(opts.fireRange) end
    if opts.fireChance then w:setFireStartingChance(opts.fireChance) end
    if opts.noise then w:setNoiseRange(opts.noise) end
    if opts.sound then w:setExplosionSound(opts.sound) end
    local trap
    if opts.attacker then
        trap = IsoTrap.new(opts.attacker, w, square:getCell(), square)
    else
        trap = IsoTrap.new(w, square:getCell(), square)
    end
    -- fuel = true marks our own fuel blasts: Fuel.onBlast (a bomb's blast sets fuel off) ignores them
    local was = E.fuelBlast
    E.fuelBlast = opts.fuel == true
    trap:triggerExplosion()
    E.fuelBlast = was
    return trap
end


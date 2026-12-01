# Fuel Explosions (Project Zomboid Build 42)

In vanilla Build 42 a car, a gas pump or a jerry can just burns when fire reaches it. With this mod, fuel in a fire explodes, and the more fuel there is, the bigger the blast. It also adds car bombs and wrecked gas pumps you can repair.

![preview](preview.png)

## What explodes

A fire that reaches fuel sets it off 2 to 6 game minutes later.

- **Vehicles:** fuel in the tank and in other fuel parts (tanker and propane trucks from other mods too). The car is left as a burnt wreck and its cargo falls to the ground.
- **Gas pumps:** explode once, then stay wrecked (dark) and give no fuel until repaired.
- **Fuel items:** jerry cans, propane tanks and other fuel on the ground, in containers, in bags and in vehicle cargo. Propane tank furniture too.
- **Burning characters:** fuel a zombie or survivor carries goes off with them.
- **Bombs in a fire:** each bomb counts as petrol (its blast radius squared, a pipe bomb = 49 L); all bombs in one place make one explosion.
- **Bomb blasts:** a bomb going off close to fuel sets it off at once, without fire: a pipe bomb within 2 tiles, an aerosol bomb within 1 tile (blast strength 500 on the scale of Explosive Wall Damage, a wooden wall). Walls and closed doors shield the fuel. Other bombs are not set off this way, and a fuel explosion still spreads to more fuel only by its fires.

Petrol, diesel and fuels from other mods all count (fuel fluids, the Fuel category, or fuel words in the name).

## How big

- Radius = square root of the litres: a 40 L car reaches 6 tiles, the largest single blast is 15 tiles (225 L).
- More than 225 L explodes again 1.5 seconds later with the rest, up to 5 blasts. A gas pump explodes only once.
- Uses the vanilla explosion and sets fires around it.

## Car bombs

Right-click a vehicle from outside: **Install bomb in vehicle** (any placeable vanilla pipe bomb), **Arm vehicle bomb**, **Remove bomb from vehicle**. The car's fuel explodes with the bomb.

- **Remote:** goes off with its linked vanilla remote controller.
- **Timer:** goes off when its timer runs out after arming.
- **Sensor:** like vanilla, it waits 5 seconds after arming, then anyone visible in range sets it off, you too. The range grows by half the car's length.

## Repairing a gas pump

Right-click the wrecked pump: **Repair gas pump**. Needs a wrench, 2 electronics scrap, 1 sheet metal and Electrical 2. The fuel left in the underground tank comes back.

## Sandbox options

| Option | Default | Description |
|---|---|---|
| Fuel explosion radius multiplier | 1.0 | Scales every fuel explosion radius (still at most 15 tiles). |
| Gas pump explosion litres | 225 | A pump explodes once with up to this much fuel. The rest stays in the tank. |
| Bomb blast that sets fuel off | 500 | How strong a bomb's blast must be where the fuel stands (500 = a wooden wall in Explosive Wall Damage). 0 = off |

## For other mods

Register your own fuels:

```lua
Explosives.Fuel.registerFluid("MyFuel", 1.0)              -- fluid name, petrol factor
Explosives.Fuel.registerItem("MyMod.FuelCan", 10)         -- item full type, litres when full
Explosives.Fuel.registerVehicleContent("My Storage", 1.0) -- vehicle part content type, petrol factor
```

## Works well with

- [Explosive Wall Damage](https://steamcommunity.com/sharedfiles/filedetails/?id=3848966457): fuel blasts break walls, doors and windows too.

## Install

- Steam Workshop: https://steamcommunity.com/sharedfiles/filedetails/?id=3848966544
- Manual: copy `Contents/mods/FuelExplosions` into `%USERPROFILE%\Zomboid\mods\`.

## Compatibility

- Lua only, no vanilla files replaced.
- Multiplayer: the server runs fires and explosions. Install it on the server; clients get it from the server's mod list.
- Safe to add to an existing save. Removing it leaves wrecked pumps empty.
- Tested with in-game test scripts in single player and on a local dedicated server (Build 42.22.2).

## Support

If this mod helps you, you can support it via [Ko-fi](https://ko-fi.com/talkinghands2285) or [PayPal](https://www.paypal.com/paypalme/TalkingHands619/3). It's optional; every feature stays free.

[![ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/talkinghands2285)

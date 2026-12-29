Config = {}

Config.Debug = false

-- Inventory item that players can buy at any store (rs-rpmarket, rs-blackmarket,
-- 24/7, Benny's Auto Parts, etc.) and use directly on their car, OR that a
-- mechanic can install onto a customer's vehicle.
Config.Item = {
    Name = 'rs_airbag_kit',
    Label = 'Pneumatic Airbag Kit',
    ConsumeOnInstall = true,
    InstallTimeMs = 5000,       -- Short in-car cinematic installation
    MaxInstallSpeedMps = 0.5,   -- About 1 MPH; must remain stopped
}

-- Purchased vehicles are mandatory; no all-vehicles or LS Customs bypass.
Config.Ownership = {
    -- auto: Qbox qbx_vehicles, QB/ESX oxmysql, or trusted binding for standalone.
    -- strict: also requires a trusted server-side spawn binding for every vehicle.
    RequireTrustedBinding = false,
    -- Only these server resources may bind purchased vehicles or directly install/remove kits.
    TrustedResources = {}, -- e.g. ['rs-garages'] = true, ['rs-vehicleshop'] = true
    RefreshMs = 12000,
}

-- Mechanic jobs allowed to install/remove airbags on customer vehicles via
-- /installairbags, /removeairbags, or ox_target / qb-target vehicle interaction.
Config.MechanicJobs = {
    mechanic = true,
    bennys = true,
    lscustoms = true,
    tuner = true,
}

-- If true, mechanics using /installairbags must also have Config.Item.Name in
-- their inventory (consumed on install). Set false for shop-supplied installs.
Config.MechanicRequiresItem = true

-- Optional target item shortcut (only from the stopped driver seat, if the
-- target provider supports in-vehicle targeting). Inventory use is the main flow.
Config.UseTarget = true

-- Smooth pneumatic travel limits (matches LS Customs / Zombie LS Customs feel).
-- In GTA V SetVehicleSuspensionHeight:
--   Negative values LIFT the chassis higher (-0.085 = max lift)
--   Positive values LOWER/BAG the chassis (+0.065 = slammed)
Config.Airbags = {
    MinHeight = -0.085,          -- Max Lift (UP)
    MaxHeight =  0.065,          -- Max Bagged / Slammed (DOWN)
    HoldTravelRate = 0.065,      -- Smooth keyboard hold speed (units/sec)
    PresetDurationMs = 1550,     -- Silky quintic glide for Bag / Drive / Lift presets
    SyncIntervalMs = 160,        -- Live multiplayer sync throttle while holding key
    HoldLockRadius = 85.0,       -- Distance within which parked cars maintain exact stance
    Presets = {
        bagged =  0.060,
        drive  =  0.000,
        lift   = -0.075,
    },
    Keys = {
        Raise  = 'UP',           -- Hold to raise smoothly
        Lower  = 'DOWN',         -- Hold to lower smoothly
        Cycle  = 'J',            -- Tap to cycle Bagged / Drive / Lift
    },
}

-- Parking is a visual target only; never replaces the saved driving stance.
Config.AutoPark = {
    Enabled = true,
    ExitDelayMs = 1250,
    StationaryMs = 500,
    MaxParkSpeedMps = 0.5,
    LowerDurationMs = 4500,
    RaiseDurationMs = 3500,
    -- Positive = lower. Default uses Airbags.MaxHeight. Optional model-specific
    -- safe limits (vehicle model names or numeric hashes), e.g. sultan = 0.055.
    ModelHeights = {},
}

-- Both styles share smooth air-ride height control. Show additionally applies
-- upward impulses while UP is held, even at maximum lift; no downward force.
Config.Physics = {
    Enabled = true,
    DefaultStyle = 'street',     -- street = smooth air ride; show = UP bounce
    MaxForceTiltDeg = 15.0,      -- Don't push a tilted or overturned car
    MaxForceSpeedMph = 35.0,     -- Skip vertical chassis force above this speed
    UpLiftForce = 0.55,          -- Original upward pulse (client caps at 0.85)
}

-- Synchronized, subtle wheel-well air-release mist on BOTH UP and DOWN.
Config.Particles = {
    Enabled = true,
    SyncRadius = 65.0,
    EmitIntervalMs = 240,        -- Existing sound/network cadence
    VisualIntervalMs = 750,     -- Minimum interval per vehicle across all visual sources
    Asset = 'core',
    Effect = 'ent_sht_steam',    -- Short steam puff instead of dense respray smoke
    Up = {
        Scale = 0.13,
        Alpha = 0.20,
        Color = { r = 0.76, g = 0.76, b = 0.76 }, -- Neutral light gray
        ZOffset = -0.18,
    },
    Down = {
        Scale = 0.17,
        Alpha = 0.26,
        Color = { r = 0.76, g = 0.76, b = 0.76 }, -- Neutral light gray
        ZOffset = -0.24,
    },
    Sound = true,
}

-- Persist installed status AND exact saved suspension height across restarts,
-- garage storage, and driver exit using server KVP (zero SQL required).
-- Persistence is mandatory; owned-vehicle records are saved in resource KVP.

-- Local installation presentation. Profiles are stored server-side per vehicle model.
Config.Cinematic = {
    Dict = 'anim@scripted@lifeinvader@office@hotwire@male@',
    Clip = 'hotwire', -- body clip; screenshot shows companion hotwire_facial clip
    FallbackDict = 'anim@gangops@facility@servers@',
    FallbackClip = 'hotwire',
    Models = {left='m25_2_prop_m52_usbhack_01a', right='m24_2_prop_m42_jammer_01a'},
}

-- Local dashboard announcements (no NUI focus, no external services at runtime).
Config.Voice = { Enabled = true, Volume = 0.55, Voice = 'random', PreviewCommand = true }
-- Voice: 'random' or a number 1–5; the same voice is used for both phases.

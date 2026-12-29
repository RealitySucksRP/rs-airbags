--[[
    rs-airbags v1.0.20 :: Client Real-Time Pneumatic Suspension, Physics & Smoke PTFX
    - Smooth real-time keyboard UP / DOWN hold (identical feel to LS Customs)
    - Optional upward Show bounce independent of saved air-ride height
    - Synchronized 4-wheel smoke/air-release PTFX on BOTH UP and DOWN
    - Persistent real-time stance hold: NEVER snaps back when driver exits vehicle
    - Self-install (from inventory item) + Mechanic install (command / target)
]]

local AIRBAG_MIN_H = (Config.Airbags and Config.Airbags.MinHeight) or -0.085
local AIRBAG_MAX_H = (Config.Airbags and Config.Airbags.MaxHeight) or  0.065
local AIRBAG_RATE  = (Config.Airbags and Config.Airbags.HoldTravelRate) or 0.065

local STATE_KEY = 'rsStandaloneAirbagState'
local VERSION = GetResourceMetadata(GetCurrentResourceName(), 'version', 0)
local SeenState = {}

local TrackedHeights = {}     -- [veh] = targetHeight (maintains stance even when parked/empty)
local ActiveAnimation = {}
local AnimatingToken = {}     -- [veh] = monotonic token for smooth preset glides
local SyncedEntities = {}     -- [veh] = last ownership/restore request (retries after late plate assignment)
local ManualAirbagVeh = nil
-- Local frame motion is authoritative for this client's own input. Server
-- echoes acknowledge it; they must not become a second animation.
local LocalInput = {} -- vehicle -> last sent input and ack (not persisted)
local InputSequence = 0
local CustomGlide = {} -- last commanded frame for a remote manual stream
local KeyStarts = 0
local AirbagHoldUp = false
local AirbagHoldDown = false
local HoldLoopRunning = false
local Installing = false
local InstallApproval, InstallDenied = nil, false
local InstallPed, InstallToken = nil, nil
local InstallVehicleNet = nil
local LastLocalSmokeAt = 0
local LastVisualMistAt = {} -- per vehicle; merges local, preset and network PTFX requests
local PhysicsStyle = (Config.Physics and Config.Physics.DefaultStyle == 'show') and 'show' or 'street'
local LastForceAt = nil
local BounceCount = 0
local BounceStatus = 'idle'

local WHEEL_BONES = { 'wheel_lf', 'wheel_rf', 'wheel_lr', 'wheel_rr' }
local WHEEL_FALLBACK_OFFSETS = {
    vector3(-0.82,  1.25, -0.32),
    vector3( 0.82,  1.25, -0.32),
    vector3(-0.82, -1.25, -0.32),
    vector3( 0.82, -1.25, -0.32),
}

local function clamp(v, lo, hi)
    local n = tonumber(v)
    if not n or n ~= n or n == math.huge or n == -math.huge then return lo end
    if n < lo then return lo end
    if n > hi then return hi end
    return n
end

local function notify(msg, kind)
    msg = tostring(msg or '')
    kind = kind or 'inform'
    if GetResourceState('qbx_core') == 'started' then
        local ok = pcall(function() exports.qbx_core:Notify(msg, kind, 4500) end)
        if ok then return end
    end
    if GetResourceState('ox_lib') == 'started' then
        local ok = pcall(function()
            exports.ox_lib:notify({ title = 'RS Airbags', description = msg, type = kind })
        end)
        if ok then return end
    end
    BeginTextCommandThefeedPost('STRING')
    AddTextComponentSubstringPlayerName(msg)
    EndTextCommandThefeedPostTicker(false, true)
end

RegisterNetEvent('rs-airbags:client:notify', function(msg, kind)
    if source ~= 65535 then return end
    notify(msg, kind)
end)

local function hasAirbagsInstalled(veh)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return false end
    local okEnt, ent = pcall(Entity, veh)
    if okEnt and ent and ent.state then
        local st = ent.state[STATE_KEY]
        if type(st) == 'table' and st.installed == true then return true end
    end
    return false
end

-- ============================================================================
-- Show-only upward physics; no force on lowering or restoration
-- ============================================================================
local function canUsePhysics(veh, maxSpeed)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return false end
    local ped = PlayerPedId()
    if Installing or IsPauseMenuActive() or IsNuiFocused() or IsEntityDead(ped) then return false end
    if GetVehiclePedIsIn(ped, false) ~= veh or GetPedInVehicleSeat(veh, -1) ~= ped then return false end
    if not hasAirbagsInstalled(veh) or not NetworkHasControlOfEntity(veh) then return false end
    if IsEntityInAir(veh) or not IsVehicleOnAllWheels(veh) then return false end
    local rot = GetEntityRotation(veh, 2)
    local maxTilt = clamp((Config.Physics or {}).MaxForceTiltDeg or 15.0, 1.0, 30.0)
    if math.abs(rot.x) > maxTilt or math.abs(rot.y) > maxTilt then return false end
    return GetEntitySpeed(veh) * 2.236936 <= maxSpeed
end

local function applyShowBounce(veh)
    local pCfg = Config.Physics
    if not pCfg or pCfg.Enabled == false or PhysicsStyle ~= 'show' then BounceStatus = 'disabled'; return false end
    if not canUsePhysics(veh, clamp(pCfg.MaxForceSpeedMph or 35.0, 0.0, 35.0)) then BounceStatus = 'waiting for safe driver/control/contact/speed/tilt'; return false end
    -- Keep the original upward impulse and cadence, but never tie it to height travel.
    -- Ground contact, upright attitude and network control must recover before another push.
    local now = GetGameTimer()
    if LastForceAt and now - LastForceAt < 16 then return false end
    LastForceAt = now
    pcall(ActivatePhysics, veh)
    local force = clamp(pCfg.UpLiftForce or 0.55, 0.0, 0.85)
    if force == 0.0 then BounceStatus = 'zero force'; return false end
    ApplyForceToEntity(veh, 1, 0.0, 0.0, force, 0.0, 0.0, 0.0, 0, true, true, true, false, true)
    BounceCount = BounceCount + 1
    BounceStatus = 'applied'
    return true
end

-- ============================================================================
-- Synchronized 4-Wheel Smoke / Air-Release Particle Effects (UP & DOWN)
-- ============================================================================
local function loadPtfxAsset(asset)
    if HasNamedPtfxAssetLoaded(asset) then return true end
    RequestNamedPtfxAsset(asset)
    local deadline = GetGameTimer() + 1500
    while not HasNamedPtfxAssetLoaded(asset) and GetGameTimer() < deadline do
        Wait(10)
    end
    return HasNamedPtfxAssetLoaded(asset)
end

local function playAirbagSmokeOnVehicle(veh, direction)
    local cfg = Config.Particles
    if not cfg or cfg.Enabled == false then return end
    if not veh or veh == 0 or not DoesEntityExist(veh) then return end

    local asset = cfg.Asset or 'core'
    local effect = cfg.Effect or 'ent_sht_steam'
    local style = (direction == -1) and (cfg.Up or {}) or (cfg.Down or {})
    local scale = tonumber(style.Scale) or (direction == -1 and 0.13 or 0.17)
    local alpha = tonumber(style.Alpha) or (direction == -1 and 0.20 or 0.26)
    local col = style.Color or { r = 0.76, g = 0.76, b = 0.76 }
    local zOff = tonumber(style.ZOffset) or -0.20

    -- Share a visual-only cooldown across manual, preset and replicated FX.
    -- Reserve before starting the asset-loading thread to avoid concurrent bursts.
    local now = GetGameTimer()
    local interval = math.max(120, tonumber(cfg.VisualIntervalMs) or 750)
    local previous = LastVisualMistAt[veh]
    local emitMist = previous == nil or now < previous or now - previous >= interval
    if emitMist then LastVisualMistAt[veh] = now end
    if not emitMist and cfg.Sound == false then return end

    CreateThread(function()
        if not DoesEntityExist(veh) then return end
        if emitMist and loadPtfxAsset(asset) and DoesEntityExist(veh) then
            local heading = GetEntityHeading(veh)
            for i = 1, 4 do
                local boneIdx = GetEntityBoneIndexByName(veh, WHEEL_BONES[i])
                local pos
                if boneIdx and boneIdx ~= -1 then
                    local bPos = GetWorldPositionOfEntityBone(veh, boneIdx)
                    pos = vector3(bPos.x, bPos.y, bPos.z + zOff)
                else
                    local off = WHEEL_FALLBACK_OFFSETS[i]
                    pos = GetOffsetFromEntityInWorldCoords(veh, off.x, off.y, off.z)
                end

                UseParticleFxAssetNextCall(asset)
                SetParticleFxNonLoopedColour(col.r or 0.76, col.g or 0.76, col.b or 0.76)
                SetParticleFxNonLoopedAlpha(alpha)
                local pitch = (direction == -1) and 75.0 or -35.0
                local yaw = heading + ((i % 2 == 1) and -90.0 or 90.0)
                StartParticleFxNonLoopedAtCoord(effect, pos.x, pos.y, pos.z, pitch, 0.0, yaw, scale, false, false, false)
            end

        end -- visual-only cooldown; sound cadence stays independent

        if cfg.Sound ~= false and DoesEntityExist(veh) then
            local soundName = (direction == -1) and 'Hydraulics_Up' or 'Hydraulics_Down'
            PlaySoundFromEntity(-1, soundName, veh, 'Lowrider_Super_Mod_Garage_Sounds', false, 0)
        end
    end)
end

RegisterNetEvent('rs-airbags:client:smokeFx', function(netId, direction)
    if source ~= 65535 then return end
    if (direction ~= 1 and direction ~= -1) or type(netId) ~= 'number' or not NetworkDoesEntityExistWithNetworkId(netId) then return end
    local veh = NetToVeh(netId)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return end
    -- Skip duplicate local replay if driver already triggered immediate local smoke
    if veh == ManualAirbagVeh then
        return
    end
    playAirbagSmokeOnVehicle(veh, direction)
end)

-- ============================================================================
-- Smooth Quintic Glide (Presets & Remote Catch-Up) + Real-Time Stance Lock
-- ============================================================================
-- Diagnostic wrapper: always forwards exactly the same native arguments.
-- No change to the original v1.0.12 rendering cadence or physics.
local HeightTrace
local function traceHeightWrite(path, veh, height)
    SetVehicleSuspensionHeight(veh, height)
    local stream = CustomGlide[veh]
    if stream then stream.height, stream.at = height, GetGameTimer() end
    local t = HeightTrace
    if t and t.veh == veh then
        t.total = t.total + 1
        t.paths[path] = (t.paths[path] or 0) + 1
        t.lastPath, t.lastHeight = path, height
        t.actualHeight = GetVehicleSuspensionHeight(veh)
        t.low = math.min(t.low or height, height)
        t.high = math.max(t.high or height, height)
    end
end

local function animateAirbagHeight(veh, targetHeight, durationOverride, isCustom, direction, auto)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return end
    local token = (AnimatingToken[veh] or 0) + 1
    AnimatingToken[veh] = token
    ActiveAnimation[veh] = nil
    local goalH = clamp(targetHeight, AIRBAG_MIN_H, AIRBAG_MAX_H)
    TrackedHeights[veh] = goalH

    local now = GetGameTimer()
    local prior = CustomGlide[veh]
    local continuing = (isCustom or auto) and prior and now - prior.at <= 500
    -- Retarget a live remote stream from its last command, not a native reading
    -- that can be ahead of (or behind) the commanded stance during settling.
    local startH = continuing and prior.height or (GetVehicleSuspensionHeight(veh) or 0.0)
    CustomGlide[veh] = (isCustom or auto) and {height=startH, at=now} or nil
    if math.abs(goalH - startH) < 0.0005 then
        traceHeightWrite('glide-near', veh, goalH)
        return
    end

    ActiveAnimation[veh] = token
    if not continuing then pcall(ActivatePhysics, veh) end

    local dir = direction
    if not dir or dir == 0 then
        dir = (goalH > startH) and 1 or -1
    end

    local duration = durationOverride or (Config.Airbags and Config.Airbags.PresetDurationMs) or 1550
    local started = GetGameTimer()
    local lastPresetSmoke = 0

    CreateThread(function()
        while AnimatingToken[veh] == token and DoesEntityExist(veh) do
            local elapsed = GetGameTimer() - started
            local t = math.min(1.0, elapsed / duration)
            local ease
            if auto then
                ease = t * t * (3.0 - 2.0 * t)
            elseif isCustom then
                ease = t
            else
                -- Silky quintic ease-in-out
                ease = (t < 0.5)
                    and (16.0 * t * t * t * t * t)
                    or  (1.0 - ((-2.0 * t + 2.0) ^ 5) / 2.0)
            end

            local nextH = startH + (goalH - startH) * ease
            traceHeightWrite('glide-frame', veh, nextH)

            -- Presets are smooth visual glides in both styles; only manual UP bounces.
            if not isCustom and t > 0.08 and t < 0.85 then
                local now = GetGameTimer()
                if now - lastPresetSmoke >= 340 then
                    lastPresetSmoke = now
                    playAirbagSmokeOnVehicle(veh, dir)
                end
            end

            if t >= 1.0 then break end
            Wait(0)
        end

        if AnimatingToken[veh] == token and DoesEntityExist(veh) then
            traceHeightWrite('glide-end', veh, goalH)
            TrackedHeights[veh] = goalH
        end
        if ActiveAnimation[veh] == token then ActiveAnimation[veh] = nil end
    end)
end

-- OneSync StateBag Listener (syncs height across all players & keeps parked stance)
local function acceptHeight(veh, value)
    if type(value) ~= 'table' or type(value.height) ~= 'number'
        or type(value.instance) ~= 'string' or type(value.seq) ~= 'number'
        or value.writer ~= GetCurrentResourceName() .. ':' .. VERSION then return end
    local netId = NetworkGetNetworkIdFromEntity(veh)
    local prior = SeenState[veh]
    if prior and prior.net == netId and prior.instance == value.instance and prior.seq >= value.seq then return end
    SeenState[veh] = {net=netId, instance=value.instance, seq=value.seq}

    if value.installed ~= true then
        TrackedHeights[veh] = nil
        LocalInput[veh], CustomGlide[veh] = nil, nil
        ActiveAnimation[veh] = nil
        AnimatingToken[veh] = (AnimatingToken[veh] or 0) + 1
        traceHeightWrite('state-remove', veh, 0.0)
        return
    end

    local firstSeen = TrackedHeights[veh] == nil
    local input = LocalInput[veh]
    local ownEcho = input and input.net == NetworkGetNetworkIdFromEntity(veh)
        and value.actor == GetPlayerServerId(PlayerId()) and type(value.inputSeq) == 'number'
        and value.inputSeq <= input.seq and not value.auto
    if ownEcho then
        input.echoes = input.echoes + 1
        if value.inputSeq == input.seq and input.final and not value.live and not value.restore then input.ack = value.inputSeq end
        return
    end
    if ManualAirbagVeh == veh then return end
    -- A late park packet must not move a vehicle whose local driver returned.
    if value.auto == 'park' and GetPedInVehicleSeat(veh, -1) == PlayerPedId() then return end
    local goal = clamp(value.height, AIRBAG_MIN_H, AIRBAG_MAX_H)
    if not firstSeen and math.abs(TrackedHeights[veh] - goal) < 0.00001 then return end
    TrackedHeights[veh] = goal

    if firstSeen then
        AnimatingToken[veh] = (AnimatingToken[veh] or 0) + 1
        ActiveAnimation[veh] = nil
        traceHeightWrite('state-restore', veh, goal)
    elseif value.auto == 'park' or value.auto == 'raise' then
        local cfg = Config.AutoPark or {}
        local duration = value.auto == 'park' and (cfg.LowerDurationMs or 4500) or (cfg.RaiseDurationMs or 3500)
        animateAirbagHeight(veh, goal, duration, false, value.dir, true)
    elseif value.mode == 'custom' then
        animateAirbagHeight(veh, value.height, value.live and 160 or 110, true, value.dir)
    else
        animateAirbagHeight(veh, value.height, (Config.Airbags and Config.Airbags.PresetDurationMs) or 1550, false, value.dir)
    end
end

AddStateBagChangeHandler(STATE_KEY, nil, function(bagName, _, value)
    local veh = GetEntityFromStateBagName(bagName)
    if veh and veh ~= 0 and DoesEntityExist(veh) and GetEntityType(veh) == 2 then
        acceptHeight(veh, value)
    end
end)

-- ============================================================================
-- Real-Time Stance Persistence Loop (NEVER snaps back when driver exits!)
--   * Holds SetVehicleSuspensionHeight on all nearby bagged/lifted vehicles
--     even when parked and empty.
--   * Auto-hydrates persisted KVP state when a garage car spawns.
-- ============================================================================
CreateThread(function()
    local radius = (Config.Airbags and Config.Airbags.HoldLockRadius) or 85.0
    local lastScan = 0
    local candidates = {}
    local nextRequest = 0

    while true do
        local now = GetGameTimer()
        local ped = PlayerPedId()
        local pedPos = GetEntityCoords(ped)

        -- Periodic lightweight scan (every 1200ms) to pick up nearby parked/streamed airbag cars
        if now - lastScan >= 1200 then
            lastScan = now
            local vehicles = GetGamePool('CVehicle')
            for i = 1, #vehicles do
                local v = vehicles[i]
                if DoesEntityExist(v) and #(pedPos - GetEntityCoords(v)) <= radius then
                    local okEnt, ent = pcall(Entity, v)
                    local st = okEnt and ent and ent.state and ent.state[STATE_KEY]
                    if NetworkGetEntityIsNetworked(v) then
                        local id = NetworkGetNetworkIdFromEntity(v)
                        local plate = GetVehicleNumberPlateText(v)
                        local prior = SyncedEntities[v]
                        if id and id ~= 0 and (not prior or prior.id ~= id or prior.plate ~= plate or now - prior.at >= 14000) then
                            candidates[v] = {id=id,plate=plate,at=prior and prior.at or 0, priority=(v == GetVehiclePedIsIn(ped,false) and 2 or (TrackedHeights[v] ~= nil and 1 or 0))}
                        end
                    end
                    acceptHeight(v, st)
                end
            end
            for v, state in pairs(SeenState) do
                if not DoesEntityExist(v) or NetworkGetNetworkIdFromEntity(v) ~= state.net then
                    SeenState[v], TrackedHeights[v], ActiveAnimation[v], CustomGlide[v] = nil, nil, nil, nil
                    AnimatingToken[v] = (AnimatingToken[v] or 0) + 1
                end
            end
            for v, at in pairs(LastVisualMistAt) do
                if not DoesEntityExist(v) or now - at > 10000 or now < at then LastVisualMistAt[v] = nil end
            end
            -- Prune deleted vehicles from caches
            for v in pairs(TrackedHeights) do
                if not DoesEntityExist(v) then
                    TrackedHeights[v] = nil
                    AnimatingToken[v], ActiveAnimation[v] = nil, nil
                end
            end
            -- Cancelled/removal animations may leave a token after their tracked height was cleared.
            for v in pairs(AnimatingToken) do
                if not DoesEntityExist(v) then AnimatingToken[v], ActiveAnimation[v] = nil, nil end
            end
            for v in pairs(LocalInput) do
                if not DoesEntityExist(v) or NetworkGetNetworkIdFromEntity(v) ~= LocalInput[v].net then LocalInput[v] = nil end
            end
            for v in pairs(CustomGlide) do
                if not DoesEntityExist(v) or now - CustomGlide[v].at > 500 then CustomGlide[v] = nil end
            end
            for v in pairs(SyncedEntities) do
                if not DoesEntityExist(v) then
                    SyncedEntities[v] = nil
                end
            end
        end

        if now >= nextRequest then
            local chosen, request
            for v, c in pairs(candidates) do
                if not DoesEntityExist(v) or #(pedPos - GetEntityCoords(v)) > radius then candidates[v] = nil
                elseif not request or c.priority > request.priority or (c.priority == request.priority and c.at < request.at) then chosen, request = v, c end
            end
            if chosen then
                candidates[chosen] = nil
                SyncedEntities[chosen] = {id=request.id,plate=request.plate,at=now}
                TriggerServerEvent('rs-airbags:server:syncPlate', request.id)
                nextRequest = now + 160
            end
        end
        -- Enforce exact saved height in real time on tracked nearby vehicles (parked OR occupied)
        local enforcedAny = false
        for veh, targetH in pairs(TrackedHeights) do
            if DoesEntityExist(veh) and veh ~= ManualAirbagVeh then
                if #(pedPos - GetEntityCoords(veh)) <= radius then
                    enforcedAny = true
                    local curH = GetVehicleSuspensionHeight(veh)
                    if curH and math.abs(curH - targetH) > 0.0006 then
                        -- Only override if no preset animation is actively gliding it
                        if not ActiveAnimation[veh] then
                            traceHeightWrite('stance-hold', veh, targetH)
                        end
                    end
                end
            end
        end

        Wait(enforcedAny and 120 or 200)
    end
end)

-- ============================================================================
-- Real-Time Smooth Keyboard UP / DOWN Hold Loop (0.00ms idle when not held)
-- ============================================================================
local function sendManualHeight(veh, netId, height, finalCommit, dir)
    InputSequence = InputSequence + 1
    local old = LocalInput[veh]
    LocalInput[veh] = {net=netId, seq=InputSequence, ack=old and old.ack,
        echoes=old and old.echoes or 0, final=finalCommit, height=height}
    TriggerServerEvent('rs-airbags:server:setHeight', netId, height, finalCommit, dir, InputSequence)
end

local function startAirbagHoldLoop()
    if HoldLoopRunning then return end
    HoldLoopRunning = true

    CreateThread(function()
        local lastSync = 0
        local currentVeh = nil
        local currentH = nil
        local sentInput = false
        local wokePhysics = false
        local lastDir = 0
        local syncInterval = (Config.Airbags and Config.Airbags.SyncIntervalMs) or 160
        local smokeInterval = (Config.Particles and Config.Particles.EmitIntervalMs) or 240

        while AirbagHoldUp or AirbagHoldDown do
            if Installing or IsPauseMenuActive() or IsNuiFocused() then
                AirbagHoldUp = false
                AirbagHoldDown = false
                break
            end

            local ped = PlayerPedId()
            local veh = GetVehiclePedIsIn(ped, false)
            if not veh or veh == 0 or IsEntityDead(ped) or GetPedInVehicleSeat(veh, -1) ~= ped or not hasAirbagsInstalled(veh) then
                AirbagHoldUp = false
                AirbagHoldDown = false
                break
            end

            -- Prevent Arrow Up/Down from popping open GTA phone while adjusting airbags
            DisableControlAction(0, 27, true)
            DisableControlAction(0, 172, true)
            DisableControlAction(0, 173, true)

            if currentVeh and currentVeh ~= veh then
                AirbagHoldUp, AirbagHoldDown = false, false
                break
            end
            if currentVeh ~= veh then
                currentVeh = veh
                ManualAirbagVeh = veh
                CustomGlide[veh] = nil
                AnimatingToken[veh] = (AnimatingToken[veh] or 0) + 1
                ActiveAnimation[veh] = nil
                currentH = clamp(GetVehicleSuspensionHeight(veh) or TrackedHeights[veh] or 0.0, AIRBAG_MIN_H, AIRBAG_MAX_H)
                wokePhysics = false
            end

            local dir = (AirbagHoldUp and -1 or 0) + (AirbagHoldDown and 1 or 0)
            if dir ~= 0 then
                lastDir = dir
                if not wokePhysics then
                    pcall(ActivatePhysics, veh)
                    wokePhysics = true
                end

                local dt = math.min(0.05, GetFrameTime() or 0.016)
                local nextH = clamp((currentH or 0.0) + dir * AIRBAG_RATE * dt, AIRBAG_MIN_H, AIRBAG_MAX_H)

                local moved = nextH ~= currentH
                if moved then
                    currentH = nextH
                end
                TrackedHeights[veh] = currentH
                local nativeH = GetVehicleSuspensionHeight(veh)
                if moved or (nativeH and math.abs(nativeH - currentH) > 0.0006) then
                    traceHeightWrite(moved and 'manual-frame' or 'manual-limit', veh, currentH)
                end

                -- At the upper limit, manual UP still produces the same grounded
                -- bounce. DOWN is always identical to Street, including at max bag.
                local bounced = false
                if dir == -1 then bounced = applyShowBounce(veh) end
                local now = GetGameTimer()
                if (moved or bounced) and now - LastLocalSmokeAt >= smokeInterval then
                    LastLocalSmokeAt = now
                    playAirbagSmokeOnVehicle(veh, dir)
                    -- A bounce at the height limit has no height event. Sync FX
                    -- independently, without repeatedly writing the saved stance.
                    if bounced and not moved then
                        local netId = NetworkGetNetworkIdFromEntity(veh)
                        if netId and netId ~= 0 then TriggerServerEvent('rs-airbags:server:showFx', netId) end
                    end
                end

                if not sentInput or (moved and now - lastSync >= syncInterval) then
                    lastSync = now
                    local netId = NetworkGetNetworkIdFromEntity(veh)
                    if netId and netId ~= 0 then
                        sendManualHeight(veh, netId, currentH, false, dir)
                        sentInput = true
                    end
                end
            end

            Wait(0)
        end

        if sentInput and currentVeh and DoesEntityExist(currentVeh) and hasAirbagsInstalled(currentVeh) and currentH ~= nil then
            TrackedHeights[currentVeh] = currentH
            traceHeightWrite('manual-final', currentVeh, currentH)
            local netId = NetworkGetNetworkIdFromEntity(currentVeh)
            if netId and netId ~= 0 then
                -- Final commit saves exact height to StateBag + Server KVP
                sendManualHeight(currentVeh, netId, currentH, true, lastDir)
            end
        end

        ManualAirbagVeh = nil
        HoldLoopRunning = false
    end)
end

-- Keybindings
RegisterCommand('+rsstandalone_airbag_up', function()
    if IsPauseMenuActive() or IsNuiFocused() then return end
    local ped = PlayerPedId()
    local veh = GetVehiclePedIsIn(ped, false)
    if not veh or veh == 0 or GetPedInVehicleSeat(veh, -1) ~= ped then return end
    if not hasAirbagsInstalled(veh) then return end
    KeyStarts = KeyStarts + 1
    AirbagHoldUp = true
    startAirbagHoldLoop()
end, false)

RegisterCommand('-rsstandalone_airbag_up', function()
    AirbagHoldUp = false
end, false)

RegisterCommand('+rsstandalone_airbag_down', function()
    if IsPauseMenuActive() or IsNuiFocused() then return end
    local ped = PlayerPedId()
    local veh = GetVehiclePedIsIn(ped, false)
    if not veh or veh == 0 or GetPedInVehicleSeat(veh, -1) ~= ped then return end
    if not hasAirbagsInstalled(veh) then return end
    KeyStarts = KeyStarts + 1
    AirbagHoldDown = true
    startAirbagHoldLoop()
end, false)

RegisterCommand('-rsstandalone_airbag_down', function()
    AirbagHoldDown = false
end, false)

RegisterCommand('rsairbags_cycle', function(_, args)
    if Installing or HoldLoopRunning then return end
    if IsPauseMenuActive() or IsNuiFocused() then return end
    local ped = PlayerPedId()
    local veh = GetVehiclePedIsIn(ped, false)
    if not veh or veh == 0 or GetPedInVehicleSeat(veh, -1) ~= ped then return end
    if not hasAirbagsInstalled(veh) then return end
    local netId = NetworkGetNetworkIdFromEntity(veh)
    if not netId or netId == 0 then return end
    local mode = (args and args[1] and tostring(args[1]):lower()) or 'toggle'
    TriggerServerEvent('rs-airbags:server:setMode', netId, mode)
end, false)

-- Style is a session-local driver preference, not a second installed item or
-- another saved height. Switching style never writes vehicle/garage records.
RegisterCommand('airbagstyle', function(_, args)
    if Installing or HoldLoopRunning or IsPauseMenuActive() or IsNuiFocused() then return end
    local ped = PlayerPedId()
    local veh = GetVehiclePedIsIn(ped, false)
    if veh == 0 or GetPedInVehicleSeat(veh, -1) ~= ped or not hasAirbagsInstalled(veh) then
        notify('Sit in an equipped vehicle to change suspension style.', 'error'); return
    end
    if ActiveAnimation[veh] then notify('Wait for the suspension to settle.', 'error'); return end
    local style = args and args[1] and tostring(args[1]):lower() or (PhysicsStyle == 'street' and 'show' or 'street')
    if style ~= 'street' and style ~= 'show' then notify('Use /airbagstyle street or /airbagstyle show.', 'error'); return end
    if style == 'show' and (Config.Physics or {}).Enabled == false then notify('Show physics is disabled.', 'error'); return end
    PhysicsStyle = style
    notify(style == 'street' and 'Street: smooth air ride.' or 'Show: UP bounces; DOWN lowers smoothly.', 'inform')
end, false)

RegisterKeyMapping('+rsstandalone_airbag_up',    'RS Airbags: Raise Suspension (Hold)',         'keyboard', (Config.Airbags and Config.Airbags.Keys and Config.Airbags.Keys.Raise) or 'UP')
RegisterKeyMapping('+rsstandalone_airbag_down',  'RS Airbags: Lower Suspension (Hold)',         'keyboard', (Config.Airbags and Config.Airbags.Keys and Config.Airbags.Keys.Lower) or 'DOWN')
RegisterKeyMapping('rsairbags_cycle', 'RS Airbags: Cycle Preset (Bag / Drive / Lift)', 'keyboard', (Config.Airbags and Config.Airbags.Keys and Config.Airbags.Keys.Cycle) or 'J')

-- ============================================================================
-- Self-Install (Store Item) & Mechanic Install Flow
-- ============================================================================
local function findClosestVehicle(maxDist)
    local ped = PlayerPedId()
    if IsPedInAnyVehicle(ped, false) then
        return GetVehiclePedIsIn(ped, false)
    end
    local pos = GetEntityCoords(ped)
    local bestVeh, bestDist = nil, maxDist or 4.0
    local vehicles = GetGamePool('CVehicle')
    for i = 1, #vehicles do
        local v = vehicles[i]
        if DoesEntityExist(v) then
            local d = #(pos - GetEntityCoords(v))
            if d < bestDist then
                bestVeh, bestDist = v, d
            end
        end
    end
    return bestVeh
end

-- Installation is an in-car electrical fitting action. No NUI/focus or external
-- progress provider is necessary. The server independently checks seat and speed.
local function seatedForInstall(ped, veh)
    return ped == PlayerPedId() and not IsEntityDead(ped) and veh and veh ~= 0
        and DoesEntityExist(veh) and GetVehiclePedIsIn(ped, false) == veh
        and GetPedInVehicleSeat(veh, -1) == ped
end

local function installSpeedOK(veh)
    return GetEntitySpeed(veh) <= (Config.Item.MaxInstallSpeedMps or 0.5)
end

local function drawInstallProgress(fraction)
    local x, y, w, h = 0.5, 0.88, 0.24, 0.012
    fraction = math.max(0.0, math.min(1.0, fraction))
    DrawRect(x, y, w + 0.006, h + 0.008, 12, 17, 24, 220)
    DrawRect(x, y, w, h, 65, 73, 84, 230)
    if fraction > 0 then
        DrawRect(x - w / 2 + w * fraction / 2, y, w * fraction, h, 67, 184, 236, 255)
    end
    SetTextFont(4)
    SetTextScale(0.32, 0.32)
    SetTextColour(255, 255, 255, 255)
    SetTextCentre(true)
    SetTextOutline()
    BeginTextCommandDisplayText('STRING')
    AddTextComponentSubstringPlayerName(('Installing Airbag Kit  %d%%  |  X Cancel'):format(math.floor(fraction * 100)))
    EndTextCommandDisplayText(x, y - 0.034)
end

local function performInstall(asMechanic, targetVeh)
    if Installing then return end
    if type(AirbagCinematic) ~= 'table' or type(AirbagCinematic.run) ~= 'function' or type(Config.Cinematic) ~= 'table' then
        print('[rs-airbags install] ERROR: cinematic module/config missing; install the complete 1.0.20 resource.')
        notify('Airbag cinematic unavailable. Installation cancelled.', 'error')
        return
    end
    local ped = PlayerPedId()
    local veh = GetVehiclePedIsIn(ped, false)
    if not seatedForInstall(ped, veh) or (targetVeh and targetVeh ~= veh) then
        notify('Sit in the driver seat of the vehicle to install the Airbag Kit.', 'error')
        return
    end
    if not installSpeedOK(veh) then notify('Stop the vehicle before installing the Airbag Kit.', 'error'); return end
    if hasAirbagsInstalled(veh) then
        notify('This vehicle already has airbags installed.', 'inform')
        return
    end

    local netId = NetworkGetNetworkIdFromEntity(veh)
    if not netId or netId == 0 then notify('Vehicle is not networked.', 'error'); return end
    Installing, InstallDenied, InstallApproval, InstallVehicleNet = true, false, nil, netId
    TriggerServerEvent('rs-airbags:server:beginInstall', netId, asMechanic == true)
    local untilAt = GetGameTimer() + 5000
    while not InstallApproval and not InstallDenied and GetGameTimer() < untilAt do Wait(50) end
    if not InstallApproval or InstallDenied or InstallApproval.net ~= netId then
        if InstallApproval then TriggerServerEvent('rs-airbags:server:cancelInstall', InstallApproval.token) end
        Installing, InstallVehicleNet = false, nil
        if not InstallDenied then notify('Airbag installation authorization timed out.', 'error') end
        return
    end
    local token = InstallApproval.token
    InstallToken, InstallPed = token, ped
    local duration = Config.Item.InstallTimeMs or 5000
    print(('[rs-airbags install] 1.0.20 entering cinematic | net=%s duration=%d'):format(netId, duration))
    local voiceStarted = false
    local ran, okInstall = pcall(AirbagCinematic.run, ped, veh, InstallApproval.profile, duration, function()
        return InstallDenied or not seatedForInstall(ped, veh) or not installSpeedOK(veh)
            or NetworkGetNetworkIdFromEntity(veh) ~= netId
    end, function(fraction)
        if not voiceStarted then
            voiceStarted = true
            AirbagVoice.begin(token)
        end
        drawInstallProgress(fraction)
    end, false)
    if not ran then
        print('[rs-airbags install] cinematic error: '..tostring(okInstall))
        pcall(AirbagCinematic.stop, true)
        okInstall = false
    end
    print(('[rs-airbags install] cinematic result=%s'):format(tostring(okInstall == true)))
    Installing, InstallPed, InstallToken, InstallVehicleNet = false, nil, nil, nil
    InstallApproval = nil

    if not okInstall or InstallDenied then
        AirbagVoice.cancel(token)
        TriggerServerEvent('rs-airbags:server:cancelInstall', token)
        notify('Airbag installation cancelled. Kit not consumed.', 'error')
        return
    end
    AirbagVoice.awaitConfirmation(token)
    TriggerServerEvent('rs-airbags:server:completeInstall', netId, token)
end

RegisterNetEvent('rs-airbags:client:installApproved', function(netId, token, profile)
    if source ~= 65535 then return end
    if Installing and InstallVehicleNet == netId and not InstallDenied and not InstallApproval then
        InstallApproval = { net = netId, token = token, profile = profile }
    else
        TriggerServerEvent('rs-airbags:server:cancelInstall', token)
    end
end)
RegisterNetEvent('rs-airbags:client:installDenied', function()
    if source ~= 65535 then return end
    InstallDenied = true
end)
RegisterNetEvent('rs-airbags:client:startInstall', function(asMechanic)
    if source ~= 65535 then return end
    performInstall(asMechanic == true, nil)
end)


-- ACE-authorized preview uses the same scene but never reserves, consumes or installs a kit.
RegisterNetEvent('rs-airbags:cinema:preview', function(netId, token, profile)
    if source ~= 65535 then return end
    local ped = PlayerPedId()
    local veh = GetVehiclePedIsIn(ped, false)
    if Installing or AirbagCinematic.active() or not seatedForInstall(ped, veh) or not installSpeedOK(veh)
        or NetworkGetNetworkIdFromEntity(veh) ~= netId then
        TriggerServerEvent('rs-airbags:cinema:close', token)
        return
    end
    Installing = true
    AirbagCinematic.run(ped, veh, profile, 120000, function() return false end, function(_, scene)
        SetTextFont(4); SetTextScale(0.32, 0.32); SetTextColour(255,255,255,255); SetTextCentre(true); SetTextOutline()
        BeginTextCommandDisplayText('STRING')
        AddTextComponentSubstringPlayerName('AIRBAG CALIBRATION | F8: airbagadjust pause / resume / save | X Cancel')
        EndTextCommandDisplayText(0.5,0.85)
    end, true, token)
    Installing = false
end)

RegisterNetEvent('rs-airbags:client:startRemove', function()
    if source ~= 65535 then return end
    local veh = findClosestVehicle(4.0)
    if not veh then
        notify('Stand next to a vehicle to remove its airbag kit.', 'error')
        return
    end
    local netId = NetworkGetNetworkIdFromEntity(veh)
    if netId and netId ~= 0 then
        TriggerServerEvent('rs-airbags:server:removeAirbags', netId)
    end
end)

-- Optional ox_target global vehicle option for quick mechanic/player install
CreateThread(function()
    Wait(1500)
    if not Config.UseTarget then return end
    local itemName = (Config.Item and Config.Item.Name) or 'rs_airbag_kit'
    if GetResourceState('ox_target') == 'started' then
        pcall(function()
            exports.ox_target:addGlobalVehicle({
                {
                    name = 'rs_airbags_install_kit',
                    icon = 'fas fa-compress-arrows-alt',
                    label = 'Install Pneumatic Airbag Kit',
                    items = itemName,
                    distance = 2.5,
                    canInteract = function(entity)
                        return not Installing and seatedForInstall(PlayerPedId(), entity) and installSpeedOK(entity) and not hasAirbagsInstalled(entity)
                    end,
                    onSelect = function(data)
                        performInstall(false, data and data.entity)
                    end
                }
            })
        end)
    elseif GetResourceState('qb-target') == 'started' then
        pcall(function()
            exports['qb-target']:AddGlobalVehicle({ options = {{
                icon = 'fas fa-compress-arrows-alt', label = 'Install Pneumatic Airbag Kit', item = itemName,
                canInteract = function(entity) return not Installing and seatedForInstall(PlayerPedId(), entity) and installSpeedOK(entity) and not hasAirbagsInstalled(entity) end,
                action = function(entity) performInstall(false, entity) end,
            }}, distance = 2.5 })
        end)
    end
end)

-- ox_inventory client usable item export (see INSTALL.md)
exports('useAirbagKit', function(data)
    if Installing then return end
    local ped = PlayerPedId()
    local veh = GetVehiclePedIsIn(ped, false)
    if not seatedForInstall(ped, veh) then notify('Sit in the driver seat of the vehicle to install the Airbag Kit.', 'error'); return end
    if not installSpeedOK(veh) then notify('Stop the vehicle before installing the Airbag Kit.', 'error'); return end
    if GetResourceState('ox_inventory') == 'started' and data then
        exports.ox_inventory:useItem(data, function(used)
            if used then CreateThread(function() performInstall(false, nil) end) end
        end)
    else
        performInstall(false, nil)
    end
end)

exports('IsInstalled', function(veh)
    return hasAirbagsInstalled(veh)
end)

exports('GetAirbagHeight', function(veh)
    if not veh or not DoesEntityExist(veh) then return 0.0 end
    return TrackedHeights[veh] or GetVehicleSuspensionHeight(veh) or 0.0
end)

RegisterCommand('airbagstatus', function()
    local veh = findClosestVehicle(10.0)
    if not veh or veh == 0 then print('[rs-airbags] No vehicle nearby'); return end
    local netId = NetworkGetNetworkIdFromEntity(veh)
    print(('[rs-airbags] net=%s native=%.4f target=%s active=%s control=%s installed(local)=%s style=%s'):format(netId, GetVehicleSuspensionHeight(veh), tostring(TrackedHeights[veh]), tostring(ActiveAnimation[veh] ~= nil), tostring(NetworkHasControlOfEntity(veh)), tostring(hasAirbagsInstalled(veh)), PhysicsStyle))
    print(('[rs-airbags] show pushes=%d last=%s ageMs=%s up=%s down=%s'):format(BounceCount, BounceStatus, LastForceAt and tostring(GetGameTimer() - LastForceAt) or 'never', tostring(AirbagHoldUp), tostring(AirbagHoldDown)))
    AirbagCinematic.status()
    TriggerServerEvent('rs-airbags:server:diagnostic', netId)
end, false)
-- Opt-in, bounded F8 trace; never changes any control, statebag or save.
RegisterCommand('airbagtrace', function()
    if HeightTrace then HeightTrace = nil; print('[rs-airbags trace] stopped'); return end
    local veh = GetVehiclePedIsIn(PlayerPedId(), false)
    if veh == 0 or not DoesEntityExist(veh) then print('[rs-airbags trace] Sit in the vehicle first'); return end
    local t = {veh=veh, net=NetworkGetNetworkIdFromEntity(veh), total=0, paths={}, started=GetGameTimer()}
    HeightTrace = t
    print(('[rs-airbags trace] 20 seconds | resource=%s version=1.0.20 | raise, release, exit, return'):format(GetCurrentResourceName()))
    CreateThread(function()
        local previous = 0
        while HeightTrace == t and DoesEntityExist(veh) and NetworkGetNetworkIdFromEntity(veh) == t.net and GetGameTimer()-t.started < 20000 do
            local state = Entity(veh).state
            local legacy = state.rsAirbagState
            local st = state[STATE_KEY]
            if type(st) ~= 'table' then st = {} end
            local counts = {}
            local input = LocalInput[veh] or {}
            for path,count in pairs(t.paths) do counts[#counts+1] = path..':'..count end
            table.sort(counts)
            print(('[rs-airbags trace] ms=%d net=%s native=%.5f target=%s bag=%s mode=%s auto=%s drive=%s parked=%s writer=%s instance=%s seq=%s transition=%s reason=%s serverMs=%s legacyMode=%s legacyHeight=%s installed=%s ownerControl=%s driver=%s up=%s down=%s anim=%s writes=%d (+%d) last=%s cmd=%s actual=%s range=%s..%s paths=%s keys=%d sent=%s ack=%s echoes=%d actor=%s packet=%s'):format(
                GetGameTimer()-t.started, tostring(t.net), GetVehicleSuspensionHeight(veh), tostring(TrackedHeights[veh]), tostring(st.height), tostring(st.mode), tostring(st.auto), tostring(st.driveHeight), tostring(st.parked), tostring(st.writer), tostring(st.instance), tostring(st.seq), tostring(st.transition), tostring(st.reason), tostring(st.updatedAt), tostring(type(legacy)=='table' and legacy.mode), tostring(type(legacy)=='table' and legacy.height), tostring(st.installed), tostring(NetworkHasControlOfEntity(veh)), tostring(GetPedInVehicleSeat(veh,-1)==PlayerPedId()), tostring(AirbagHoldUp), tostring(AirbagHoldDown), tostring(ActiveAnimation[veh]~=nil), t.total, t.total-previous, tostring(t.lastPath), tostring(t.lastHeight), tostring(t.actualHeight), tostring(t.low), tostring(t.high), table.concat(counts,','), KeyStarts, tostring(input.seq), tostring(input.ack), input.echoes or 0, tostring(st.actor), tostring(st.inputSeq)))
            previous, t.paths, t.low, t.high = t.total, {}, nil, nil
            Wait(250)
        end
        if HeightTrace == t then HeightTrace = nil; print('[rs-airbags trace] finished') end
    end)
end, false)

RegisterNetEvent('rs-airbags:client:diagnostic', function(line) if source == 65535 then print('[rs-airbags server] ' .. tostring(line)) end end)
AddEventHandler('onResourceStop', function(name)
    if name ~= GetCurrentResourceName() then return end
    AirbagHoldUp, AirbagHoldDown = false, false
    if InstallToken then TriggerServerEvent('rs-airbags:server:cancelInstall', InstallToken) end
    AirbagVoice.stop()
    AirbagCinematic.stop(true)
    if GetResourceState('ox_target') == 'started' then pcall(function() exports.ox_target:removeGlobalVehicle('rs_airbags_install_kit') end) end
    if GetResourceState('qb-target') == 'started' then pcall(function() exports['qb-target']:RemoveGlobalVehicle('Install Pneumatic Airbag Kit') end) end
end)

print('[rs-airbags install] 1.0.20 main handler loaded | cinematic='..tostring(type(AirbagCinematic)=='table' and type(AirbagCinematic.run)=='function' and type(Config.Cinematic)=='table'))

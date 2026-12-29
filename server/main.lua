--[[
    rs-airbags v1.0.20 :: Server Authority, Persistence & Multi-Framework Bridge
    - Self-contained Qbox / QBCore / ESX / Standalone + ox_inventory / qb-inventory / qs-inventory
    - Purchased vehicle identity with synchronous KVP persistence for installed status and exact stance
    - Server-validated statebag replication & rate-limited PTFX broadcast within same routing bucket
]]

local PlateStore = {}
local SmokeCooldowns = {}
local RESOURCE = GetCurrentResourceName()
local VERSION = GetResourceMetadata(RESOURCE, 'version', 0)
local STATE_KEY = 'rsStandaloneAirbagState'
local INSTANCE = ('%s:%d:%d'):format(RESOURCE, os.time(), GetGameTimer())
local publishSequence = 0

local Records, Pending, Locks, Limits, Dirty = {}, {}, {}, {}, {}
local sequence = 0
local Starting = {}
local function allow(src, action, interval)
    local now = GetGameTimer()
    Limits[src] = Limits[src] or {}
    local previous = Limits[src][action]
    if previous and now - previous < interval then return false end
    Limits[src][action] = now
    return true
end
local KVP_PREFIX = 'rs_airbags_v2:'
local Owned, Bindings, Checking, RecentDriver, IdentityLocks, LiveKeys = {}, {}, {}, {}, {}, {}

local function started(name)
    return name and GetResourceState(name) == 'started'
end

local function clamp(v, lo, hi)
    local n = tonumber(v)
    if not n or n ~= n or n == math.huge or n == -math.huge then return lo end
    if n < lo then return lo end
    if n > hi then return hi end
    return n
end

local function cleanPlate(raw)
    return tostring(raw or ''):match('^%s*(.-)%s*$'):upper()
end
local function modelHash(v)
    local n = tonumber(v)
    if not n and type(v) == 'string' and v ~= '' then n = GetHashKey(v) end
    return n and math.tointeger(n) and (math.tointeger(n) & 0xffffffff) or nil
end
local function loadPersisted(key)
    if not key then return nil end
    if PlateStore[key] ~= nil then return PlateStore[key] or nil end
    local raw = GetResourceKvpString(key)
    local ok, decoded = pcall(json.decode, raw or '')
    -- Recover the player's stored pre-parking height from v1.0.13–1.0.16.
    -- Leave the KVP untouched until the next normal validated save.
    if ok and type(decoded) == 'table' and decoded.installed == true and decoded.parked == true and decoded.parkSchema ~= 1 then
        local h = decoded.driveHeight
        if type(h) == 'number' and h == h and math.abs(h) ~= math.huge then
            decoded.height = clamp(h, Config.Airbags.MinHeight, Config.Airbags.MaxHeight)
            local m = decoded.driveMode
            decoded.mode = (m == 'bagged' or m == 'drive' or m == 'lift' or m == 'custom') and m or 'custom'
        end
    end
    PlateStore[key] = ok and type(decoded) == 'table' and decoded or false
    return PlateStore[key] or nil
end

-- ============================================================================
-- Self-Contained Framework & Inventory Adapters (Zero external bridge needed)
-- ============================================================================
local QB, ESX

local function getFramework()
    if started('qbx_core') then return 'qbox' end
    if started('qb-core') then return 'qbcore' end
    if started('es_extended') then return 'esx' end
    return 'standalone'
end

local function getQB()
    if QB then return QB end
    if started('qb-core') then
        local ok, obj = pcall(function() return exports['qb-core']:GetCoreObject() end)
        if ok then QB = obj end
    end
    return QB
end

local function getESX()
    if ESX then return ESX end
    if started('es_extended') then
        local ok, obj = pcall(function() return exports.es_extended:getSharedObject() end)
        if ok then ESX = obj end
    end
    return ESX
end

local function getPlayer(src)
    local fw = getFramework()
    if fw == 'qbox' then
        local ok, p = pcall(function() return exports.qbx_core:GetPlayer(src) end)
        if ok then return p end
    elseif fw == 'qbcore' then
        local qb = getQB()
        if qb and qb.Functions and qb.Functions.GetPlayer then
            return qb.Functions.GetPlayer(src)
        end
    elseif fw == 'esx' then
        local esx = getESX()
        if esx and esx.GetPlayerFromId then
            return esx.GetPlayerFromId(src)
        end
    end
    return nil
end

local function getPlayerJob(src)
    local p = getPlayer(src)
    if not p then return nil end
    if p.PlayerData and p.PlayerData.job then
        return type(p.PlayerData.job) == 'table' and p.PlayerData.job.name or tostring(p.PlayerData.job)
    end
    if p.getJob then
        local ok, j = pcall(p.getJob)
        if ok and j then
            return type(j) == 'table' and j.name or tostring(j)
        end
    end
    return nil
end

local function isMechanic(src)
    if IsPlayerAceAllowed(src, 'rs.airbags.mechanic') then return true end
    local job = getPlayerJob(src)
    if not job then return false end
    return Config.MechanicJobs and Config.MechanicJobs[tostring(job):lower()] == true
end

local function notify(src, msg, kind)
    TriggerClientEvent('rs-airbags:client:notify', src, tostring(msg or ''), kind or 'inform')
end

local function itemCount(src, itemName)
    if started('ox_inventory') then
        local ok, count = pcall(function() return exports.ox_inventory:GetItemCount(src, itemName) end)
        return ok and (tonumber(count) or 0) or 0
    end
    local p = getPlayer(src)
    if p and p.Functions and p.Functions.GetItemByName then
        local item = p.Functions.GetItemByName(itemName)
        return item and (tonumber(item.amount or item.count) or 0) or 0
    end
    if p and p.getInventoryItem then
        local ok, item = pcall(p.getInventoryItem, itemName)
        return ok and item and (tonumber(item.count or item.amount) or 0) or 0
    end
    return 0
end
local function hasItem(src, itemName) return itemCount(src, itemName) > 0 end

local function removeItem(src, itemName, amount)
    amount = math.max(1, math.floor(tonumber(amount) or 1))
    if started('ox_inventory') then
        local ok, removed = pcall(function() return exports.ox_inventory:RemoveItem(src, itemName, amount) end)
        return ok and removed == true
    end
    local p = getPlayer(src)
    if p and p.Functions and p.Functions.RemoveItem then
        local ok, removed = pcall(p.Functions.RemoveItem, itemName, amount)
        return ok and removed == true
    end
    if p and p.removeInventoryItem then
        local before = itemCount(src, itemName)
        if before < amount then return false end
        local ok = pcall(p.removeInventoryItem, itemName, amount)
        return ok and itemCount(src, itemName) == before - amount
    end
    return false
end

-- Register usable item across Qbox / QBCore / ESX (ox_inventory uses client export in items.lua)
local function registerUsable()
    local itemName = (Config.Item and Config.Item.Name) or 'rs_airbag_kit'
    local fw = getFramework()
    if started('ox_inventory') then
        -- ox uses its client export; avoid registering a second usable route.
    elseif fw == 'qbox' and started('qbx_core') then
        pcall(function()
            exports.qbx_core:CreateUseableItem(itemName, function(source)
                TriggerClientEvent('rs-airbags:client:startInstall', source, false)
            end)
        end)
    elseif fw == 'qbcore' then
        local qb = getQB()
        if qb and qb.Functions and qb.Functions.CreateUseableItem then
            qb.Functions.CreateUseableItem(itemName, function(source)
                TriggerClientEvent('rs-airbags:client:startInstall', source, false)
            end)
        end
    elseif fw == 'esx' then
        local esx = getESX()
        if esx and esx.RegisterUsableItem then
            esx.RegisterUsableItem(itemName, function(source)
                TriggerClientEvent('rs-airbags:client:startInstall', source, false)
            end)
        end
    end
    print(('[rs-airbags] v1.0.20 ready | framework=%s | inventory=%s | item=%s'):format(
        fw, started('ox_inventory') and 'ox_inventory' or 'framework', itemName
    ))
end
CreateThread(function() Wait(1000); registerUsable() end)
AddEventHandler('onResourceStart', function(name)
    if name == 'qb-core' or name == 'qbx_core' or name == 'es_extended' or name == 'ox_inventory' then
        QB, ESX = nil, nil
        SetTimeout(1000, registerUsable)
    end
end)

-- ============================================================================
-- Vehicle Validation & Authoritative Statebag Helpers
-- ============================================================================
local function resolveVehicle(netId)
    if type(netId) ~= 'number' or netId ~= netId or netId < 1 or netId > 65535 or netId % 1 ~= 0 then return nil end
    local veh = NetworkGetEntityFromNetworkId(netId)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return nil end
    if GetEntityType(veh) ~= 2 then return nil end
    return veh
end

local function isDriverOf(src, veh)
    local ped = GetPlayerPed(src)
    if not ped or ped == 0 or not DoesEntityExist(ped) then return false end
    return GetPlayerRoutingBucket(src) == GetEntityRoutingBucket(veh) and GetEntityHealth(ped) > 0 and GetPedInVehicleSeat(veh, -1) == ped
end

local function isNearVehicle(src, veh, maxDist)
    local ped = GetPlayerPed(src)
    if not ped or ped == 0 or not DoesEntityExist(ped) or GetEntityHealth(ped) <= 0 then return false end
    if GetPlayerRoutingBucket(src) ~= GetEntityRoutingBucket(veh) then return false end
    local pCoords = GetEntityCoords(ped)
    local vCoords = GetEntityCoords(veh)
    return #(pCoords - vCoords) <= (maxDist or 5.0)
end

-- Ownership is derived from server records, never a replicated vehicle flag.
local function playerIdentity(src)
    local p = getPlayer(src)
    if p and p.PlayerData then return p.PlayerData.citizenid end
    if p then return p.identifier or (p.getIdentifier and p.getIdentifier()) end
    if getFramework() == 'standalone' then return GetPlayerIdentifierByType(src, 'license') end
end
local function trustedCaller()
    local caller = GetInvokingResource()
    return caller and Config.Ownership.TrustedResources[caller] == true
end
local function signature(veh)
    if not DoesEntityExist(veh) then return nil end
    return cleanPlate(GetVehicleNumberPlateText(veh)), modelHash(GetEntityModel(veh)), NetworkGetNetworkIdFromEntity(veh)
end
local function matches(r, plate, model, net)
    return r and r.plate == plate and r.model == model and r.net == net
end
local function currentOwnership(veh)
    local plate, model, net = signature(veh)
    local o = Owned[veh]
    if not plate or not matches(o, plate, model, net) or not o.owner or not o.key or o.framework ~= getFramework() then return nil end
    if o.framework ~= "standalone" and not (o.framework == "qbox" and started("qbx_vehicles")) and not started("oxmysql") then return nil end
    if GetGameTimer() - o.checked > Config.Ownership.RefreshMs * 2 or LiveKeys[o.key] ~= veh then return nil end
    return o
end
local function lookupOwnership(veh, plate, model, net)
    local fw = getFramework()
    local binding = Bindings[veh]
    if not matches(binding, plate, model, net) then binding = nil end
    if Config.Ownership.RequireTrustedBinding and not binding then return nil end
    if fw == 'standalone' then
        if binding then return binding.owner, KVP_PREFIX .. 'custom:' .. binding.id .. ':' .. model end
        return nil
    end
    local row, id, owner, hash
    if fw == 'qbox' and started('qbx_vehicles') then
        id = exports.qbx_vehicles:GetVehicleIdByPlate(plate)
        if not id then return nil end
        row = exports.qbx_vehicles:GetPlayerVehicle(id)
        if not row or not row.props or cleanPlate(row.props.plate) ~= plate then return nil end
        owner, hash = row.citizenid, modelHash(row.modelName or row.props.model)
    elseif started('oxmysql') then
        local rows
        if fw == 'esx' then
            rows = exports.oxmysql:query_async('SELECT owner, plate, vehicle FROM owned_vehicles WHERE plate = ? LIMIT 2', {plate})
        else
            rows = exports.oxmysql:query_async('SELECT id, citizenid, plate, vehicle, hash FROM player_vehicles WHERE plate = ? LIMIT 2', {plate})
        end
        if type(rows) ~= 'table' or #rows ~= 1 then return nil end
        row = rows[1]
        if cleanPlate(row.plate) ~= plate then return nil end
        if fw == 'esx' then
            local props = type(row.vehicle) == 'table' and row.vehicle or json.decode(row.vehicle or '')
            owner, hash = row.owner, props and modelHash(props.model)
        else
            id, owner, hash = row.id, row.citizenid, modelHash(row.hash or row.vehicle)
        end
    else return nil end
    if type(owner) ~= 'string' or owner == '' or hash ~= model then return nil end
    if binding and (binding.owner ~= owner or (id and binding.id ~= tostring(id))) then return nil end
    if id then return owner, KVP_PREFIX .. fw .. ':' .. tostring(id) .. ':' .. model end
    -- Stock ESX has no immutable vehicle ID. Owner+plate+model is the fallback.
    if fw == 'esx' then return owner, KVP_PREFIX .. 'esx:' .. #owner .. ':' .. owner .. ':' .. plate .. ':' .. model end
end
local function refreshOwnership(veh, force)
    local plate, model, net = signature(veh)
    if not plate or plate == '' or not model or net == 0 then return nil end
    local old = Owned[veh]
    if not force and matches(old, plate, model, net) and old.framework == getFramework() and GetGameTimer() - old.checked < Config.Ownership.RefreshMs then return currentOwnership(veh) end
    if Checking[veh] then return nil end
    local framework = getFramework()
    local ticket = {}; Checking[veh] = ticket
    local ok, owner, key = pcall(lookupOwnership, veh, plate, model, net)
    if Checking[veh] ~= ticket then return nil end
    Checking[veh] = nil
    local p2, m2, n2 = signature(veh)
    if p2 ~= plate or m2 ~= model or n2 ~= net or getFramework() ~= framework then return nil end
    if old and old.key and LiveKeys[old.key] == veh and old.key ~= key then LiveKeys[old.key] = nil end
    if ok and key then
        local other = LiveKeys[key]
        if other and other ~= veh and DoesEntityExist(other) then
            local op, om, on = signature(other)
            if matches(Owned[other], op, om, on) then owner, key = nil, nil end
        end
        -- A pending installation reserves the persistent identity, even if its entity disappears.
        if key and IdentityLocks[key] then
            local p = Pending[IdentityLocks[key]]
            if p and p.veh ~= veh then owner, key = nil, nil end
        end
        if key then LiveKeys[key] = veh end
    end
    Owned[veh] = {plate=plate, model=model, net=net, checked=GetGameTimer(), framework=framework, owner=ok and owner or nil, key=ok and key or nil}
    if not ok and Config.Debug then print('[rs-airbags] ownership lookup failed: '..tostring(owner)) end
    return currentOwnership(veh)
end
local function identity(veh)
    local o = currentOwnership(veh)
    return o and o.key
end
local function getRecord(veh)
    local key = identity(veh)
    local r = Records[veh]
    if r and r.key == key and r.net == NetworkGetNetworkIdFromEntity(veh) then return r end
    local saved = loadPersisted(key)
    r = { key = key, net = NetworkGetNetworkIdFromEntity(veh), installed = saved and saved.installed == true or false,
        height = clamp(saved and saved.height or 0.0, Config.Airbags.MinHeight, Config.Airbags.MaxHeight), mode = saved and type(saved.mode) == 'string' and saved.mode or 'drive',
        parked = saved and saved.parkSchema == 1 and saved.parked == true and (Config.AutoPark or {}).Enabled ~= false or false }
    Records[veh] = r
    return r
end
local function isVehicleAirbagInstalled(veh)
    return identity(veh) ~= nil and getRecord(veh).installed == true
end
local function flush(veh, r)
    if not r or not r.key then return end
    -- Preserve the driving height and park flag separately; use captured identity.
    if r.installed then
        local data = { installed = true, height = r.height, mode = r.mode, parked = r.parked == true, parkSchema = 1 }
        PlateStore[r.key] = data
        SetResourceKvp(r.key, json.encode(data))
    else
        PlateStore[r.key] = false
        DeleteResourceKvp(r.key)
    end
    Dirty[veh] = nil
end
local function parkingHeight(veh)
    local cfg = Config.AutoPark or {}
    local model = modelHash(GetEntityModel(veh))
    for key, value in pairs(cfg.ModelHeights or {}) do
        if modelHash(key) == model and type(value) == 'number' and value == value and math.abs(value) ~= math.huge then
            return clamp(value, Config.Airbags.MinHeight, Config.Airbags.MaxHeight)
        end
    end
    return Config.Airbags.MaxHeight
end
local function visibleHeight(veh, r)
    if r.parked then return parkingHeight(veh) end
    return r.height
end
local function publishHeight(veh, r, live, direction, auto, reason, actor, inputSeq)
    publishSequence = publishSequence + 1
    local payload = {
        installed = r.installed == true,
        height = visibleHeight(veh, r),
        mode = r.parked and 'bagged' or r.mode,
        driveHeight = r.height, driveMode = r.mode, parked = r.parked == true,
        live = live == true, dir = direction or 0, auto = auto,
        actor = actor, inputSeq = inputSeq,
        writer = RESOURCE .. ':' .. VERSION, instance = INSTANCE,
        seq = publishSequence, transition = auto and publishSequence or nil,
        reason = reason, updatedAt = GetGameTimer(),
    }
    r.hydrated, r.payload = true, payload
    local state = Entity(veh).state
    local legacy = state.rsAirbagState
    if type(legacy) == 'table' and (
        (type(legacy.writer) == 'string' and legacy.writer:sub(1, #RESOURCE + 1) == RESOURCE .. ':')
        or (r.installed and state.rs_airbags_installed == true and state.rs_lscustoms_airbags ~= true
            and legacy.mode == 'custom' and legacy.writer == nil)
    ) then
        -- Retire the old standalone packet on vehicles with an existing kit.
        -- Leave an independently installed LS Customs kit's packet with its owner.
        state:set('rsAirbagState', nil, true)
    end
    if state.rs_airbags_installed ~= payload.installed then
        state:set('rs_airbags_installed', payload.installed, true)
    end
    state:set(STATE_KEY, payload, true)
    if Config.Debug or GetConvarInt('rs_airbags_trace', 0) == 1 then
        print(('[rs-airbags write] writer=%s instance=%s net=%s seq=%d transition=%s reason=%s ms=%d target=%.5f drive=%.5f parked=%s actor=%s input=%s'):format(
            payload.writer, INSTANCE, tostring(r.net), payload.seq, tostring(payload.transition), tostring(reason),
            payload.updatedAt, payload.height, r.height, tostring(r.parked), tostring(actor), tostring(inputSeq)))
    end
    return payload
end
local function applyVehicleAirbagState(veh, installed, height, mode, live, direction, actor, inputSeq)
    local r = getRecord(veh)
    if not r.key then return nil end
    r.installed = installed == true
    r.height = clamp(height or 0.0, Config.Airbags.MinHeight, Config.Airbags.MaxHeight)
    r.mode = tostring(mode or 'custom')
    r.parked = false
    local payload = publishHeight(veh, r, live, direction, nil, actor and (live and 'manual' or 'manual-final') or mode, actor, inputSeq)
    flush(veh, r)
    return payload
end

local function broadcastSmoke(src, netId, veh, direction)
    if not (Config.Particles and Config.Particles.Enabled) then return end
    if direction ~= 1 and direction ~= -1 then return end

    local now = GetGameTimer()
    local interval = math.max(120, tonumber(Config.Particles.EmitIntervalMs) or 240)
    if SmokeCooldowns[src] and (now - SmokeCooldowns[src]) < interval then
        return
    end
    SmokeCooldowns[src] = now

    local vCoords = GetEntityCoords(veh)
    local vBucket = GetEntityRoutingBucket(veh)
    local radius = tonumber(Config.Particles.SyncRadius) or 65.0

    for _, rawId in ipairs(GetPlayers()) do
        local target = tonumber(rawId)
        if target and GetPlayerRoutingBucket(target) == vBucket then
            local tPed = GetPlayerPed(target)
            if tPed and tPed ~= 0 and DoesEntityExist(tPed) then
                if #(GetEntityCoords(tPed) - vCoords) <= radius then
                    TriggerClientEvent('rs-airbags:client:smokeFx', target, netId, direction)
                end
            end
        end
    end
end

-- ============================================================================
-- Network Events
-- ============================================================================

-- Restore persisted installed status + exact saved height when a vehicle spawns/streams
local function hydrate(veh)
    local o = refreshOwnership(veh, false)
    if Checking[veh] or not DoesEntityExist(veh) then return end
    local r = getRecord(veh)
    local state = Entity(veh).state
    local current = state[STATE_KEY]
    if o and r.installed then
        if not r.payload then
            publishHeight(veh, r, false, 0, nil, 'hydrate')
        elseif type(current) ~= 'table' or current.instance ~= INSTANCE or current.seq ~= r.payload.seq then
            -- Restore the same snapshot. A repair cannot create an animation.
            state:set(STATE_KEY, r.payload, true)
        end
    elseif state.rs_airbags_installed == true or (type(current) == 'table' and current.installed == true) then
        r.installed, r.parked, r.height, r.mode = false, false, 0.0, 'stock'
        publishHeight(veh, r, false, 0, nil, 'invalidate')
    end
end
RegisterNetEvent('rs-airbags:server:syncPlate', function(netId)
    local src = source
    if not allow(src, 'hydrate', 100) then return end
    local veh = resolveVehicle(netId)
    if not veh or not isNearVehicle(src, veh, 95.0) then return end
    hydrate(veh)
end)

-- Server observes the seat; no client-supplied parking height or extra native writer.
local function autoParkStep(veh, r, now, cfg)
    if not r.installed or not r.hydrated or not r.key or identity(veh) ~= r.key or Locks[veh] or IdentityLocks[r.key] then return end
    local seat = GetPedInVehicleSeat(veh, -1)
    if seat and seat ~= 0 then
        r.hadDriver, r.emptySince, r.stationarySince = true, nil, nil
        if r.parked then
            r.parked = false
            publishHeight(veh, r, false, 0, 'raise', 'driver-return')
            flush(veh, r)
        end
        return
    end
    if seat ~= 0 or not r.hadDriver or r.parked then return end
    r.emptySince = r.emptySince or now
    if GetEntitySpeed(veh) > (cfg.MaxParkSpeedMps or 0.5) then r.stationarySince = nil; return end
    r.stationarySince = r.stationarySince or now
    if now - r.emptySince < (cfg.ExitDelayMs or 1250) or now - r.stationarySince < (cfg.StationaryMs or 500) then return end
    r.parked = true
    publishHeight(veh, r, false, 0, 'park', 'driver-exit')
    flush(veh, r)
end
CreateThread(function()
    while true do
        Wait(200)
        local cfg = Config.AutoPark or {}
        if cfg.Enabled ~= false then
            local now = GetGameTimer()
            for veh, r in pairs(Records) do
                if DoesEntityExist(veh) then autoParkStep(veh, r, now, cfg) end
            end
        end
    end
end)

-- Real-time keyboard UP / DOWN height update + smoke PTFX broadcast
RegisterNetEvent('rs-airbags:server:setHeight', function(netId, height, finalCommit, direction, inputSeq)
    local src = source
    if type(height) ~= 'number' or height ~= height or math.abs(height) == math.huge or type(finalCommit) ~= 'boolean' then return end
    if type(inputSeq) ~= 'number' or inputSeq < 1 or inputSeq > 2147483647 or inputSeq % 1 ~= 0 then return end
    if not allow(src, finalCommit and 'commit' or 'height', 100) then return end
    local veh = resolveVehicle(netId)
    if not veh or Locks[veh] or not isVehicleAirbagInstalled(veh) or IdentityLocks[identity(veh)] then return end
    height = clamp(height, Config.Airbags.MinHeight, Config.Airbags.MaxHeight)

    local r = getRecord(veh)
    r.inputSequences = r.inputSequences or {}
    if inputSeq <= (r.inputSequences[src] or 0) then return end
    local driving = isDriverOf(src, veh)
    if driving then
        r.hadDriver, r.emptySince, r.stationarySince = true, nil, nil
        if not finalCommit then RecentDriver[veh] = {src=src, at=GetGameTimer(), key=identity(veh), height=height} end
    else
        local last = RecentDriver[veh]
        if not finalCommit or not last or last.src ~= src or last.key ~= identity(veh) or GetGameTimer()-last.at > 1000
            or GetPedInVehicleSeat(veh,-1) ~= 0 or not isNearVehicle(src,veh,5.0) or math.abs(height-last.height) > 0.025 then return end
    end
    r.inputSequences[src] = inputSeq
    if finalCommit then
        RecentDriver[veh] = nil
        if Config.Debug then print(('[rs-airbags %s final] net=%s src=%s height=%.5f'):format(GetCurrentResourceName(), netId, src, height)) end
    end
    local dir = tonumber(direction) or 0
    if dir ~= -1 and dir ~= 1 then dir = 0 end

    if r.parked and not driving then
        r.height, r.mode = height, 'custom'
        flush(veh, r)
    else
        applyVehicleAirbagState(veh, true, height, 'custom', finalCommit ~= true, dir, src, inputSeq)
    end
    if dir ~= 0 then
        broadcastSmoke(src, netId, veh, dir)
    end
end)

-- Preset glide (bagged / drive / lift / toggle)
RegisterNetEvent('rs-airbags:server:setMode', function(netId, mode)
    local src = source
    if type(mode) ~= 'string' or #mode > 16 or not allow(src, 'mode', 250) then return end
    local veh = resolveVehicle(netId)
    if not veh or Locks[veh] or not isDriverOf(src, veh) or IdentityLocks[identity(veh)] then return end
    RecentDriver[veh] = nil
    if not isVehicleAirbagInstalled(veh) then
        notify(src, 'This vehicle does not have an airbag kit installed.', 'error')
        return
    end

    local presets = (Config.Airbags and Config.Airbags.Presets) or { bagged = 0.060, drive = 0.0, lift = -0.075 }
    local cur = getRecord(veh)
    local curMode = tostring(cur.mode or 'drive')
    local curH = tonumber(cur.height) or 0.0

    mode = tostring(mode or 'toggle'):lower()
    if mode == 'toggle' then
        if curMode == 'bagged' then
            mode = 'drive'
        elseif curMode == 'drive' then
            mode = 'lift'
        else
            mode = 'bagged'
        end
    end

    local targetH = presets[mode]
    if targetH == nil then
        return
    end

    local dir = 0
    if targetH > curH + 0.002 then dir = 1
    elseif targetH < curH - 0.002 then dir = -1 end

    applyVehicleAirbagState(veh, true, targetH, mode, false, dir)
    if dir ~= 0 then
        broadcastSmoke(src, netId, veh, dir)
    end
end)

-- Show FX at maximum lift: no persistence writes or separate hop mode.
RegisterNetEvent('rs-airbags:server:showFx', function(netId)
    local src = source
    local cfg = Config.Physics or {}
    if cfg.Enabled == false or not allow(src, 'showFx', 200) then return end
    local veh = resolveVehicle(netId)
    if not veh or not isDriverOf(src, veh) or not isVehicleAirbagInstalled(veh) or Locks[veh] then return end
    if NetworkGetEntityOwner(veh) ~= src or GetEntitySpeed(veh) * 2.236936 > clamp(cfg.MaxForceSpeedMph or 35.0, 0.0, 35.0) then return end
    if type(GetVehicleType) == 'function' and GetVehicleType(veh) ~= 'automobile' then return end
    broadcastSmoke(src, netId, veh, -1)
end)

-- Two-phase install: reserve first, consume only after server-verified elapsed time.
local function release(src)
    local p = Pending[src]
    if p then
        if Locks[p.veh] == src then Locks[p.veh] = nil end
        if IdentityLocks[p.key] == src then IdentityLocks[p.key] = nil end
        Pending[src] = nil
    end
end
local function installPosition(src, veh)
    if not veh or not isDriverOf(src, veh) then return false, 'Sit in the driver seat of the vehicle while alive.' end
    local ped = GetPlayerPed(src)
    if GetVehiclePedIsIn(ped, false) ~= veh then return false, 'Remain in the same driver seat.' end
    if GetEntitySpeed(veh) > (Config.Item.MaxInstallSpeedMps or 0.5) then return false, 'Stop the vehicle before installing the kit.' end
    return true
end
local function eligible(src, veh, mech)
    local positionOK, reason = installPosition(src, veh)
    if not positionOK then return false, reason end
    if type(GetVehicleType) == 'function' and GetVehicleType(veh) ~= 'automobile' then return false, 'Only automobiles support this kit.' end
    local o = currentOwnership(veh)
    if not o then return false, 'Only verified purchased vehicles can receive airbags.' end
    if not mech and playerIdentity(src) ~= o.owner then return false, 'You must own this purchased vehicle.' end
    if mech and not isMechanic(src) then return false, 'Mechanic permission required.' end
    if isVehicleAirbagInstalled(veh) then return false, 'Airbags already available on this vehicle.' end
    if not (mech and not Config.MechanicRequiresItem) and not hasItem(src, Config.Item.Name) then
        return false, 'You need a ' .. Config.Item.Label .. '.'
    end
    return true
end
RegisterNetEvent('rs-airbags:server:beginInstall', function(netId, asMechanic)
    local src = source
    if type(AirbagCinematicServer) ~= 'table' or type(AirbagCinematicServer.profile) ~= 'function' or type(Config.Cinematic) ~= 'table' then
        notify(src, 'Airbag cinematic unavailable. Installation cancelled.', 'error'); TriggerClientEvent('rs-airbags:client:installDenied', src); return
    end
    if not allow(src, 'begin', 500) or Pending[src] or Starting[src] then return end
    if type(asMechanic) ~= 'boolean' then TriggerClientEvent('rs-airbags:client:installDenied', src); return end
    local veh = resolveVehicle(netId)
    local mech = asMechanic == true
    local positionOK, reason = installPosition(src, veh)
    if not positionOK or Locks[veh] then notify(src, reason or 'Vehicle unavailable or installation in progress.', 'error'); TriggerClientEvent('rs-airbags:client:installDenied', src); return end
    local ticket = {veh=veh, since=GetGameTimer()}; Starting[src] = ticket; Locks[veh] = src
    local verified = refreshOwnership(veh, true)
    if Starting[src] ~= ticket then return end
    Starting[src] = nil
    if Locks[veh] ~= src then return end
    Locks[veh] = nil
    local ok, reason = eligible(src, veh, mech)
    if not verified then ok, reason = false, "Ownership verification unavailable." end
    if not ok then notify(src, reason, 'error'); TriggerClientEvent('rs-airbags:client:installDenied', src); return end
    if Locks[veh] or IdentityLocks[identity(veh)] then notify(src, 'Another installation is in progress.', 'error'); TriggerClientEvent('rs-airbags:client:installDenied', src); return end
    sequence = sequence + 1
    Pending[src] = { veh = veh, net = netId, key = identity(veh), owner = currentOwnership(veh).owner, token = sequence, since = GetGameTimer(), mech = mech }
    Locks[veh] = src
    IdentityLocks[Pending[src].key] = src
    TriggerClientEvent('rs-airbags:client:installApproved', src, netId, sequence, AirbagCinematicServer.profile(veh))
end)
RegisterNetEvent('rs-airbags:server:cancelInstall', function(token)
    local p = Pending[source]
    if p and not p.completing and p.token == token then release(source) end
end)
RegisterNetEvent('rs-airbags:server:completeInstall', function(netId, token)
    local src = source
    local p = Pending[src]
    if not p or p.completing or p.token ~= token or p.net ~= netId then return end
    local elapsed = GetGameTimer() - p.since
    if elapsed < Config.Item.InstallTimeMs or elapsed > Config.Item.InstallTimeMs + 15000 then release(src); notify(src, 'Installation timing invalid.', 'error'); return end
    local veh = resolveVehicle(netId)
    p.completing = true
    local verified = veh and refreshOwnership(veh, true)
    if Pending[src] ~= p then return end
    if p.disconnected or not verified then release(src); return end
    local ok, reason = eligible(src, veh, p.mech)
    if not ok or veh ~= p.veh or identity(veh) ~= p.key or currentOwnership(veh).owner ~= p.owner then release(src); notify(src, reason or 'Vehicle changed.', 'error'); return end
    local consume = Config.Item.ConsumeOnInstall ~= false and not (p.mech and not Config.MechanicRequiresItem)
    if consume and not removeItem(src, Config.Item.Name, 1) then release(src); notify(src, 'Inventory rejected installation.', 'error'); return end
    -- Inventory may yield; persist against the reserved purchased ID even if the entity despawns.
    local data = {installed=true,height=0.0,mode='drive'}
    SetResourceKvp(p.key,json.encode(data)); PlateStore[p.key] = data
    if DoesEntityExist(veh) and identity(veh) == p.key then applyVehicleAirbagState(veh, true, 0.0, 'drive', false, 0) end
    release(src)
    if not p.disconnected then
        TriggerClientEvent('rs-airbags:client:voiceInstalled', src, token)
        notify(src, 'Pneumatic Airbag Kit installed! Hold Arrow UP / DOWN to adjust stance.', 'success')
    end
end)
CreateThread(function()
    while true do
        Wait(250)
        local now = GetGameTimer()
        -- Do not leave a vehicle reserved forever if a database adapter stalls.
        for src, ticket in pairs(Starting) do
            if now - ticket.since > 5000 then
                Starting[src] = nil
                if Locks[ticket.veh] == src then Locks[ticket.veh] = nil end
                TriggerClientEvent('rs-airbags:client:installDenied', src)
            end
        end
        for src, p in pairs(Pending) do
            if not p.completing then
                local veh = resolveVehicle(p.net)
                if veh ~= p.veh or not eligible(src, veh, p.mech) or now - p.since > Config.Item.InstallTimeMs + 15000 then
                    release(src)
                    TriggerClientEvent('rs-airbags:client:installDenied', src)
                end
            end
        end
        for veh, at in pairs(Dirty) do
            if now - at >= 1000 or not DoesEntityExist(veh) then flush(veh, Records[veh]); Dirty[veh] = nil end
        end
    end
end)
AddEventHandler('entityRemoved', function(veh)
    if Dirty[veh] then flush(veh, Records[veh]) end
    local o = Owned[veh]; if o and o.key and LiveKeys[o.key] == veh then LiveKeys[o.key] = nil end
    Records[veh], Dirty[veh], Owned[veh], Bindings[veh], Checking[veh], RecentDriver[veh] = nil, nil, nil, nil, nil, nil
    if Locks[veh] and not (Pending[Locks[veh]] or {}).completing then release(Locks[veh]); Locks[veh] = nil end
end)
AddEventHandler('onResourceStop', function(name)
    if name ~= GetCurrentResourceName() then return end
    for veh in pairs(Dirty) do flush(veh, Records[veh]) end
end)

-- Mechanic remove airbags
RegisterNetEvent('rs-airbags:server:removeAirbags', function(netId)
    local src = source
    if not allow(src, 'remove', 500) then return end
    if not isMechanic(src) then
        notify(src, 'Only a mechanic can remove an airbag kit.', 'error')
        return
    end
    local veh = resolveVehicle(netId)
    if not veh or not isNearVehicle(src, veh, 5.0) then
        notify(src, 'Move closer to the vehicle.', 'error')
        return
    end

    local ped = GetPlayerPed(src)
    local actor = playerIdentity(src)
    if Locks[veh] or not refreshOwnership(veh, true) or GetPlayerPed(src) ~= ped or playerIdentity(src) ~= actor or not isNearVehicle(src, veh, 5.0) or not isMechanic(src) or Locks[veh] or IdentityLocks[identity(veh)] or not isVehicleAirbagInstalled(veh) then notify(src, 'No verified installed kit or installation in progress.', 'error'); return end
    applyVehicleAirbagState(veh, false, 0.0, 'stock', false, 0)
    notify(src, 'Airbag suspension removed and restored to factory height.', 'inform')
end)

-- Mechanic commands
RegisterCommand('installairbags', function(source)
    if source <= 0 then return end
    if not isMechanic(source) then
        notify(source, 'Only mechanics can use /installairbags. Use your Airbag Kit item directly from inventory.', 'error')
        return
    end
    TriggerClientEvent('rs-airbags:client:startInstall', source, true)
end, false)

RegisterCommand('removeairbags', function(source)
    if source <= 0 then return end
    if not isMechanic(source) then
        notify(source, 'Only mechanics can remove airbag kits.', 'error')
        return
    end
    TriggerClientEvent('rs-airbags:client:startRemove', source)
end, false)

AddEventHandler('playerDropped', function()
    SmokeCooldowns[source], Limits[source], Starting[source] = nil, nil, nil
    for _, r in pairs(Records) do
        if r.inputSequences then r.inputSequences[source] = nil end
    end
    for veh, src in pairs(Locks) do if src == source and not (Pending[src] or {}).completing then Locks[veh] = nil end end
    if Pending[source] and Pending[source].completing then Pending[source].disconnected = true else release(source) end
end)

-- ============================================================================
-- Public Server Exports (for shops / mechanic scripts)
-- ============================================================================
-- Optional trusted spawn integration (server only). Call after setting the actual plate.
-- Framework mode validates this binding against its ownership database; standalone trusts the configured shop/garage.
exports('BindPurchasedVehicle', function(netId, id, owner)
    if not trustedCaller() then return false end
    local veh = resolveVehicle(netId)
    if not veh or (type(id) ~= 'string' and type(id) ~= 'number') or type(owner) ~= 'string' or owner == '' then return false end
    id = tostring(id)
    if #id > 100 or id == '' or not id:match('^[%w_-]+$') or #owner > 150 then return false end
    local plate, model, net = signature(veh)
    if plate == '' or not model or Locks[veh] then return false end
    if Checking[veh] or IdentityLocks[identity(veh)] then return false end
    local old = Owned[veh]
    if old and old.key and LiveKeys[old.key] == veh then LiveKeys[old.key] = nil end
    local previous = Bindings[veh]
    local proposed = {plate=plate,model=model,net=net,id=id,owner=owner}
    Bindings[veh] = proposed
    Owned[veh] = nil
    local o = refreshOwnership(veh, true)
    if not o then
        if Bindings[veh] == proposed then
            Bindings[veh], Owned[veh] = previous, nil
        end
        return false
    end
    hydrate(veh)
    return true
end)
exports('InstallOnVehicle', function(netId)
    if not trustedCaller() then return false end
    local veh = resolveVehicle(netId)
    if not veh or Locks[veh] or not currentOwnership(veh) or IdentityLocks[identity(veh)] then return false end
    if getRecord(veh).installed then return true end
    return applyVehicleAirbagState(veh, true, 0.0, 'drive', false, 0) ~= nil
end)
exports('RemoveFromVehicle', function(netId)
    if not trustedCaller() then return false end
    local veh = resolveVehicle(netId)
    if not veh or Locks[veh] or not currentOwnership(veh) or IdentityLocks[identity(veh)] then return false end
    return applyVehicleAirbagState(veh, false, 0.0, 'stock', false, 0) ~= nil
end)

exports('IsInstalled', function(netId)
    local veh = resolveVehicle(netId)
    if not veh then return false end
    return isVehicleAirbagInstalled(veh)
end)

RegisterNetEvent('rs-airbags:server:diagnostic', function(netId)
    local src = source
    if not IsPlayerAceAllowed(src, 'rs.airbags.test') or not allow(src, 'diag', 500) then return end
    local veh = resolveVehicle(netId)
    if not veh or not isNearVehicle(src, veh, 10.0) then return end
    local r = getRecord(veh)
    local line = ('net=%s plate=%s model=%s installed=%s height=%.4f mode=%s parked=%s visual=%.4f owner=%s driver=%s kit=%s pending=%s dirty=%s framework=%s purchased=%s key=%s'):format(netId, GetVehicleNumberPlateText(veh), GetEntityModel(veh), tostring(r.installed), r.height, r.mode, tostring(r.parked), visibleHeight(veh,r), NetworkGetEntityOwner(veh), tostring(isDriverOf(src, veh)), tostring(itemCount(src, Config.Item.Name)), tostring(Locks[veh] ~= nil), tostring(Dirty[veh] ~= nil), getFramework(), tostring(currentOwnership(veh) ~= nil), tostring(r.key))
    print('[rs-airbags] ' .. line)
    TriggerClientEvent('rs-airbags:client:diagnostic', src, line)
end)

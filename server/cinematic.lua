-- Server-owned per-model cosmetic profiles, separate from owned-vehicle KVPs.
AirbagCinematicServer = {}
local C=AirbagCalibration
local sessions, cooldowns = {}, {}
local seq=0
local function key(model) return 'rs_airbags_cinema_v1:'..C.model(model) end
function AirbagCinematicServer.profile(veh)
    local ok,p=pcall(json.decode,GetResourceKvpString(key(GetEntityModel(veh))) or '')
    return (ok and C.clean(p)) or C.defaults()
end
local function driver(src)
    local p=GetPlayerPed(src)
    if not p or p==0 or not DoesEntityExist(p) or GetEntityHealth(p)<=0 then return end
    local v=GetVehiclePedIsIn(p,false)
    if v==0 or not DoesEntityExist(v) or GetPedInVehicleSeat(v,-1)~=p or GetEntitySpeed(v)>(Config.Item.MaxInstallSpeedMps or .5) then return end
    if GetPlayerRoutingBucket(src)~=GetEntityRoutingBucket(v) then return end
    if type(GetVehicleType)=='function' and GetVehicleType(v)~='automobile' then return end
    return v
end
local function tell(src,msg) TriggerClientEvent('rs-airbags:client:notify',src,msg,'inform') end
RegisterCommand('airbagedit',function(src)
    if src<=0 or not IsPlayerAceAllowed(src,'rs.airbags.editor') then return end
    local now=GetGameTimer(); if cooldowns[src] and now-cooldowns[src]<500 then return end; cooldowns[src]=now
    local v=driver(src); if not v then tell(src,'Sit in a stopped automobile driver seat to calibrate.'); return end
    local old=sessions[src]; if old and old.veh==v and now<old.expires then tell(src,'Calibration already active. Close it before starting another.'); return end
    seq=seq+1; sessions[src]={token=seq,veh=v,net=NetworkGetNetworkIdFromEntity(v),model=GetEntityModel(v),expires=now+120000}
    TriggerClientEvent('rs-airbags:cinema:preview',src,sessions[src].net,seq,AirbagCinematicServer.profile(v))
end,false)
RegisterNetEvent('rs-airbags:cinema:save',function(token,p)
    local src=source; if not IsPlayerAceAllowed(src,'rs.airbags.editor') then return end
    local s=sessions[src]; if not s or s.token~=token or GetGameTimer()>=s.expires then return end
    local v=driver(src); if not v or v~=s.veh or NetworkGetNetworkIdFromEntity(v)~=s.net or GetEntityModel(v)~=s.model then return end
    if s.lastSave and GetGameTimer()-s.lastSave<500 then return end
    local clean=C.clean(p); if not clean then tell(src,'Invalid cinematic calibration.'); return end
    s.lastSave=GetGameTimer(); SetResourceKvp(key(s.model),json.encode(clean)); tell(src,'Airbag cinematic saved for vehicle model '..C.model(s.model)..'.')
end)
RegisterNetEvent('rs-airbags:cinema:close',function(token) local s=sessions[source]; if s and s.token==token then sessions[source]=nil end end)
AddEventHandler('playerDropped',function() sessions[source]=nil; cooldowns[source]=nil end)
CreateThread(function() while true do Wait(1000); local now=GetGameTimer(); for src,s in pairs(sessions) do if now>=s.expires or driver(src)~=s.veh then sessions[src]=nil end end end end)

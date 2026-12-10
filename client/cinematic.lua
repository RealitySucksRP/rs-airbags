-- Local-only tools and camera; no network props, ped teleport, vehicle freeze or NUI.
AirbagCinematic = {}
local A,C=AirbagCinematic,AirbagCalibration
local scene,lastStatus
local function log(s) print('[rs-airbags cinema] '..s) end
local function valid(s) return PlayerPedId()==s.ped and not IsEntityDead(s.ped) and DoesEntityExist(s.veh) and GetVehiclePedIsIn(s.ped,false)==s.veh and GetPedInVehicleSeat(s.veh,-1)==s.ped and GetEntitySpeed(s.veh)<=(Config.Item.MaxInstallSpeedMps or .5) end
local function safe(f,...) if f then local ok,e=pcall(f,...); if not ok then log(tostring(e)) end end end
local function renderedCamera()
    local cam=GetRenderingCam()
    if type(cam)=='number' and cam>0 and DoesCamExist(cam) then return cam end
end
function A.active() return scene~=nil end
function A.stop(immediate)
    local s=scene; if not s then return end; scene=nil
    if s.cam then
        local rendered=renderedCamera()
        -- Never tear down a different resource's active camera.
        if rendered==s.cam or (not rendered and s.camStarted and not IsGameplayCamRendering()) then
            safe(RenderScriptCams,false,not immediate,immediate and 0 or 220,true,false)
        end
        safe(DestroyCam,s.cam,false)
    end
    lastStatus=('result=%s rendered=%s model=%s left=%s right=%s'):format(s.reason or 'closed',tostring(s.confirmed==true),tostring(s.model),tostring(s.objects.left),tostring(s.objects.right))
    log(lastStatus)
    if s.dict then if s.pausedPhase then safe(SetEntityAnimSpeed,s.ped,s.dict,s.clip,1.0) end; safe(StopAnimTask,s.ped,s.dict,s.clip,2.0); safe(RemoveAnimDict,s.dict) end
    for _,o in pairs(s.objects) do if DoesEntityExist(o) then safe(DetachEntity,o,true,true); safe(DeleteEntity,o) end end
    for _,h in pairs(s.models) do safe(SetModelAsNoLongerNeeded,h) end
    if s.preview then TriggerServerEvent('rs-airbags:cinema:close',s.token) end
end
local function attach(s,name)
    local o=s.objects[name]; if not o or not DoesEntityExist(o) then return end
    local v=s.profile[name]; local bone=GetPedBoneIndex(s.ped,name=='left' and 18905 or 57005)
    if bone<0 then return end
    AttachEntityToEntity(o,s.ped,bone,v[1],v[2],v[3],v[4],v[5],v[6],false,false,false,true,2,true)
end
local function begin(s,abort)
    local options=Config.Cinematic
    local requested=options.Dict; local clip=options.Clip
    local function load(dict)
        RequestAnimDict(dict); local untilAt=GetGameTimer()+1800
        while not HasAnimDictLoaded(dict) and GetGameTimer()<untilAt and not abort() and valid(s) do Wait(25) end
        return HasAnimDictLoaded(dict)
    end
    s.dict,s.clip=requested,clip
    if not load(requested) or GetAnimDuration(requested,clip)<=0 then
        if abort() or not valid(s) then return false,'cancelled during animation load' end
        RemoveAnimDict(requested); s.dict,s.clip=options.FallbackDict,options.FallbackClip
        if not load(s.dict) or GetAnimDuration(s.dict,s.clip)<=0 then return false,'animation unavailable' end
        log('Requested clip unavailable; using fallback animation.')
    end
    if abort() or not valid(s) then return false,'cancelled before tool load' end
    for _,name in ipairs({'left','right'}) do
        local h=GetHashKey(options.Models[name]); if IsModelInCdimage(h) and IsModelValid(h) then s.models[name]=h; RequestModel(h) else log('Missing '..name..' model: '..options.Models[name]) end
    end
    local deadline=GetGameTimer()+2000
    while GetGameTimer()<deadline and not abort() and valid(s) do
        local loaded=true; for _,h in pairs(s.models) do if not HasModelLoaded(h) then loaded=false end end
        if loaded then break end; Wait(25)
    end
    if abort() or not valid(s) or scene~=s then return false,'cancelled during asset load' end
    local pos=GetEntityCoords(s.ped)
    for name,h in pairs(s.models) do
        if HasModelLoaded(h) then
            local o=CreateObjectNoOffset(h,pos.x,pos.y,pos.z,false,false,false)
            if o~=0 and DoesEntityExist(o) then s.objects[name]=o; SetEntityCollision(o,false,false); SetEntityCompletelyDisableCollision(o,true,false); attach(s,name) else log('Failed creating '..name..' tool') end
        else log('Timed out loading '..name..' tool') end
    end
    -- Capture the seated head BEFORE the office animation moves the upper body.
    local head=GetPedBoneCoords(s.ped,31086,0.0,0.0,0.0)
    s.anchor=GetOffsetFromEntityGivenWorldCoords(s.veh,head.x,head.y,head.z)
    TaskPlayAnim(s.ped,s.dict,s.clip,4.0,-4.0,-1,49,0.0,false,false,false)
    return true
end
local function clamp(v,lo,hi) return math.max(lo,math.min(hi,v)) end
local function lerp(a,b,t) return a+(b-a)*t end
-- Adapted from GhostHunts ghost_grab.lua: close head-relative reverse shot,
-- explicit scripted rendering, PointCamAtCoord and a small camera-side fill light.
-- No ray through the host vehicle: its collision hull is NOT a cabin visibility test.
local function camera(s)
    local now=GetGameTimer()
    local rendered=renderedCamera()
    if rendered and rendered~=s.cam then
        s.reason='another scripted camera owns the view'
        return false
    end
    local head=GetPedBoneCoords(s.ped,31086,0.0,0.0,0.0)
    local h=GetOffsetFromEntityGivenWorldCoords(s.veh,head.x,head.y,head.z)
    local a=s.anchor
    -- Vehicle-space forward is +Y. Stay close to the seated head, not the bonnet.
    local v=s.profile.cam
    local x=a.x+clamp(v[1],-.35,.35)
    -- Back away from the live face as the animation leans forward.
    local y=math.max(a.y+clamp(.72+v[2],.37,1.07), h.y+.42)
    y=math.min(y,a.y+1.12)
    local z=a.z+clamp(.04+v[3],-.26,.34)
    local desired=GetOffsetFromEntityInWorldCoords(s.veh,x,y,z)
    local aim=s.profile.aim
    local target=GetOffsetFromEntityInWorldCoords(s.veh,
        a.x+clamp((h.x-a.x)*.35+aim[1],-.35,.35),
        math.min(y-.15,a.y+clamp((h.y-a.y)*.35+aim[2],-.35,.35)),
        a.z+clamp((h.z-a.z)*.45-.23+aim[3],-.55,.18))
    local blend=1-math.exp(-16*math.min(.1,GetFrameTime()))
    s.pos=s.pos and lerp(s.pos,desired,blend) or desired
    s.look=s.look and lerp(s.look,target,blend) or target
    if not s.cam then
        s.cam=CreateCam('DEFAULT_SCRIPTED_CAMERA',true)
        if not s.cam or s.cam==0 or not DoesCamExist(s.cam) then s.cam=nil; s.reason='CreateCam failed'; return false end
        SetCamNearClip(s.cam,.025); SetCamFov(s.cam,s.profile.fov)
        SetCamCoord(s.cam,s.pos.x,s.pos.y,s.pos.z)
        PointCamAtCoord(s.cam,s.look.x,s.look.y,s.look.z)
        SetCamActive(s.cam,true)
        s.camStarted=now
        -- GhostHunts uses an immediate interior cut, avoiding an exterior fly-in.
        RenderScriptCams(true,false,0,true,false)
        log(('1.0.10 front camera model=%s local=(%.3f,%.3f,%.3f) head=(%.3f,%.3f,%.3f) cam=%s'):format(tostring(GetEntityModel(s.veh)),x,y,z,a.x,a.y,a.z,tostring(s.cam)))
    else
        SetCamCoord(s.cam,s.pos.x,s.pos.y,s.pos.z)
        PointCamAtCoord(s.cam,s.look.x,s.look.y,s.look.z)
        SetCamFov(s.cam,s.profile.fov)
    end
    s.rendering=IsCamRendering(s.cam) or (renderedCamera()==s.cam and not IsGameplayCamRendering())
    if s.rendering then
        if not s.confirmed then log('Front camera rendering confirmed') end
        s.confirmed=true; s.lastRendered=now
    elseif now-(s.lastRendered or s.camStarted)>600 then
        s.reason='front camera not rendering'; return false
    end
    -- Small frame-local fill light, no timecycle or world lighting changes.
    DrawLightWithRange(s.pos.x,s.pos.y,s.pos.z,235,240,255,1.3,1.5)
    return true
end
function A.run(ped,veh,profile,duration,abort,draw,preview,token)
    if scene then return false end
    local s={ped=ped,veh=veh,model=GetEntityModel(veh),profile=C.clean(profile) or C.defaults(),objects={},models={},preview=preview,token=token}
    scene=s
    local ok,result=xpcall(function()
        local function cancelled() return scene~=s or abort() or IsControlJustPressed(0,73) or IsDisabledControlJustPressed(0,73) or IsPauseMenuActive() end
        local loaded,why=begin(s,cancelled); if not loaded then s.reason=why; return false end
        -- Do not start the progress bar until the front camera is actually rendering.
        while not s.confirmed do
            if cancelled() or not valid(s) then s.reason='cancelled before camera ready'; return false end
            if not camera(s) then return false end
            Wait(0)
        end
        local start=GetGameTimer()
        while scene==s do
            if abort() or not valid(s) or IsPauseMenuActive() or IsControlJustPressed(0,73) or IsDisabledControlJustPressed(0,73) then s.reason="cancelled or driver no longer valid"; return false end
            local elapsed=GetGameTimer()-start
            if elapsed>600 and not IsEntityPlayingAnim(ped,s.dict,s.clip,3) then
                s.reason='seated animation interrupted'; return false
            end
            if preview and s.pausedPhase then
                SetEntityAnimCurrentTime(ped,s.dict,s.clip,s.pausedPhase)
                SetEntityAnimSpeed(ped,s.dict,s.clip,0.0)
            end
            if not camera(s) then return false end
            draw(math.min(1,elapsed/duration),s)
            if elapsed>=duration then
                if not s.rendering then s.reason="camera lost before completion"; return false end
                s.reason=preview and "preview finished" or "completed"; return not preview
            end
            for _,id in ipairs({24,25,59,60,63,64,69,70,71,72,91,92,140,141,142,257}) do DisableControlAction(0,id,true) end
            DisablePlayerFiring(PlayerId(),true); Wait(0)
        end
        return false
    end,debug.traceback)
    if not ok then s.reason=tostring(result) end
    if scene==s then A.stop(false) end
    if not ok then return false end
    return result==true
end
local function report(s) log('model='..C.model(GetEntityModel(s.veh))..' profile='..json.encode(s.profile)..' camera='..tostring(s.cam)..' rendering='..tostring(s.cam and IsCamRendering(s.cam))..' confirmed='..tostring(s.confirmed)..' left='..tostring(s.objects.left)..' right='..tostring(s.objects.right)) end
RegisterCommand('airbagadjust',function(_,args)
    local s=scene; if not s or not s.preview then log('Use /airbagedit in a stopped car first.'); return end
    local action=args[1]
    if action=='cancel' then A.stop(false); return end
    if action=='status' then report(s); return end
    if action=='pause' or action=='resume' or action=='pose' then
        if not s.confirmed or not IsEntityPlayingAnim(s.ped,s.dict,s.clip,3) then log('Wait for the preview animation to begin.'); return end
        if action=='resume' then
            s.pausedPhase=nil; SetEntityAnimSpeed(s.ped,s.dict,s.clip,1.0); log('Preview resumed'); return
        end
        local phase=action=='pose' and tonumber(args[2]) or GetEntityAnimCurrentTime(s.ped,s.dict,s.clip)
        if not phase or phase~=phase or phase<0 or phase>0.99 then log('Use airbagadjust pose 0.30 (range 0 to 0.99)'); return end
        s.pausedPhase=phase; SetEntityAnimCurrentTime(s.ped,s.dict,s.clip,phase); SetEntityAnimSpeed(s.ped,s.dict,s.clip,0.0)
        log(('Preview paused at %.3f; use resume to continue.'):format(phase)); return
    end
    if action=='save' then TriggerServerEvent('rs-airbags:cinema:save',s.token,s.profile); return end
    if action=='reset' then s.profile=C.defaults(); attach(s,'left'); attach(s,'right'); report(s); return end
    local n=tonumber(args[3]); if not n or n~=n or math.abs(n)>360 then return end
    local set=args[4]=='set'
    if action=='fov' then s.profile.fov=math.max(45,math.min(85,set and n or s.profile.fov+n)); report(s); return end
    local idx=({x=1,y=2,z=3,rx=4,ry=5,rz=6})[args[2]]; local b=C.bounds[action]; if not b or not idx or not b[idx] then return end
    local v=s.profile[action]; v[idx]=math.max(-b[idx],math.min(b[idx],set and n or v[idx]+n))
    if action=='left' or action=='right' then attach(s,action) end; report(s)
end,false)
RegisterCommand('airbagfov',function(_,args) local s=scene; local n=tonumber(args[1]); if s and s.preview and n and n==n then s.profile.fov=math.max(45,math.min(85,n)); report(s) end end,false)
function A.status() if scene then report(scene) else log('idle; last='..(lastStatus or 'none')) end end
log('1.0.10 front-facing cinematic loaded')

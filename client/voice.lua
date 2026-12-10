-- Optional local presentation; never authorizes or changes an installation.
AirbagVoice = {}
local V = AirbagVoice
local active, lastIndex, lastPreview = nil, nil, nil
local function settings() return Config.Voice or {} end
local function enabled() return settings().Enabled == true end
local function volume() return math.max(0, math.min(1, tonumber(settings().Volume) or 0.55)) end
local function send(phase, index)
    if enabled() then SendNUIMessage({action='rsAirbagVoicePlay', phase=phase, index=index, volume=volume()}) end
end
local function stopAudio() SendNUIMessage({action='rsAirbagVoiceStop'}) end
local function choose()
    local fixed=tonumber(settings().Voice)
    if fixed and fixed%1==0 and fixed>=1 and fixed<=5 then return fixed end
    local n=math.random(1,5)
    if n==lastIndex then n=n%5+1 end
    lastIndex=n
    return n
end
function V.stop() active=nil; stopAudio() end
function V.begin(token)
    V.stop()
    if not enabled() then return end
    active={token=token,index=choose(),awaiting=false}
    send('install',active.index)
end
function V.cancel(token)
    if active and active.token==token then V.stop() end
end
function V.awaitConfirmation(token)
    local a=active
    if not a or a.token~=token then return end
    a.awaiting=true
    -- Stop any leftover install speech while the server commits the item/record.
    stopAudio()
    SetTimeout(20000,function() if active==a then V.stop() end end)
end
RegisterNetEvent('rs-airbags:client:voiceInstalled',function(token)
    if source~=65535 then return end
    local a=active
    if not a or not a.awaiting or a.token~=token then return end
    active=nil
    send('active',a.index)
end)
RegisterCommand('airbagvoice',function(_,args)
    if not enabled() or settings().PreviewCommand==false or active then return end
    local now=GetGameTimer()
    if lastPreview and now-lastPreview<1500 then return end
    local phase=args[1]
    local index=tonumber(args[2])
    if (phase~='install' and phase~='active') or not index or index%1~=0 or index<1 or index>5 then
        print('[rs-airbags voice] /airbagvoice install 1-5 or /airbagvoice active 1-5'); return
    end
    lastPreview=now
    send(phase,index)
end,false)

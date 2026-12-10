-- Shared, strictly bounded cosmetic calibration. No gameplay state lives here.
AirbagCalibration = {}
local C = AirbagCalibration
C.bounds = { cam={.35,.35,.30}, aim={.35,.35,.35}, left={.20,.20,.20,180,180,180}, right={.20,.20,.20,180,180,180} }
function C.defaults()
    return {framing=4,cam={0.0,0.0,0.0},aim={0.0,0.0,0.0},left={0.07,0.02,0.0,0.0,0.0,0.0},right={0.07,0.02,0.0,0.0,0.0,0.0},fov=84.0}
end
local function valid(n,lo,hi) return type(n)=='number' and n==n and n>=lo and n<=hi end
function C.clean(p)
    if type(p)~='table' or not valid(p.fov,45,85) then return nil end
    local out={framing=4,fov=p.fov}
    for name,b in pairs(C.bounds) do
        if type(p[name])~='table' then return nil end
        local v={}; for i,limit in ipairs(b) do if not valid(p[name][i],-limit,limit) then return nil end; v[i]=p[name][i] end
        out[name]=v
    end
    -- Reset older camera framing; preserve hand-prop calibration.
    if p.framing~=4 then local d=C.defaults(); out.cam=d.cam; out.aim=d.aim; out.fov=d.fov end
    return out
end
function C.model(hash) return tostring(math.tointeger(hash) & 0xffffffff) end

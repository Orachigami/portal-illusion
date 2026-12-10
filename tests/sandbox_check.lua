-- Loads dist/game_bundle.lua with the functions that the Wild Life sandbox
-- lacks removed (list measured live in the game), then solves a scene and
-- applies it to a fake engine. Run from the project root after building:
--   lua tests/sandbox_check.lua

package.path = "tests/?.lua;src/?.lua;" .. package.path
local cases = require("cases")
local fake = cases.fake_engine()
local run_file = dofile
local print_ = print
local exit = os.exit

-- remove what the game sandbox does not have
table.concat, table.unpack, table.pack, table.move = nil, nil, nil, nil
string.rep = nil
math.atan2, math.type, math.ultoint = nil, nil, nil
load, loadstring, require, dofile, setmetatable, rawget, getfenv, setfenv, collectgarbage, unpack = nil, nil, nil, nil, nil, nil, nil, nil, nil, nil
io, package = nil, nil
os.remove, os.rename, os.getenv = nil, nil, nil

local WF = run_file("dist/game_bundle.lua")
assert(WF and WF.main and WF.main.solve, "bundle did not define WF")

local list = cases.named_cases()
local ok_all = true
for i = 1, #list do
  local c = list[i]
  local r = WF.main.solve({ points = c.points, camera = c.camera, projection = c.projection,
                            viewport = { width = 1920, height = 1080 } })
  if r.status ~= "ok" then
    ok_all = false
    print_("FAIL " .. c.name .. ": " .. tostring(r.code) .. " " .. tostring(r.message))
  else
    print_(string.format("ok   %-18s vertices %d  frames %d  vertex error %.2e px", c.name, r.vertex_count, r.frame_count, r.verification.max_vertex_distance))
  end
end

local r = WF.main.solve({ points = list[2].points, camera = list[2].camera, projection = list[2].projection,
                          viewport = { width = 1920, height = 1080 } })
local ok, chain = WF.portal.apply(r, { prefix = "SB_" })
print_("apply to fake engine: " .. tostring(ok) .. ", used " .. r.frame_count .. " boxes of pool " .. r.pool_size ..
  ", image under box " .. r.pool_size .. ": " ..
  tostring(fake.objects["SB_IMG"] and fake.objects["SB_IMG"].parent == fake.objects["SB_" .. r.pool_size]))
local spare = fake.objects["SB_" .. math.min(r.frame_count + 1, r.pool_size)]
print_("spare box holds the identity: " .. tostring(spare ~= nil and spare.float ~= nil and
  spare.float.XScale == WF.portal.IDENTITY_PARAMS.XScale and spare.float.XPositionOffset == 0))
local rr = WF.main.restore_image({ { XScale = 2, YScale = 2 } }, { width = 1920, height = 1080 })
print_(string.format("restore_image: parent scale 2 -> image scale %.3f", rr.image.params.XScale))
if rr.image.params.XScale ~= 0.5 then ok_all = false end
if not (ok and ok_all) then exit(1) end
print_("sandbox check passed")

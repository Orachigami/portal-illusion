-- Exercise the built bundle and the actual per-frame script together.
package.path = "src/?.lua;" .. package.path
local fake = dofile("tests/cases.lua").fake_engine()
dofile("dist/game_bundle.lua")
local update = assert(loadfile("examples/crossing_area_swap.lua"))
local root = fake.new("Group", "Root")
local holder = { parent = root }
local offset = fake.new("Options", "Destination Offset")
offset.parent = root
offset.ValueX, offset.ValueY, offset.ValueZ = "5", "6", "7"
local source = fake.new("Group", "Source")
local destination = fake.new("Group", "Destination")
source.pos = { x = 10, y = 20, z = 30 }
destination.pos = { x = 100, y = 200, z = 300 }
for i = 0, 7 do
  local angle = i * math.pi / 4
  fake.new("Point", "circle_point_" .. i).pos =
    { x = 500, y = 200 * math.cos(angle), z = 200 * math.sin(angle) }
end

local camera = { x = 480, y = 0, z = 0 }
function wl_get_camera_position() return camera end
local yaw = 5
function wl_get_camera_rotation() return { x = 0, y = 0, z = yaw } end
function wl_get_object_self_parent() return holder end
function wl_get_object_string_option(o, k) return o[k] end
local fail_at
function wl_set_object_string_option(o, k, v)
  o[k] = v
  if fail_at then
    fail_at = fail_at - 1
    if fail_at == 0 then error("offset write failed") end
  end
end
local function frame(x)
  camera.x = x
  return update()
end
local function original()
  assert(source.pos.x == 10 and source.pos.y == 20 and source.pos.z == 30)
  assert(destination.pos.x == 100 and destination.pos.y == 200 and destination.pos.z == 300)
  assert(offset.ValueX == "5" and offset.ValueY == "6" and offset.ValueZ == "7")
end

assert(frame(480).fullscreen_committed)
assert(not frame(499).cross_fired)
assert(not frame(500).cross_fired)
original()
local r = frame(501)
assert(r.cross_fired and not r.fullscreen_committed)
assert(r.code == "not_visible" and r.behind_camera > 0 and r.behind_camera < 8)
assert(r.hidden and fake.objects.PRJ_1.visible == false, "stale fullscreen after oblique crossing")
local held = frame(502)
assert(not held.cross_fired and fake.objects.PRJ_1.visible == false)
yaw = 180
assert(frame(502).status == "ok" and fake.objects.PRJ_1.visible)
yaw = 0
assert(source.pos.x == 15 and source.pos.y == 26 and source.pos.z == 37)
assert(destination.pos.x == 95 and destination.pos.y == 194 and destination.pos.z == 293)
assert(offset.ValueX == "-5" and offset.ValueY == "-6" and offset.ValueZ == "-7")
assert(frame(499).cross_fired)
original()
assert(frame(498).fullscreen_committed)
fail_at = 2
assert(frame(501).code == "engine_error")
assert(not WF.portal.cross_state["Portal UI Layer|PRJ_"].fullscreen_committed)
assert(fake.objects.PRJ_1.visible == false)
original()
assert(not frame(501).cross_fired)
offset.ValueZ = "invalid"
assert(frame(499).code == "engine_error")
offset.ValueZ = "7"
original()
local write = wl_set_object_position
function wl_set_object_position(o, x, y, z)
  if o == destination and x ~= 100 then error("destination write failed") end
  write(o, x, y, z)
end
assert(frame(501).code == "engine_error")
original()
print("crossing_area_swap: ok")

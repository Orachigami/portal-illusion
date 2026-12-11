-- cases.lua : deterministic test configurations and a fake engine.

local vector = require("vector")

local cases = {}
local VW, VH = 1920, 1080

-- Park-Miller generator (same sequence on every Lua version)
function cases.rng(seed)
  local s = seed % 2147483647
  if s <= 0 then s = s + 2147483646 end
  return function()
    s = (s * 16807) % 2147483647
    return s / 2147483647
  end
end

local function rand_unit3(r)
  while true do
    local v = { x = r() * 2 - 1, y = r() * 2 - 1, z = r() * 2 - 1 }
    local l = vector.len3(v)
    if l > 0.1 and l <= 1 then return vector.scale3(v, 1 / l) end
  end
end

-- random rectangle + camera + projection
function cases.random_case(r)
  local c = { x = (r() - 0.5) * 2000, y = (r() - 0.5) * 2000, z = (r() - 0.5) * 600 }
  local a = rand_unit3(r)
  local b = vector.norm3(vector.cross3(a, rand_unit3(r)))
  local hw, hh = 20 + r() * 400, 20 + r() * 400
  local pts = {
    vector.add3(c, vector.add3(vector.scale3(a, hw), vector.scale3(b, hh))),
    vector.add3(c, vector.add3(vector.scale3(a, -hw), vector.scale3(b, hh))),
    vector.add3(c, vector.add3(vector.scale3(a, -hw), vector.scale3(b, -hh))),
    vector.add3(c, vector.add3(vector.scale3(a, hw), vector.scale3(b, -hh))),
  }
  local dist
  local k = r()
  if k < 0.3 then dist = 5 + r() * 150 elseif k < 0.7 then dist = 150 + r() * 600 else dist = 600 + r() * 2000 end
  local pos = vector.add3(c, vector.scale3(rand_unit3(r), dist))
  local target = vector.add3(c, vector.scale3(rand_unit3(r), (hw + hh) * 0.4 * r()))
  local f = vector.sub3(target, pos)
  local camera
  if r() < 0.5 then
    local fl = vector.norm3(f)
    camera = { position = pos, rotation = {
      yaw = math.deg(vector.atan2(fl.y, fl.x)),
      pitch = math.deg(vector.atan2(fl.z, math.sqrt(fl.x * fl.x + fl.y * fl.y))),
      roll = (r() - 0.5) * 60 } }
  else
    camera = { position = pos, forward = f }
  end
  local proj
  if r() < 0.8 then
    proj = { type = "perspective", fov_deg = 40 + r() * 80, near = 1 + r() * 9 }
    if r() < 0.2 then proj.far = dist * (0.8 + r()) end
  else
    proj = { type = "orthographic", width = 200 + r() * 1800, near = -5000 }
  end
  -- shuffle order sometimes (bow-tie input)
  if r() < 0.3 then pts = { pts[1], pts[3], pts[2], pts[4] } end
  return { points = pts, camera = camera, projection = proj }
end

-- random convex polygon in screen space (positive orientation)
function cases.random_convex(r, n)
  local cx, cy = 300 + r() * 1320, 200 + r() * 680
  local rx, ry = 60 + r() * 600, 60 + r() * 400
  local rot = r() * math.pi
  local angles = {}
  local step = 2 * math.pi / n
  for i = 1, n do angles[i] = (i - 1) * step + r() * step * 0.6 end
  local poly = {}
  for i = 1, n do
    local t = angles[i]
    local x, y = rx * math.cos(t), ry * math.sin(t)
    poly[i] = { x = cx + x * math.cos(rot) - y * math.sin(rot), y = cy + x * math.sin(rot) + y * math.cos(rot) }
  end
  return require("polygon").normalize(poly)
end

-- camera at the origin looking along +X, fov 90 (960 px per unit of y/depth on both axes)
local FRONT_CAM = { position = { x = 0, y = 0, z = 0 }, rotation = { pitch = 0, yaw = 0, roll = 0 } }
local FRONT_PROJ = { type = "perspective", fov_deg = 90, near = 1 }
local D = 500

-- square facing the camera, corners at screen offsets (+-R, 0), (0, +-R) from (cx, cy)
local function diamond(cx, cy, R)
  local function w(sx, sy) return { x = D, y = (sx - 960) * D / 960, z = -(sy - 540) * D / 960 } end
  return { w(cx + R, cy), w(cx, cy + R), w(cx - R, cy), w(cx, cy - R) }
end

function cases.count_cases()
  local t = {}
  local defs = {
    [3] = { 0, 0, 200 },        -- screen corner cuts a triangle
    [4] = { 960, 540, 300 },    -- fully inside
    [5] = { 100, 540, 300 },    -- one corner cut
    [6] = { 960, 540, 700 },    -- two corners cut
    [7] = { 700, 540, 800 },    -- three corners cut
    [8] = { 960, 540, 1100 },   -- four corners cut
  }
  for n, d in pairs(defs) do
    t[n] = { points = diamond(d[1], d[2], d[3]), camera = FRONT_CAM, projection = FRONT_PROJ }
  end
  return t
end

-- floor rectangle that passes under and behind the camera
function cases.near_plane_case()
  return {
    points = { { x = -200, y = -100, z = -50 }, { x = 800, y = -100, z = -50 }, { x = 800, y = 100, z = -50 }, { x = -200, y = 100, z = -50 } },
    camera = { position = { x = 0, y = 0, z = 0 }, rotation = { pitch = -20, yaw = 5, roll = 0 } },
    projection = { type = "perspective", fov_deg = 90, near = 10 },
  }
end

-- the 8-vertex scene recorded live (session 7g), with the calibrated
-- screen law sx = 960 + 830*ndx, sy = 540 + 947*ndy expressed as fov_x / fov_y
function cases.notes_scene_7g()
  local t60 = math.tan(math.rad(60))
  local kx_px = 2 * 830 / t60        -- px per unit of x/depth  (sx = 960 + kx_px * x/z), live session 10 law
  local ky_px = 947 * (960 / 540) / t60
  local fov_x = 2 * math.deg(math.atan(960 / kx_px))
  local fov_y = 2 * math.deg(math.atan(540 / ky_px))
  return {
    name = "notes_7g_octagon",
    points = { { x = 945.98, y = -330.79, z = 311.66 }, { x = 954.08, y = -470.23, z = 452.34 },
               { x = 848.37, y = -456.12, z = 193.06 }, { x = 856.28, y = -595.48, z = 333.82 } },
    camera = { position = { x = 811.854, y = -437.304, z = 387.384 }, rotation = { pitch = -31.363, yaw = -18.911, roll = 0 } },
    projection = { type = "perspective", fov_deg = fov_x, fov_y_deg = fov_y, near = 10 },
    expect_vertices = 8,
    -- vertices measured live (calibrated law), for a regression check
    reference = { { 1920.00, 356.22 }, { 1687.70, 0.00 }, { 260.79, 0.00 }, { 0.00, 265.12 },
                  { 0.00, 738.35 }, { 374.41, 1080.00 }, { 1585.46, 1080.00 }, { 1920.00, 831.43 } },
  }
end

function cases.named_cases()
  local cc = cases.count_cases()
  local list = {
    { name = "tilted_inside", points = { { x = 400, y = -120, z = -60 }, { x = 460, y = 90, z = -40 }, { x = 430, y = 100, z = 80 }, { x = 370, y = -110, z = 60 } },
      camera = { position = { x = 0, y = 0, z = 0 }, rotation = { pitch = 0, yaw = 0, roll = 10 } }, projection = { type = "perspective", fov_deg = 90, near = 1 } },
    { name = "diamond_8", points = cc[8].points, camera = FRONT_CAM, projection = FRONT_PROJ, expect_vertices = 8 },
    { name = "diamond_7", points = cc[7].points, camera = FRONT_CAM, projection = FRONT_PROJ, expect_vertices = 7 },
    { name = "corner_triangle", points = cc[3].points, camera = FRONT_CAM, projection = FRONT_PROJ, expect_vertices = 3 },
    { name = "near_plane_wall", -- wall through the near plane: the cut edge is visible at x = 480 px
      points = { { x = -80, y = -50, z = 30 }, { x = 120, y = 50, z = 30 }, { x = 120, y = 50, z = -30 }, { x = -80, y = -50, z = -30 } },
      camera = FRONT_CAM, projection = { type = "perspective", fov_deg = 90, near = 10 }, near_edge_x = 480 },
    { name = "floor_behind_camera", points = cases.near_plane_case().points, camera = cases.near_plane_case().camera, projection = cases.near_plane_case().projection },
    { name = "orthographic", points = { { x = 200, y = -50, z = -30 }, { x = 230, y = 60, z = -20 }, { x = 220, y = 70, z = 40 }, { x = 190, y = -40, z = 30 } },
      camera = { position = { x = 0, y = 0, z = 0 }, rotation = { pitch = 10, yaw = 20, roll = 5 } }, projection = { type = "orthographic", width = 400 } },
    { name = "covering_screen", points = diamond(960, 540, 4000), camera = FRONT_CAM, projection = FRONT_PROJ, expect_vertices = 4 },
  }
  list[#list + 1] = cases.notes_scene_7g()
  return list
end

-- ------------------------------------------------------------ fake engine

-- Removes every wl_* global (fake engine functions and the float32 wrappers).
function cases.uninstall()
  local names = {}
  for k in pairs(_G) do
    if type(k) == "string" and k:sub(1, 3) == "wl_" then names[#names + 1] = k end
  end
  for i = 1, #names do _G[names[i]] = nil end
end

-- Single-precision rounding, the way the engine stores a float (24-bit mantissa).
local function f32(x)
  if type(x) ~= "number" then return x end
  if x == 0 or x ~= x or x == math.huge or x == -math.huge then return x end
  local m, e = math.frexp(x)
  return math.ldexp(math.floor(m * 16777216 + 0.5) / 16777216, e)
end

-- Wraps the wl_* functions through which numbers enter and leave the engine, so
-- the fake engine behaves single-precision: object positions, camera position and
-- rotation, the UI scale, and every float option it stores (write + read-back).
-- vector.lua is pure Lua, so these engine inputs are the only single-precision
-- exposure in the game path. Call it after cases.fake_engine() and after the
-- point / camera functions are installed, then run portal.update as usual.
function cases.float32_engine()
  if wl_get_object_position then
    local prev = wl_get_object_position
    wl_get_object_position = function(o)
      local p = prev(o)
      if p == nil then return nil end
      return { x = f32(p.x), y = f32(p.y), z = f32(p.z) }
    end
  end
  if wl_get_camera_position then
    local prev = wl_get_camera_position
    wl_get_camera_position = function()
      local p = prev()
      if p == nil then return nil end
      return { x = f32(p.x), y = f32(p.y), z = f32(p.z) }
    end
  end
  if wl_get_camera_rotation then
    local prev = wl_get_camera_rotation
    wl_get_camera_rotation = function()
      local r = prev()
      if r == nil then return nil end
      return { x = f32(r.x), y = f32(r.y), z = f32(r.z) }
    end
  end
  if wl_get_ui_scale then
    local prev = wl_get_ui_scale
    wl_get_ui_scale = function() return f32(prev()) end
  end
  -- the engine keeps a float, so a value it is given is stored rounded and every
  -- later read (write_and_verify, restore_image) sees the rounded value
  if wl_set_object_float_option then
    local prev = wl_set_object_float_option
    wl_set_object_float_option = function(o, k, v) return prev(o, k, f32(v)) end
  end
  if wl_get_object_float_option then
    local prev = wl_get_object_float_option
    wl_get_object_float_option = function(o, k) return f32(prev(o, k)) end
  end
end
function cases.fake_engine()
  -- objects[name] = latest live object with that name; fake.all = every object
  -- (names may repeat, as in the game). Deleting an object deletes its children.
  local fake = { objects = {}, all = {}, writes = 0, quota = 1000, cascade = true, spawned = 0 }
  local objects, all = fake.objects, fake.all
  local function new(prop, name)
    local o = { prop = prop, name = name, float = {}, int = {}, color = {}, parent = nil }
    objects[name] = o
    all[#all + 1] = o
    return o
  end
  new("UILayer", "UI Layer")
  local function below(o, p)
    local q = o.parent
    while q do
      if q == p then return true end
      q = q.parent
    end
    return false
  end
  fake.new = new
  -- the game functions are globals (the game's Lua context is shared), so the
  -- fake engine installs its functions straight into _G; fake.api == _G
  cases.uninstall()
  local api = _G
  function api.wl_get_object(name) return objects[name] end
  function api.wl_get_object_below(name, parent)
    for i = 1, #all do
      local o = all[i]
      if not o.deleted and o.name == name and below(o, parent) then return o end
    end
    return nil
  end
  function api.wl_is_object_valid(o) return o ~= nil and not o.deleted end
  -- positions: the game keeps them in single precision, so a test can install a lossier
  -- mock over this one (cross_fake does) to check what the loop reports when the
  -- read-back differs from the write
  function api.wl_get_object_position(o) return o.pos end
  function api.wl_set_object_position(o, x, y, z)
    o.pos = { x = x, y = y, z = z }
    fake.writes = fake.writes + 1
  end
  function api.wl_editor_spawn_prop(prop, name)
    if fake.quota <= 0 then return nil end
    fake.quota = fake.quota - 1
    fake.spawned = fake.spawned + 1
    return new(prop, name)
  end
  function api.wl_set_object_parent(o, p) o.parent = p; return true end
  function api.wl_get_object_parent(o) return o.parent end
  function api.wl_set_object_integer_option(o, k, v) o.int[k] = v; fake.writes = fake.writes + 1 end
  function api.wl_set_object_float_option(o, k, v) o.float[k] = v; fake.writes = fake.writes + 1 end
  function api.wl_get_object_float_option(o, k) return o.float[k] end
  function api.wl_set_object_visibility(o, v, recursive)
    local function set(x)
      x.visible = v
      if recursive then
        for i = 1, #all do local c = all[i]; if c.parent == x and not c.deleted then set(c) end end
      end
    end
    set(o)
  end
  function api.wl_set_object_string_option(o, k, v) o.string = o.string or {}; o.string[k] = v; fake.writes = fake.writes + 1 end
  function api.wl_set_object_bool_option(o, k, v) o.bool = o.bool or {}; o.bool[k] = v; fake.writes = fake.writes + 1 end
  function api.wl_set_object_color_option(o, k, v) o.color[k] = v; fake.writes = fake.writes + 1 end
  function api.wl_make_color(r, g, b, a) return { r = r, g = g, b = b, a = a } end
  local function delete(o)
    o.deleted = true
    if objects[o.name] == o then
      objects[o.name] = nil
      for i = #all, 1, -1 do  -- another live object with that name becomes the global match
        local c = all[i]
        if not c.deleted and c.name == o.name then objects[o.name] = c; break end
      end
    end
    if fake.cascade then
      for i = 1, #all do local c = all[i]; if c.parent == o and not c.deleted then delete(c) end end
    else
      for i = 1, #all do local c = all[i]; if c.parent == o then c.parent = nil end end
    end
  end
  function api.wl_editor_delete_object(o)
    if o and not o.deleted then delete(o); return true end
    return false
  end
  function api.wl_get_screen_width() return VW end
  function api.wl_get_screen_height() return VH end
  function api.wl_get_ui_scale() return 1 end
  fake.api = api
  return fake
end

return cases

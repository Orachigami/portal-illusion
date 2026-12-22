-- Regression smoke test for the example frame script. It verifies that the
-- crossing callback swaps areas without depending on fullscreen callbacks.
local objects = {
  Source = { x = 10, y = 20, z = 30 },
  Destination = { x = 100, y = 200, z = 300 },
  offset = { ValueX = "5", ValueY = "6", ValueZ = "7" },
}
local self_parent, root, offset_prop = {}, {}, objects.offset
local captured_opts
local cross_now = false
local clock_now = 0
os.clock = function() clock_now = clock_now + 0.001; return clock_now end
local next_result = { cross_candidate = true, fullscreen_committed = false }

local env = setmetatable({
  TELEPORT_ENABLED = true,
  wl_get_object_self_parent = function() return self_parent end,
  wl_get_object_parent = function(object)
    assert(object == self_parent)
    return root
  end,
  wl_get_object_below = function(name, parent)
    assert(name == "Destination Offset" and parent == root)
    return offset_prop
  end,
  wl_get_object_string_option = function(object, key)
    return object[key]
  end,
  wl_set_object_string_option = function(object, key, value)
    object[key] = value
  end,
  wl_get_object = function(name) return objects[name] end,
  wl_get_object_position = function(object)
    return { x = object.x, y = object.y, z = object.z }
  end,
  wl_set_object_position = function(object, x, y, z)
    object.x, object.y, object.z = x, y, z
  end,
  WF = { portal = { update = function(opts)
    captured_opts = opts
    if cross_now then
      assert(type(opts.on_cross) == "function")
      opts.on_cross({ crossed = true })
    end
    return next_result
  end } },
}, { __index = _G })

local function run_frame(cross, result)
  cross_now = cross
  next_result = result
  local chunk, err = loadfile("examples/crossing_area_swap.lua", "t", env)
  assert(chunk, err)
  return chunk()
end

-- A crossing fires with no fullscreen callback present; profile replaces one global table.
run_frame(false, { cross_candidate = false })
local profile1 = env.CIRCLE_PORTAL_PROFILE
assert(type(profile1) == "table" and type(profile1.total_seconds) == "number")
run_frame(false, { cross_candidate = false })
local profile2 = env.CIRCLE_PORTAL_PROFILE
assert(type(profile2) == "table" and profile2 ~= profile1)
assert(profile2.frame == profile1.frame + 1)
assert(captured_opts.cross_mode == "aperture")
assert(captured_opts.on_fullscreen == nil)

run_frame(true, { cross_candidate = true })
assert(objects.Source.x == 15 and objects.Source.y == 26 and objects.Source.z == 37)
assert(objects.Destination.x == 95 and objects.Destination.y == 194 and objects.Destination.z == 293)
assert(objects.offset.ValueX == "-5" and objects.offset.ValueY == "-6" and objects.offset.ValueZ == "-7")
assert(env.CIRCLE_PORTAL_MOVED == true)
assert(env.CIRCLE_PORTAL_CROSS_ARMED == false)

-- Movement is handed to the solver on the following frame; a non-crossing
-- observation re-arms the crossing latch independently of fullscreen state.
run_frame(false, { cross_candidate = false })
assert(captured_opts.portal_moved == true)
assert(env.CIRCLE_PORTAL_CROSS_ARMED == true)

print("crossing_area_swap: ok")

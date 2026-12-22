-- Run once per rendered frame after loading the bundle.
local prefix, layer = "PRJ_", "Portal UI Layer"
local function move(object, p, delta, sign)
  wl_set_object_position(object, p.x + sign * delta.x,
    p.y + sign * delta.y, p.z + sign * delta.z)
end

local function swap_areas()
  local holder = wl_get_object_self_parent()
  local root = holder and wl_get_object_parent(holder)
  local offset = root and wl_get_object_below("Destination Offset", root)
  local source, destination = wl_get_object("Source"), wl_get_object("Destination")
  local a = source and wl_get_object_position(source)
  local b = destination and wl_get_object_position(destination)
  if not (offset and a and b) then
    error("Missing Destination Offset, Source or Destination position")
  end

  -- Keep snapshots independent of engine objects for rollback.
  a = { x = a.x, y = a.y, z = a.z }
  b = { x = b.x, y = b.y, z = b.z }
  local x = wl_get_object_string_option(offset, "ValueX")
  local y = wl_get_object_string_option(offset, "ValueY")
  local z = wl_get_object_string_option(offset, "ValueZ")
  local delta = { x = tonumber(x), y = tonumber(y), z = tonumber(z) }
  if not (delta.x and delta.y and delta.z) then
    error("Invalid Destination Offset")
  end

  local ok, err = pcall(function()
    move(source, a, delta, 1)
    move(destination, b, delta, -1)
    wl_set_object_string_option(offset, "ValueX", tostring(-delta.x))
    wl_set_object_string_option(offset, "ValueY", tostring(-delta.y))
    wl_set_object_string_option(offset, "ValueZ", tostring(-delta.z))
  end)
  if not ok then
    -- Writes are separate engine calls. Attempt each restore independently.
    pcall(wl_set_object_position, source, a.x, a.y, a.z)
    pcall(wl_set_object_position, destination, b.x, b.y, b.z)
    pcall(wl_set_object_string_option, offset, "ValueX", x)
    pcall(wl_set_object_string_option, offset, "ValueY", y)
    pcall(wl_set_object_string_option, offset, "ValueZ", z)
    error(err)
  end
end

local opts = {
  prefix = prefix, layer = layer,
  point_names = {
    "circle_point_0", "circle_point_1", "circle_point_2", "circle_point_3",
    "circle_point_4", "circle_point_5", "circle_point_6", "circle_point_7",
  },
}

-- A crossing invalidates the old fullscreen image even if the swap fails.
local swap_error
opts.on_cross = function()
  WF.portal.uncommit(prefix, opts)
  local ok, err = pcall(swap_areas)
  if not ok then swap_error = tostring(err) end
end

-- Older v5 bundles used prediction and cooldown unless explicitly disabled.
if WF.portal.fixed_plane_v5 then
  opts.fixed_plane_sync, opts.cross_mode = true, "aperture"
  opts.cross_frames, opts.cross_cooldown, opts.cross_band = 0, 0, 0
  opts.cross_window, opts.cross_limit = 1, 1
end

local result = WF.portal.update(opts)
if swap_error then
  pcall(WF.portal.set_chain_visible, prefix, false, opts)
  result.status, result.code, result.message = "error", "engine_error", swap_error
  if type(print) == "function" then print("Portal swap failed: " .. swap_error) end
end
return result

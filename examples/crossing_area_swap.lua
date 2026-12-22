-- Area-switching portal example. The camera and portal remain in place;
-- the source/destination areas are translated in opposite directions only
-- after an accepted camera-plane crossing. Fullscreen is deliberately not a
-- trigger for switching areas.

local TELEPORT_ENABLED = true
local PROFILE_ENABLED = true -- latest-frame timings in CIRCLE_PORTAL_PROFILE
local has_clock = type(os) == "table" and type(os.clock) == "function"
PROFILE_ENABLED = PROFILE_ENABLED and has_clock
local frame_started = PROFILE_ENABLED and os.clock() or nil
CIRCLE_PORTAL_PROFILE_FRAME = (CIRCLE_PORTAL_PROFILE_FRAME or 0) + 1
local profile_frame = CIRCLE_PORTAL_PROFILE_FRAME
local swap_seconds = 0
local LAYER = "Portal UI Layer"
local PREFIX = "PRJ_"
local POINTS = {
  "circle_point_0", "circle_point_1", "circle_point_2", "circle_point_3",
  "circle_point_4", "circle_point_5", "circle_point_6", "circle_point_7",
}

-- Give these globals unique names if more than one portal uses this script.
CIRCLE_PORTAL_MOVED = CIRCLE_PORTAL_MOVED or false
CIRCLE_PORTAL_CROSS_ARMED = CIRCLE_PORTAL_CROSS_ARMED ~= false

local function read_offset()
  local holder = wl_get_object_self_parent and wl_get_object_self_parent() or nil
  local root = holder and wl_get_object_parent(holder) or nil
  local prop = root and wl_get_object_below("Destination Offset", root) or nil
  if not prop then return nil, "Destination Offset prop not found" end

  local x = tonumber(wl_get_object_string_option(prop, "ValueX"))
  local y = tonumber(wl_get_object_string_option(prop, "ValueY"))
  local z = tonumber(wl_get_object_string_option(prop, "ValueZ"))
  if not (x and y and z) then
    return nil, "Destination Offset ValueX/ValueY/ValueZ must be numbers"
  end
  return { x = x, y = y, z = z }, prop
end

local function write_offset(prop, offset)
  wl_set_object_string_option(prop, "ValueX", tostring(offset.x))
  wl_set_object_string_option(prop, "ValueY", tostring(offset.y))
  wl_set_object_string_option(prop, "ValueZ", tostring(offset.z))
end

local function position(object)
  if not object then return nil end
  local p = wl_get_object_position(object)
  if not p or not (p.x and p.y and p.z) then return nil end
  return { x = p.x, y = p.y, z = p.z }
end

local function add(a, b, sign)
  return { x = a.x + sign * b.x, y = a.y + sign * b.y, z = a.z + sign * b.z }
end

local function set_position(object, p)
  wl_set_object_position(object, p.x, p.y, p.z)
end

local function set_pair(source, source_pos, destination, destination_pos)
  -- There is no engine-level two-object transaction. Snapshot both positions
  -- before writing so a thrown second write can roll the first one back.
  local old_source = position(source)
  local old_destination = position(destination)
  if not (old_source and old_destination) then
    return false, "could not snapshot area positions"
  end

  local ok, err = pcall(set_position, source, source_pos)
  if not ok then return false, err end

  ok, err = pcall(set_position, destination, destination_pos)
  if not ok then
    pcall(set_position, source, old_source)
    pcall(set_position, destination, old_destination)
    return false, err
  end

  return true
end

-- Resolve and snapshot all prerequisites before writing either area. If either
-- position or the offset is unavailable, nothing is moved.
local function swap_areas()
  local started = PROFILE_ENABLED and os.clock and os.clock() or nil
  swap_seconds = 0
  local offset, prop_or_error = read_offset()
  if not offset then
    print("portal: " .. tostring(prop_or_error))
    if started then swap_seconds = os.clock() - started end
    return false
  end

  local source = wl_get_object("Source")
  local destination = wl_get_object("Destination")
  local source_pos = position(source)
  local destination_pos = position(destination)
  if not (source_pos and destination_pos) then
    print("portal: Source / Destination or its position is missing")
    if started then swap_seconds = os.clock() - started end
    return false
  end

  local source_next = add(source_pos, offset, 1)
  local destination_next = add(destination_pos, offset, -1)
  local next_offset = { x = -offset.x, y = -offset.y, z = -offset.z }

  local moved, move_error = set_pair(source, source_next, destination, destination_next)
  if not moved then
    print("portal: area swap failed: " .. tostring(move_error))
    if started then swap_seconds = os.clock() - started end
    return false
  end

  local ok, err = pcall(write_offset, prop_or_error, next_offset)
  if not ok then
    -- Roll back both area positions if the stored round-trip vector could not
    -- be updated; avoid leaving the scene and its next crossing out of sync.
    set_pair(source, source_pos, destination, destination_pos)
    print("portal: could not update Destination Offset: " .. tostring(err))
    if started then swap_seconds = os.clock() - started end
    return false
  end

  if PROFILE_ENABLED then swap_seconds = os.clock() - started end
  return true
end

local fired_this_frame = false
local moved_last_frame = CIRCLE_PORTAL_MOVED
CIRCLE_PORTAL_MOVED = false

local opts = {
  layer = LAYER,
  prefix = PREFIX,
  point_names = POINTS,
  -- points_parent = "AllPoints", -- use if these names are not unique
  keep_visible_behind = false,
  portal_moved = moved_last_frame,

  -- Camera crossing inside the aperture is authoritative. Do not require the
  -- portal to fill the viewport before accepting a crossing.
  cross_mode = "aperture",
  profile = PROFILE_ENABLED,

  on_cross = function(cross)
    if not TELEPORT_ENABLED or fired_this_frame or not CIRCLE_PORTAL_CROSS_ARMED then
      return
    end

    -- Prevent duplicate crossings while the camera remains at the plane. Arm
    -- again only after an actual crossing is no longer reported.
    local swapped = swap_areas()
    if swapped then
      fired_this_frame = true
      CIRCLE_PORTAL_CROSS_ARMED = false
      CIRCLE_PORTAL_MOVED = true
    end
  end,
}

local profile_before = PROFILE_ENABLED and os.clock and os.clock() or nil
local result = WF.portal.update(opts)
local update_seconds = profile_before and (os.clock() - profile_before) or 0

-- Clear the crossing latch after the solver observes a non-crossing frame.
-- Fullscreen settings/events do not participate in crossing or its re-arming.
if result and result.cross_candidate == false then
  CIRCLE_PORTAL_CROSS_ARMED = true
end

local frame_seconds = 0
if PROFILE_ENABLED and os.clock then
  frame_seconds = os.clock() - frame_started
  CIRCLE_PORTAL_PROFILE = {
    frame = profile_frame,
    total_seconds = frame_seconds,
    frame_seconds = frame_seconds,
    update_seconds = update_seconds,
    callback_swap_seconds = swap_seconds,
    portal_stages = result and result.profile or nil,
    other_seconds = math.max(0, frame_seconds - update_seconds - swap_seconds),
    cross_candidate = result and result.cross_candidate or false,
    cross_fired = result and result.cross_fired or false,
    cross_suppressed = result and result.cross_suppressed or nil,
    pool_size = result and result.pool_size or nil,
  }
else
  CIRCLE_PORTAL_PROFILE = nil
end

-- Keep fullscreen illusion handling out of the area-switch trigger path.
-- If a separate visual callback is added later, it must not move these areas.
-- result.fullscreen_committed / result.cover_ratio are available for diagnostics.
return result

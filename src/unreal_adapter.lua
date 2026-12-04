-- unreal_adapter.lua : Wild Life (Unreal Engine) UI integration.
--
-- The ONLY module that calls wl_* functions. Geometry modules never call it.
-- Every wl_* access goes through `api`, so tests can inject a fake engine
-- with unreal_adapter.set_api(fake).
--
-- Chain built under the portal's own UI layer (found or spawned, default name
-- "Portal UI Layer"):
--   Portal UI Layer -> <prefix>1 (UIVerticalBox) -> ... -> <prefix>N -> <prefix>IMG (UIRenderTarget)
-- Boxes clip their children (verified live); the render target is the only painted layer.
-- Chain objects are looked up only BELOW the layer (wl_get_object_below), so
-- several portals can use the same prefix as long as each has its own layer.
-- Found objects are cached per layer+prefix and re-checked with
-- wl_is_object_valid; if the layer is deleted, the next run spawns it again
-- together with the whole chain.
--
-- Spawn quota: the game returns nil after ~3 fresh wl_editor_spawn_prop calls per
-- executed chunk. ensure_chain therefore reuses existing objects by name and
-- reports "spawn_quota" so the caller can run it again in the next frame.

local vector = require("vector")
local matrix = require("matrix")
local frame_solver = require("frame_solver")

local unreal_adapter = {}

unreal_adapter.config = {
  layer_name = "Portal UI Layer",
  layer_prop = "UILayer",
  box_prop = "UIVerticalBox",
  image_prop = "UIRenderTarget",   -- deepest content layer
  -- alignment integers: 0 Left/Top, 1 Center, 2 Right/Bottom, 3 Fill (verified live)
  box_alignment = 3,
  image_alignment = 3,
  set_image_size = true,      -- RenderWidth / RenderHeight (integers) on the render target
  -- options this script never writes, even if passed in image_options
  -- (ReferenceCamera is set up by hand in the game; URL is no longer used)
  protected_options = { ReferenceCamera = true, URL = true },
  option_map = {              -- solver name -> prop option name
    XScale = "XScale", YScale = "YScale", XShear = "XShear", YShear = "YShear",
    RotationOffset = "RotationOffset",
    XPositionOffset = "XPositionOffset", YPositionOffset = "YPositionOffset",
  },
  readback_tol = 1e-3,
}

-- Where the wl_* functions come from. The bundle may be executed in one Lua
-- prop and called from another; the game functions visible in the bundle's
-- own environment are not guaranteed to be the caller's. So the caller can
-- hand over its own table:  WF.unreal_adapter.set_api(_G)  (or opts.api).
local api = nil
local function G(name)
  local f = nil
  if api then f = api[name] end
  if f == nil then f = _G[name] end
  return f
end

function unreal_adapter.set_api(t) api = t end

-- Names of the game functions this adapter uses that are NOT reachable now.
unreal_adapter.REQUIRED = {
  "wl_get_object", "wl_get_object_position", "wl_get_camera_position", "wl_get_camera_rotation",
  "wl_get_screen_width", "wl_get_screen_height", "wl_get_ui_scale", "wl_editor_spawn_prop",
  "wl_set_object_parent", "wl_get_object_parent", "wl_set_object_float_option",
  "wl_get_object_float_option", "wl_set_object_integer_option", "wl_set_object_color_option",
  "wl_make_color", "wl_editor_delete_object", "wl_set_object_visibility",
  "wl_get_object_below",
}
-- Game functions are bound from C++ and need not be Lua functions:
-- type(wl_get_object) can be "userdata" (or a table) with a __call
-- metamethod. They are callable all the same, so only nil, numbers,
-- strings and booleans count as "not callable"; pcall reports the rest.
local function is_callable(v)
  local t = type(v)
  return t == "function" or t == "userdata" or t == "table"
end
unreal_adapter.is_callable = is_callable

function unreal_adapter.check_api()
  local missing = {}
  for i = 1, #unreal_adapter.REQUIRED do
    local n = unreal_adapter.REQUIRED[i]
    if not is_callable(G(n)) then missing[#missing + 1] = n end
  end
  return missing
end

-- Diagnostic: Lua type of every required game function, e.g. for print().
function unreal_adapter.api_types()
  local s = ""
  for i = 1, #unreal_adapter.REQUIRED do
    local n = unreal_adapter.REQUIRED[i]
    s = s .. (i > 1 and ", " or "") .. n .. "=" .. type(G(n))
  end
  return s
end

local function err(code, message) return nil, { code = code, message = message } end

local function call(name, ...)
  local f = G(name)
  if not is_callable(f) then return nil, "missing game function " .. name .. " (type " .. type(f) .. ")" end
  local ok, a = pcall(f, ...)
  if not ok then return nil, tostring(a) end
  return a
end

-- ---------------------------------------------------------------- reading

function unreal_adapter.find(name)
  return call("wl_get_object", name)
end

-- Object named `name` somewhere below `parent` (any depth).
function unreal_adapter.find_below(name, parent)
  if parent == nil then return unreal_adapter.find(name) end
  return call("wl_get_object_below", name, parent)
end

-- false only when the engine says the object is gone; true if it cannot tell.
function unreal_adapter.is_valid(obj)
  if obj == nil then return false end
  local f = G("wl_is_object_valid")
  if not is_callable(f) then return true end
  local ok, v = pcall(f, obj)
  if not ok then return true end
  return v ~= false
end

-- Point object, optionally only below opts.points_parent.
function unreal_adapter.find_point(name, opts)
  local parent_name = opts and opts.points_parent
  if parent_name then
    local parent = unreal_adapter.find(parent_name)
    if not parent then return nil, nil end
    return unreal_adapter.find_below(name, parent)
  end
  return unreal_adapter.find(name)
end

-- The portal's UI layer: opts.layer (name) or config.layer_name.
-- create = true spawns a UILayer with that name when none exists.
function unreal_adapter.get_layer(opts, create)
  local cfg = unreal_adapter.config
  local name = (opts and opts.layer) or cfg.layer_name
  local layer, le = unreal_adapter.find(name)
  if le then return err("engine_error", "wl_get_object('" .. name .. "'): " .. le) end
  if layer and unreal_adapter.is_valid(layer) then return layer, name end
  if not create then return err("missing_layer", "UI layer '" .. name .. "' not found") end
  layer = call("wl_editor_spawn_prop", cfg.layer_prop, name)
  if not layer then return err("spawn_quota", "could not spawn UI layer '" .. name .. "'; run again next frame") end
  return layer, name
end

-- cache[layer_name .. "|" .. prefix] = { layer, boxes = {...}, image, render_w, render_h }
unreal_adapter.cache = {}
function unreal_adapter.clear_cache() unreal_adapter.cache = {} end

function unreal_adapter.read_viewport()
  local w = call("wl_get_screen_width")
  local h = call("wl_get_screen_height")
  return { width = w, height = h }
end

-- UI Layer local space -> screen. The UI scale divides layout units.
function unreal_adapter.root_transform()
  local s = call("wl_get_ui_scale")
  if not vector.is_finite(s) or s <= 0 then s = 1 end
  return matrix.affine_scale(s, s)
end

-- wl_get_camera_rotation() returns (roll, pitch, yaw) in (x, y, z) — verified live.
function unreal_adapter.read_camera()
  local p = call("wl_get_camera_position")
  local r = call("wl_get_camera_rotation")
  if not (p and r) then return nil end
  return { position = { x = p.x, y = p.y, z = p.z },
           rotation = { roll = r.x, pitch = r.y, yaw = r.z } }
end

function unreal_adapter.read_points(names, opts)
  local pts = {}
  for i = 1, #names do
    local o, fe = unreal_adapter.find_point(names[i], opts)
    if fe then return err("engine_error", "wl_get_object('" .. tostring(names[i]) .. "'): " .. fe) end
    if not o then return err("invalid_points", "object '" .. tostring(names[i]) .. "' not found") end
    local p, pe = call("wl_get_object_position", o)
    if not p then
      return err(pe and "engine_error" or "invalid_points",
        "cannot read position of '" .. names[i] .. "'" .. (pe and (": " .. pe) or ""))
    end
    pts[i] = { x = p.x, y = p.y, z = p.z }
  end
  return pts
end

function unreal_adapter.read_params(obj)
  local out = {}
  for k, opt in pairs(unreal_adapter.config.option_map) do
    out[k] = call("wl_get_object_float_option", obj, opt)
  end
  return out
end

-- ---------------------------------------------------------------- writing

function unreal_adapter.write_params(obj, params)
  for i = 1, #frame_solver.PARAM_NAMES do
    local k = frame_solver.PARAM_NAMES[i]
    if not vector.is_finite(params[k]) then return err("invalid_numbers", k .. " is not finite") end
  end
  local map = unreal_adapter.config.option_map
  for i = 1, #frame_solver.PARAM_NAMES do
    local k = frame_solver.PARAM_NAMES[i]
    local _, e = call("wl_set_object_float_option", obj, map[k], params[k])
    if e then return err("engine_error", e) end
  end
  return true
end

-- Writes, reads back and compares.
function unreal_adapter.write_and_verify(obj, params)
  local ok, e = unreal_adapter.write_params(obj, params)
  if not ok then return nil, e end
  local back = unreal_adapter.read_params(obj)
  for i = 1, #frame_solver.PARAM_NAMES do
    local k = frame_solver.PARAM_NAMES[i]
    local b = back[k]
    if type(b) ~= "number" or math.abs(b - params[k]) > unreal_adapter.config.readback_tol * (1 + math.abs(params[k])) then
      return err("readback_mismatch", string.format("%s: wrote %.6g, read %s", k, params[k], tostring(b)))
    end
  end
  return true
end

-- Finds `name` below `layer` or spawns it (spawned props start at the root;
-- the caller parents them). Returns obj, spawned.
local function get_or_spawn(prop, name, layer)
  local o = unreal_adapter.find_below(name, layer)
  if o then return o, false end
  o = call("wl_editor_spawn_prop", prop, name)
  if not o then return nil, false end
  return o, true
end

local function cached_chain(key, n)
  local c = unreal_adapter.cache[key]
  if not c or #c.boxes ~= n then return nil end
  if not unreal_adapter.is_valid(c.layer) or not unreal_adapter.is_valid(c.image) then return nil end
  for i = 1, n do
    if not unreal_adapter.is_valid(c.boxes[i]) then return nil end
  end
  return c
end

-- Makes sure the nested chain of n boxes + render target exists with the right
-- parents below the portal's layer (spawning the layer if it was deleted).
-- opts = { layer = "Portal UI Layer" }. Returns chain table or nil, err.
function unreal_adapter.ensure_chain(prefix, n, opts)
  local cfg = unreal_adapter.config
  local layer, lname = unreal_adapter.get_layer(opts, true)
  if not layer then return nil, lname end
  local key = lname .. "|" .. prefix
  local c = cached_chain(key, n)
  if c and c.layer == layer then return c end

  local parent = layer
  local boxes = {}
  for i = 1, n do
    local b = get_or_spawn(cfg.box_prop, prefix .. i, layer)
    if not b then return err("spawn_quota", "could not spawn " .. prefix .. i .. "; run again next frame") end
    if call("wl_get_object_parent", b) ~= parent then call("wl_set_object_parent", b, parent) end
    call("wl_set_object_integer_option", b, "HorizontalAlignment", cfg.box_alignment)
    call("wl_set_object_integer_option", b, "VerticalAlignment", cfg.box_alignment)
    boxes[i] = b
    parent = b
  end
  local img, spawned = get_or_spawn(cfg.image_prop, prefix .. "IMG", layer)
  if not img then return err("spawn_quota", "could not spawn " .. prefix .. "IMG; run again next frame") end
  if call("wl_get_object_parent", img) ~= parent then call("wl_set_object_parent", img, parent) end
  call("wl_set_object_integer_option", img, "HorizontalAlignment", cfg.image_alignment)
  call("wl_set_object_integer_option", img, "VerticalAlignment", cfg.image_alignment)
  local chain = { boxes = boxes, image = img, layer = layer, layer_name = lname }
  if spawned then
    -- a new render target starts with the screen size (TASKS 2026-12-04 #6)
    local vp = unreal_adapter.read_viewport()
    if vector.is_finite(vp.width) and vector.is_finite(vp.height) then
      unreal_adapter.set_render_size(img, vp.width, vp.height)
      chain.render_w, chain.render_h = math.floor(vp.width + 0.5), math.floor(vp.height + 0.5)
    end
  end
  -- surplus boxes from an earlier, longer chain are removed (only below this layer)
  local k = n + 1
  while k <= n + 256 do
    local extra = unreal_adapter.find_below(prefix .. k, layer)
    if not extra then break end
    call("wl_editor_delete_object", extra)
    k = k + 1
  end
  unreal_adapter.cache[key] = chain
  return chain
end

-- Applies a main.solve result.
-- opts = { layer = "Portal UI Layer", prefix = "PRJ_", color = {r,g,b,a}, verify = true }
function unreal_adapter.apply_chain(result, opts)
  opts = opts or {}
  local cfg = unreal_adapter.config
  local prefix = opts.prefix or "PRJ_"
  local chain, e = unreal_adapter.ensure_chain(prefix, #result.frames, opts)
  if not chain then return false, e end
  local write = (opts.verify == false) and unreal_adapter.write_params or unreal_adapter.write_and_verify
  for i = 1, #result.frames do
    local ok, we = write(chain.boxes[i], result.frames[i].params)
    if not ok then we.message = prefix .. i .. ": " .. we.message; return false, we end
  end
  local ok, we = write(chain.image, result.image.params)
  if not ok then we.message = prefix .. "IMG: " .. we.message; return false, we end
  if cfg.set_image_size then
    local w, h = math.floor(result.image.width + 0.5), math.floor(result.image.height + 0.5)
    if chain.render_w ~= w or chain.render_h ~= h then
      unreal_adapter.set_render_size(chain.image, w, h)
      chain.render_w, chain.render_h = w, h
    end
  end
  unreal_adapter.style_image(chain.image, opts)
  if chain.hidden ~= false then
    call("wl_set_object_visibility", chain.boxes[1] or chain.image, true, true)
    chain.hidden = false
  end
  return true, chain
end

-- RenderWidth / RenderHeight are integer options of UIRenderTarget.
function unreal_adapter.set_render_size(obj, w, h)
  call("wl_set_object_integer_option", obj, "RenderWidth", math.floor(w + 0.5))
  call("wl_set_object_integer_option", obj, "RenderHeight", math.floor(h + 0.5))
end

-- Shows or hides the whole chain (first box and everything under it).
-- opts = { layer = ... }. Returns true if a chain object was found.
function unreal_adapter.set_chain_visible(prefix, visible, opts)
  prefix = prefix or "PRJ_"
  local layer, lname = unreal_adapter.get_layer(opts, false)
  if not layer then return false end
  local root = unreal_adapter.find_below(prefix .. "1", layer) or unreal_adapter.find_below(prefix .. "IMG", layer)
  if not root then return false end
  call("wl_set_object_visibility", root, visible, true)
  local c = unreal_adapter.cache[lname .. "|" .. prefix]
  if c then c.hidden = not visible end
  return true
end

-- Extra content-layer options. The color is left at its default (white)
-- unless opts.color is given. Protected options (ReferenceCamera, URL) are
-- never written.
-- opts.image_options = { float = {...}, integer = {...}, string = {...}, bool = {...} }
function unreal_adapter.style_image(img, opts)
  opts = opts or {}
  local c = opts.color
  local mk = G("wl_make_color")
  if c and mk then call("wl_set_object_color_option", img, "Color", mk(c.r, c.g, c.b, c.a)) end
  local extra = opts.image_options
  if extra then
    local protected = unreal_adapter.config.protected_options
    local function each(t, setter)
      for k, v in pairs(t or {}) do
        if not protected[k] then call(setter, img, k, v) end
      end
    end
    each(extra.float, "wl_set_object_float_option")
    each(extra.integer, "wl_set_object_integer_option")
    each(extra.string, "wl_set_object_string_option")
    each(extra.bool, "wl_set_object_bool_option")
  end
end

-- Reverts all parent transformations on the image under an EXISTING chain
-- (for example a hierarchy built by hand). Reads the boxes' options from the
-- game, computes the inverse, writes it to the image.
-- opts = { prefix = "PRJ_" }  -> boxes PRJ_1, PRJ_2, ... and image PRJ_IMG
--     or { boxes = {"Box A", "Box B"}, image = "My Image" }
--     + image_rect = {x,y,w,h} (screen rect for the restored image, default viewport),
--       model = {...} (pivot, base, mode ...), color, image_options, verify
function unreal_adapter.restore_image(opts)
  opts = opts or {}
  if opts.api then unreal_adapter.set_api(opts.api) end
  local cfg = unreal_adapter.config
  -- the layer is optional here (hand-built hierarchies): without it names are global
  local layer = unreal_adapter.get_layer(opts, false)
  local function lookup(name) return unreal_adapter.find_below(name, layer) end
  local names = opts.boxes
  if not names then
    names = {}
    local prefix = opts.prefix or "PRJ_"
    local k = 1
    while lookup(prefix .. k) do names[k] = prefix .. k; k = k + 1 end
  end
  local boxes, params = {}, {}
  for i = 1, #names do
    local b = lookup(names[i])
    if not b then return false, { code = "missing_box", message = "box '" .. tostring(names[i]) .. "' not found" } end
    boxes[i] = b
    params[i] = unreal_adapter.read_params(b)
  end
  local parent = boxes[#boxes] or layer
  if not parent then return false, { code = "missing_layer", message = "no parent for the image" } end
  local image_name = opts.image or ((opts.prefix or "PRJ_") .. "IMG")
  local img, spawned = get_or_spawn(cfg.image_prop, image_name, layer)
  if not img then return false, { code = "spawn_quota", message = "could not spawn " .. image_name } end
  if spawned then
    local vp0 = unreal_adapter.read_viewport()
    if vector.is_finite(vp0.width) and vector.is_finite(vp0.height) then
      unreal_adapter.set_render_size(img, vp0.width, vp0.height)
    end
  end
  if call("wl_get_object_parent", img) ~= parent then call("wl_set_object_parent", img, parent) end
  call("wl_set_object_integer_option", img, "HorizontalAlignment", cfg.image_alignment)
  call("wl_set_object_integer_option", img, "VerticalAlignment", cfg.image_alignment)

  local vp = unreal_adapter.read_viewport()
  local m = {}
  for k, v in pairs(opts.model or {}) do m[k] = v end
  m.width, m.height = m.width or vp.width, m.height or vp.height
  m.root = m.root or unreal_adapter.root_transform()
  m.image_rect = opts.image_rect or m.image_rect
  local model = frame_solver.make_model(m)
  local res, e = frame_solver.restore_image(params, model)
  if not res then return false, e end
  local write = (opts.verify == false) and unreal_adapter.write_params or unreal_adapter.write_and_verify
  local ok, we = write(img, res.params)
  if not ok then return false, we end
  if cfg.set_image_size then
    unreal_adapter.set_render_size(img, res.width, res.height)
  end
  unreal_adapter.style_image(img, opts)
  return true, res
end

-- Removes the chain (boxes and render target) below the portal's layer.
-- opts = { layer = ..., remove_layer = false }
function unreal_adapter.remove_chain(prefix, opts)
  prefix = prefix or "PRJ_"
  local removed = 0
  local layer, lname = unreal_adapter.get_layer(opts, false)
  if not layer then return 0 end
  unreal_adapter.cache[lname .. "|" .. prefix] = nil
  local img = unreal_adapter.find_below(prefix .. "IMG", layer)
  if img then call("wl_editor_delete_object", img); removed = removed + 1 end
  local found = {}
  local k = 1
  while k <= 256 do
    local b = unreal_adapter.find_below(prefix .. k, layer)
    if not b then break end
    found[#found + 1] = b
    k = k + 1
  end
  for i = #found, 1, -1 do  -- deepest first
    call("wl_editor_delete_object", found[i])
    removed = removed + 1
  end
  if opts and opts.remove_layer then
    call("wl_editor_delete_object", layer)
    removed = removed + 1
  end
  return removed
end

return unreal_adapter

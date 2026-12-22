-- portal.lua : Wild Life (Unreal Engine) portal integration.
--
-- The only module that names wl_* functions: it reads the game (camera, point
-- objects, screen size, prop options), builds the UI chain and writes the solved
-- transforms. Geometry lives in main / frame_solver / projection / polygon*, and
-- none of them may name a game function. The game functions are called directly:
-- the Lua global context is shared by every script in the game, so they are always
-- reachable; tests install a fake engine as the same globals (tests/cases.lua).
-- A game function that raises a Lua error is caught by portal.update and comes
-- back as code "engine_error".
--
-- Chain built under the portal's own UI layer (found or spawned, default name
-- "Portal UI Layer"):
--   Portal UI Layer -> <prefix>1 (UIVerticalBox) -> ... -> <prefix>M -> <prefix>IMG (UIRenderTarget)
-- M is the box POOL (portal.pool_for_points(#points)), created once and kept:
-- a solve that needs fewer boxes writes IDENTITY_PARAMS into the spares instead
-- of deleting them (prop creation is the expensive part, writing a constant is
-- not). Boxes clip their children (verified live); the render target is the only
-- painted layer, and it hangs under the deepest pool box, which with identity
-- spares has the same accumulated transform as the deepest used box.
-- Chain objects are looked up only BELOW the layer (wl_get_object_below), so
-- several portals can use the same prefix as long as each has its own layer.
-- Found objects are cached per layer+prefix and re-checked with
-- wl_is_object_valid; if the layer is deleted, the next run spawns it again
-- together with the whole chain.
--
-- Spawn quota: the game returns nil after ~3 fresh wl_editor_spawn_prop calls per
-- executed chunk, so a pool fills over about ceil((M + 1) / 3) frames. ensure_chain
-- reuses the objects that already exist; while the pool is incomplete the render
-- target hangs under the deepest box that exists, so the portal works from the
-- first frame, and "spawn_quota" is reported only when the boxes this solve needs
-- are not there yet.

local vector = require("vector")
local matrix = require("matrix")
local frame_solver = require("frame_solver")
local projection = require("projection")
local main = require("main")

local portal = {}

portal.config = {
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

-- The transform a box keeps while the current solve does not use it. With Fill
-- alignment these options make the box's rect equal its parent's, so the box
-- cuts nothing: A_k = A_(k-1) for every spare, hence the accumulated transform
-- of the deepest pool box equals that of the deepest used box, and the render
-- target's solved params (solved against A_used) stay exact.
portal.IDENTITY_PARAMS = {
  XScale = 1, YScale = 1, XShear = 0, YShear = 0,
  RotationOffset = 0, XPositionOffset = 0, YPositionOffset = 0,
}

-- The box pool: how many boxes to create ONCE for a point array, not how many
-- one solve happens to need. Bound: one box consumes at least one strip; strips
-- <= edges of the clipped polygon; a convex polygon gains at most one vertex per
-- clip plane (X, Y, near and the optional far) => vertices <= points + 4 =>
-- frame_count <= points + 4. Measured over 4,000 random 4-point scenes the bound
-- is reached (8 clipped vertices) while the deepest chain ever needed was 5, so
-- a few permanent spares are the price of never re-spawning a box.
function portal.pool_for_points(n)
  local pool = (n or 0) + 4
  if pool > projection.MAX_POINTS + 4 then pool = projection.MAX_POINTS + 4 end
  return pool
end

local function err(code, message) return nil, { code = code, message = message } end

-- Wraps an engine-level failure for the update path (DOCUMENTATION.md section 6
-- lists every code together with the stage that produces it).
local function fail(stage, e)
  return { status = "error", stage = stage, code = e and e.code or "unknown", message = e and e.message or "",
           behind_camera = e and e.behind_camera }
end

-- ---------------------------------------------------------------- reading

-- Game object named `name` (anywhere in the scene), or nil.
function portal.find(name)
  return wl_get_object(name)
end

-- Object named `name` somewhere below `parent` (any depth); nil when absent.
-- parent = nil searches the whole scene.
function portal.find_below(name, parent)
  if parent == nil then return portal.find(name) end
  return wl_get_object_below(name, parent)
end

-- false when the engine says the object is gone (deleted).
function portal.is_valid(obj)
  if obj == nil then return false end
  return wl_is_object_valid(obj) ~= false
end

-- Point object, optionally only below opts.points_parent.
function portal.find_point(name, opts)
  local parent_name = opts and opts.points_parent
  if parent_name then
    local parent = portal.find(parent_name)
    if not parent then return nil, nil end
    return portal.find_below(name, parent)
  end
  return portal.find(name)
end

-- The portal's UI layer: opts.layer (name) or config.layer_name.
-- create = true spawns a UILayer with that name when none exists.
-- Returns layer, layer_name  |  nil, { code, message } (missing_layer / spawn_quota).
function portal.get_layer(opts, create)
  local cfg = portal.config
  local name = (opts and opts.layer) or cfg.layer_name
  local layer = portal.find(name)
  if layer and portal.is_valid(layer) then return layer, name end
  if not create then return err("missing_layer", "UI layer '" .. name .. "' not found") end
  layer = wl_editor_spawn_prop(cfg.layer_prop, name)
  if not layer then return err("spawn_quota", "could not spawn UI layer '" .. name .. "'; run again next frame") end
  return layer, name
end

-- cache[layer_name .. "|" .. prefix] = { layer, boxes = {...}, image, pool, used, render_w, render_h }
-- The crossing state (portal.cross_state, defined further down) is keyed the same way,
-- and clearing the cache clears it with it: the next frame re-anchors and cannot fire
-- a crossing.
portal.cache = {}
function portal.clear_cache()
  portal.cache, portal.cross_state, portal.ownership = {}, {}, {}
end

function portal.read_viewport()
  local w = wl_get_screen_width()
  local h = wl_get_screen_height()
  return { width = w, height = h }
end

-- UI Layer local space -> screen. The UI scale divides layout units.
function portal.ui_scale()
  local s = wl_get_ui_scale()
  if not vector.is_finite(s) or s <= 0 then s = 1 end
  return s
end

function portal.root_transform()
  local s = portal.ui_scale()
  return matrix.affine_scale(s, s)
end

-- Size of a screen-filling widget in layout units.
function portal.layout_size()
  local vp, s = portal.read_viewport(), portal.ui_scale()
  if not (vector.is_finite(vp.width) and vector.is_finite(vp.height)) then return vp end
  return { width = vp.width / s, height = vp.height / s }
end

-- Copy of `model` with root and base filled in for the current UI scale.
-- The viewport and the projected polygon are in screen pixels, but a box that
-- fills the layer is measured in layout units: screen / ui_scale. Pivot,
-- offsets and the frame corners all depend on that size.
-- Values already given by the caller are kept; a caller-supplied root means the
-- caller describes the layout, so base is not derived then.
function portal.ui_model(model, viewport)
  local m = {}
  for k, v in pairs(model or {}) do m[k] = v end
  if m.root == nil then
    local s = portal.ui_scale()
    m.root = matrix.affine_scale(s, s)
    if m.base == nil then
      m.base = { x = 0, y = 0, w = (m.width or viewport.width) / s, h = (m.height or viewport.height) / s }
    end
  end
  return m
end

-- wl_get_camera_rotation() returns (roll, pitch, yaw) in (x, y, z) -- verified live.
function portal.read_camera()
  local p = wl_get_camera_position()
  local r = wl_get_camera_rotation()
  if not (p and r) then return nil end
  return { position = { x = p.x, y = p.y, z = p.z },
           rotation = { roll = r.x, pitch = r.y, yaw = r.z } }
end

-- World positions of the named point objects, in the given order.
-- opts = { points_parent? }. Returns { {x,y,z}, ... } | nil, { code, message }.
function portal.read_points(names, opts)
  local pts = {}
  for i = 1, #names do
    local o = portal.find_point(names[i], opts)
    if not o then return err("invalid_points", "object '" .. tostring(names[i]) .. "' not found") end
    local p = wl_get_object_position(o)
    if not p then return err("invalid_points", "cannot read position of '" .. names[i] .. "'") end
    pts[i] = { x = p.x, y = p.y, z = p.z }
  end
  return pts
end

function portal.read_params(obj)
  local out = {}
  for k, opt in pairs(portal.config.option_map) do
    out[k] = wl_get_object_float_option(obj, opt)
  end
  return out
end

-- ---------------------------------------------------------------- writing

function portal.write_params(obj, params)
  for i = 1, #frame_solver.PARAM_NAMES do
    local k = frame_solver.PARAM_NAMES[i]
    if not vector.is_finite(params[k]) then return err("invalid_numbers", k .. " is not finite") end
  end
  local map = portal.config.option_map
  for i = 1, #frame_solver.PARAM_NAMES do
    local k = frame_solver.PARAM_NAMES[i]
    wl_set_object_float_option(obj, map[k], params[k])
  end
  return true
end

-- Writes, reads back and compares.
function portal.write_and_verify(obj, params)
  local ok, e = portal.write_params(obj, params)
  if not ok then return nil, e end
  local back = portal.read_params(obj)
  for i = 1, #frame_solver.PARAM_NAMES do
    local k = frame_solver.PARAM_NAMES[i]
    local b = back[k]
    if type(b) ~= "number" or math.abs(b - params[k]) > portal.config.readback_tol * (1 + math.abs(params[k])) then
      return err("readback_mismatch", string.format("%s: wrote %.6g, read %s", k, params[k], tostring(b)))
    end
  end
  return true
end

-- The engine stores positions in single precision, so a written position comes back with
-- about 1.2e-7 of the COORDINATE of error: one ulp at 1e5 cm is 0.008 cm. That is the floor the
-- read-back of a point move is compared with - never an absolute epsilon, which would be either
-- blind at 100 m or noisy at 1 cm (the same reasoning as main.plane_state's eps floor).
local function pos_tol(p)
  return 4 * main.FLOAT_EPS * math.max(math.abs(p.x), math.abs(p.y), math.abs(p.z), 1)
end

-- J-5, the destination: the portal TRAVELS (PLAN_CROSSING.md section J-5).
-- Adds the world vector `offset` (cm) to every point prop, so the aperture keeps its shape,
-- its size and its normal and only its PLACE changes - which is why the offset is a vector and
-- not a distance. Every prop is resolved AND read BEFORE the first write, so a name that cannot
-- be found, or a position that cannot be read, leaves every point exactly where it was.
-- Writes are read back unless opts.verify = false; the result says how many points moved,
-- whether the read-back agreed, and the worst gap.
-- opts = { points_parent?, verify? }. Returns { points, offset, verified, max_error } | nil, e.
function portal.move_points(names, offset, opts)
  local off = vector.to3(offset)   -- nil unless all three components are finite numbers
  if not off then
    return err("invalid_offset", "portal_offset must be finite numbers")
  end
  local props, from = {}, {}
  for i = 1, #names do
    local o = portal.find_point(names[i], opts)
    if not o then return err("invalid_points", "point '" .. tostring(names[i]) .. "' not found") end
    local p = vector.to3(wl_get_object_position(o))
    if not p then return err("invalid_points", "cannot read the position of '" .. names[i] .. "'") end
    props[i], from[i] = o, p
  end
  local moved, max_err, verified = 0, 0, true
  local check = opts.verify ~= false
  for i = 1, #names do
    local to = vector.add3(from[i], off)
    wl_set_object_position(props[i], to.x, to.y, to.z)
    moved = moved + 1
    if check then
      local back = wl_get_object_position(props[i])
      local e = math.huge
      if back then
        e = math.max(math.abs(back.x - to.x), math.abs(back.y - to.y), math.abs(back.z - to.z))
      end
      if e > pos_tol(to) then verified = false end
      if e < math.huge and e > max_err then max_err = e end
    end
  end
  -- opts.verify = false says do not read back, so the answer must not claim a verification:
  -- those two keys are simply absent, and points + offset still say what was asked for.
  if not check then return { points = moved, offset = off, checked = false } end
  return { points = moved, offset = off, verified = verified, max_error = max_err }
end

-- Finds `name` below `layer` or spawns it (spawned props start at the root;
-- the caller parents them). Returns obj, spawned.
local function get_or_spawn(prop, name, layer)
  local o = portal.find_below(name, layer)
  if o then return o, false end
  o = wl_editor_spawn_prop(prop, name)
  if not o then return nil, false end
  return o, true
end

local function cached_chain(key, pool)
  local c = portal.cache[key]
  if not c or c.pool ~= pool or c.partial or #c.boxes == 0 then return nil end
  if not portal.is_valid(c.layer) or not portal.is_valid(c.image) then return nil end
  for i = 1, #c.boxes do
    if not portal.is_valid(c.boxes[i]) then return nil end
  end
  return c
end

-- Makes sure the box POOL exists below the portal's layer, nested
-- 1 -> 2 -> ... -> pool, with the render target under the deepest box that exists
-- (pool = portal.pool_for_points(#points)). A solve that needs fewer boxes does
-- NOT delete them: apply_chain writes IDENTITY_PARAMS into the spares. Boxes
-- disappear only when the pool itself shrinks (fewer points) or through
-- remove_chain.
-- The game spawns ~3 fresh props per executed chunk, so a new pool fills over
-- about ceil((pool + 1) / 3) frames. While it is incomplete chain.partial is true
-- and the render target hangs under the deepest box that exists, so the portal
-- already renders correctly from the first frame instead of waiting for the pool.
-- opts = { layer = "Portal UI Layer" }. Returns chain | nil, { code, message }.
function portal.ensure_chain(prefix, pool, opts)
  local cfg = portal.config
  local layer, lname = portal.get_layer(opts, true)
  if not layer then return nil, lname end
  local key = lname .. "|" .. prefix
  local c = cached_chain(key, pool)
  if c and c.layer == layer then return c end

  local boxes = {}
  local partial = false
  local parent = layer
  for i = 1, pool do
    local b, spawned = get_or_spawn(cfg.box_prop, prefix .. i, layer)
    if not b then partial = true; break end
    if wl_get_object_parent(b) ~= parent then wl_set_object_parent(b, parent) end
    wl_set_object_integer_option(b, "HorizontalAlignment", cfg.box_alignment)
    wl_set_object_integer_option(b, "VerticalAlignment", cfg.box_alignment)
    if spawned then
      -- a fresh box starts as a passthrough, so an untouched spare cuts nothing
      -- (write_params: one write, no read-back, only when the box is new)
      portal.write_params(b, portal.IDENTITY_PARAMS)
    end
    boxes[i] = b
    parent = b
  end
  local img, spawned = get_or_spawn(cfg.image_prop, prefix .. "IMG", layer)
  if not img then return err("spawn_quota", "could not spawn " .. prefix .. "IMG; run again next frame") end
  if wl_get_object_parent(img) ~= parent then wl_set_object_parent(img, parent) end
  wl_set_object_integer_option(img, "HorizontalAlignment", cfg.image_alignment)
  wl_set_object_integer_option(img, "VerticalAlignment", cfg.image_alignment)
  local chain = { boxes = boxes, image = img, layer = layer, layer_name = lname,
                  pool = pool, used = 0 }
  if partial then chain.partial = true end
  if spawned then
    -- a new render target starts with the screen size (TASKS 2026-12-04 #6),
    -- in layout units: screen / ui_scale
    local vp = portal.layout_size()
    if vector.is_finite(vp.width) and vector.is_finite(vp.height) then
      portal.set_render_size(img, vp.width, vp.height)
      chain.render_w, chain.render_h = math.floor(vp.width + 0.5), math.floor(vp.height + 0.5)
    end
  end
  -- the pool shrank (fewer points than before): the boxes above it go away
  local k = pool + 1
  while k <= pool + 256 do
    local extra = portal.find_below(prefix .. k, layer)
    if not extra then break end
    wl_editor_delete_object(extra)
    k = k + 1
  end
  portal.cache[key] = chain
  return chain
end

-- Writes a validated main.solve result into the pool (boxes + render target).
-- opts = { layer = "Portal UI Layer", prefix = "PRJ_", color = {r,g,b,a}, verify = true }
-- Returns true, chain  |  false, { code, message }. Nothing is written when the
-- result fails main.validate_result (invalid_result), or when the pool cannot be
-- built (missing_layer / spawn_quota). Also sets result.pool_size.
function portal.apply(result, opts)
  local ok, m = main.validate_result(result)
  if not ok then return false, { code = "invalid_result", message = m } end
  return portal.apply_chain(result, opts)
end

-- Applies a solved result to the pool. Called through portal.apply so that
-- every write path validates first; the result must have status "ok".
-- The pool size comes from the point count of the solve
-- (result.diagnostics.point_count), so the chain does not change shape while
-- the camera moves: only the transforms change.
function portal.apply_chain(result, opts)
  opts = opts or {}
  local cfg = portal.config
  local prefix = opts.prefix or "PRJ_"
  local points = result.diagnostics and result.diagnostics.point_count or #result.frames
  local used = #result.frames
  local pool = portal.pool_for_points(points)
  result.pool_size = pool
  if used > pool then
    -- cannot happen with the bound in pool_for_points; reported, never hidden,
    -- and checked BEFORE ensure_chain so no prop is created for a result the
    -- pool cannot hold
    return false, { code = "pool_too_small",
      message = string.format("%d boxes are needed for %d points, the pool holds %d", used, points, pool) }
  end
  local chain, e = portal.ensure_chain(prefix, pool, opts)
  if not chain then return false, e end
  if used > #chain.boxes then
    return false, { code = "spawn_quota",
      message = "the pool is still being built: " .. #chain.boxes .. " of " .. pool ..
        " boxes exist; run again next frame" }
  end
  local write = (opts.verify == false) and portal.write_params or portal.write_and_verify
  for i = 1, used do
    local ok, we = write(chain.boxes[i], result.frames[i].params)
    if not ok then we.message = prefix .. i .. ": " .. we.message; return false, we end
  end
  -- Spares: only the boxes the PREVIOUS apply used come back to identity, once
  -- (write_params, no read-back: it is the constant the engine accepted when the
  -- box was spawned). A box that has been spare since it was spawned costs
  -- nothing, so the steady state has no writes outside the used boxes.
  for i = used + 1, math.min(chain.used or 0, #chain.boxes) do
    portal.write_params(chain.boxes[i], portal.IDENTITY_PARAMS)
  end
  local ok, we = write(chain.image, result.image.params)
  if not ok then we.message = prefix .. "IMG: " .. we.message; return false, we end
  if cfg.set_image_size then
    local w, h = math.floor(result.image.width + 0.5), math.floor(result.image.height + 0.5)
    if chain.render_w ~= w or chain.render_h ~= h then
      portal.set_render_size(chain.image, w, h)
      chain.render_w, chain.render_h = w, h
    end
  end
  portal.style_image(chain.image, opts)
  if chain.hidden ~= false then
    wl_set_object_visibility(chain.boxes[1] or chain.image, true, true)
    chain.hidden = false
  end
  chain.used = used
  return true, chain
end

-- H-2: the COMMITTED state of a fullscreen portal (PLAN_CROSSING.md section H). Every
-- pool box gets IDENTITY_PARAMS, so the intersection of the chain is exactly the viewport
-- rect and the render target fills it: no sliver of the real world is possible at either
-- edge of the illusion, and the coverage cannot flicker, because the chain is BINARY -
-- full cover, or the actual shape. The pool already exists, so this costs WRITES (7
-- per box plus the image), not SPAWNS: that is the payoff of the box-pool work.
-- opts = { layer = ..., prefix = ..., verify = ... }; pool is the number of boxes the
-- chain should hold (portal.pool_for_points(#points)), or nil to keep the cached chain's
-- pool. Returns true, { boxes, pool } | false, { code, message }; with no cached chain
-- and no pool argument it answers missing_chain instead of writing anything.
function portal.commit_chain(prefix, opts, pool)
  opts = opts or {}
  prefix = prefix or "PRJ_"
  local chain
  if pool then
    -- the loop always knows the pool size (portal.pool_for_points(#points)), so the
    -- chain - and the UI layer under it - are created exactly as portal.apply would
    local c, e = portal.ensure_chain(prefix, pool, opts)
    if not c then return false, e end
    chain = c
  else
    local lname = (opts and opts.layer) or portal.config.layer_name
    chain = portal.cache[lname .. "|" .. prefix]
    if not chain then
      return false, { code = "missing_chain",
        message = "no chain cached for '" .. prefix .. "' under '" .. lname ..
          "': call portal.apply once, or pass the pool size" }
    end
  end
  local write = (opts.verify == false) and portal.write_params or portal.write_and_verify
  for i = 1, #chain.boxes do
    local ok, we = write(chain.boxes[i], portal.IDENTITY_PARAMS)
    if not ok then
      we.message = prefix .. i .. ": " .. we.message
      return false, we
    end
  end
  -- the image goes to identity too: with every box at identity the inverse of the
  -- parent chain IS the identity, which is what fills the viewport
  local ok, we = write(chain.image, portal.IDENTITY_PARAMS)
  if not ok then
    we.message = prefix .. "IMG: " .. we.message
    return false, we
  end
  if chain.hidden ~= false then
    wl_set_object_visibility(chain.boxes[1] or chain.image, true, true)
    chain.hidden = false
  end
  -- the content options keep working while COMMITTED: the color and image_options are
  -- not part of the transform, so they are still written
  portal.style_image(chain.image, opts)
  -- every box counts as used, so the next real apply writes the solved shape back into
  -- the boxes it needs and returns the rest to identity through its usual spare path
  chain.used = #chain.boxes
  return true, { boxes = #chain.boxes, pool = chain.pool, partial = chain.partial == true }
end

-- RenderWidth / RenderHeight are integer options of UIRenderTarget.
function portal.set_render_size(obj, w, h)
  wl_set_object_integer_option(obj, "RenderWidth", math.floor(w + 0.5))
  wl_set_object_integer_option(obj, "RenderHeight", math.floor(h + 0.5))
end

-- Shows or hides the whole chain (first box and everything under it).
-- opts = { layer = ... }. Returns true if a chain object was found.
function portal.set_chain_visible(prefix, visible, opts)
  prefix = prefix or "PRJ_"
  local layer, lname = portal.get_layer(opts, false)
  if not layer then return false end
  local root = portal.find_below(prefix .. "1", layer) or portal.find_below(prefix .. "IMG", layer)
  if not root then return false end
  wl_set_object_visibility(root, visible, true)
  local c = portal.cache[lname .. "|" .. prefix]
  if c then c.hidden = not visible end
  return true
end

-- Extra content-layer options. The color is left at its default (white)
-- unless opts.color is given. Protected options (ReferenceCamera, URL) are
-- never written.
-- opts.image_options = { float = {...}, integer = {...}, string = {...}, bool = {...} }
function portal.style_image(img, opts)
  opts = opts or {}
  local c = opts.color
  if c then wl_set_object_color_option(img, "Color", wl_make_color(c.r, c.g, c.b, c.a)) end
  local extra = opts.image_options
  if extra then
    local protected = portal.config.protected_options
    local function each(t, setter)
      for k, v in pairs(t or {}) do
        if not protected[k] then setter(img, k, v) end
      end
    end
    each(extra.float, wl_set_object_float_option)
    each(extra.integer, wl_set_object_integer_option)
    each(extra.string, wl_set_object_string_option)
    each(extra.bool, wl_set_object_bool_option)
  end
end

-- Reverts all parent transformations on the image under an EXISTING chain
-- (for example a hierarchy built by hand). Reads the boxes' options from the
-- game, computes the inverse, writes it to the image.
-- Returns true, { status = "ok", image = {params, corner_error, width, height} }
--      | false, { code, message } (missing_box / missing_layer / spawn_quota / solver codes).
-- opts = { prefix = "PRJ_" }  -> boxes PRJ_1, PRJ_2, ... and image PRJ_IMG
--     or { boxes = {"Box A", "Box B"}, image = "My Image" }
--     + image_rect = {x,y,w,h} (screen rect for the restored image, default viewport),
--       model = {...} (pivot, base, mode ...), color, image_options, verify
-- A pooled chain needs no special handling: the spares are read like the others
-- and contribute the identity, so the inverse is the same one the solver used.
function portal.restore_image(opts)
  opts = opts or {}
  local cfg = portal.config
  -- the layer is optional here (hand-built hierarchies): without it names are global
  local layer = portal.get_layer(opts, false)
  local function lookup(name) return portal.find_below(name, layer) end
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
    params[i] = portal.read_params(b)
  end
  local parent = boxes[#boxes] or layer
  if not parent then return false, { code = "missing_layer", message = "no parent for the image" } end
  local image_name = opts.image or ((opts.prefix or "PRJ_") .. "IMG")
  local img, spawned = get_or_spawn(cfg.image_prop, image_name, layer)
  if not img then return false, { code = "spawn_quota", message = "could not spawn " .. image_name } end
  if spawned then
    local vp0 = portal.layout_size()
    if vector.is_finite(vp0.width) and vector.is_finite(vp0.height) then
      portal.set_render_size(img, vp0.width, vp0.height)
    end
  end
  if wl_get_object_parent(img) ~= parent then wl_set_object_parent(img, parent) end
  wl_set_object_integer_option(img, "HorizontalAlignment", cfg.image_alignment)
  wl_set_object_integer_option(img, "VerticalAlignment", cfg.image_alignment)

  local vp = portal.read_viewport()
  local m = portal.ui_model(opts.model, vp)
  m.width, m.height = m.width or vp.width, m.height or vp.height
  m.image_rect = opts.image_rect or m.image_rect
  local model = frame_solver.make_model(m)
  local res, e = frame_solver.restore_image(params, model)
  if not res then return false, e end
  local write = (opts.verify == false) and portal.write_params or portal.write_and_verify
  local ok, we = write(img, res.params)
  if not ok then return false, we end
  if cfg.set_image_size then
    portal.set_render_size(img, res.width, res.height)
  end
  portal.style_image(img, opts)
  return true, res
end

-- Removes the chain (every box of the pool and the render target) below the
-- portal's layer. This is one of the two places boxes may disappear; the other
-- is a shrinking pool (fewer points).
-- opts = { layer = ..., remove_layer = false }
-- Returns the number of deleted objects.
function portal.remove_chain(prefix, opts)
  prefix = prefix or "PRJ_"
  local removed = 0
  local layer, lname = portal.get_layer(opts, false)
  if not layer then return 0 end
  portal.cache[lname .. "|" .. prefix] = nil
  portal.cross_state[lname .. "|" .. prefix] = nil
  -- the ownership record must go with the portal it names, otherwise a rebuilt portal inherits
  -- a winner that no longer exists
  local key = lname .. "|" .. prefix
  for _, own in pairs(portal.ownership) do
    if own.winner == key then own.winner = nil end
  end
  local img = portal.find_below(prefix .. "IMG", layer)
  if img then wl_editor_delete_object(img); removed = removed + 1 end
  local found = {}
  local k = 1
  while k <= 256 do
    local b = portal.find_below(prefix .. k, layer)
    if not b then break end
    found[#found + 1] = b
    k = k + 1
  end
  for i = #found, 1, -1 do  -- deepest first
    wl_editor_delete_object(found[i])
    removed = removed + 1
  end
  if opts and opts.remove_layer then
    wl_editor_delete_object(layer)
    removed = removed + 1
  end
  return removed
end

-- ------------------------------------------------------------- the game loop

-- Point objects for portal.update: explicit names, or point_001, point_002, ...
-- for as long as they exist (so 3, 5, 6 ... points work without listing them).
local function discover_points(opts)
  if opts.point_names then return opts.point_names end
  local prefix = opts.point_prefix or "point_"
  local names = {}
  for k = 1, projection.MAX_POINTS do
    local name = prefix .. string.format("%03d", k)
    if not portal.find_point(name, opts) then break end
    names[k] = name
  end
  return names
end

-- ------------------------------------------------------------- crossing state
-- portal.cache describes the PROPS. The crossing state is kept apart, under the same
-- key (layer_name .. "|" .. prefix), because a chain can be rebuilt from the game while
-- the state must never be invented from it: a portal whose state is gone re-anchors on
-- the next frame and cannot fire a crossing there (PLAN_CROSSING.md section G, "a brand new
-- portal must not fire on frame 1").
portal.cross_state = {}
function portal.cross_key(opts)
  local lname = (opts and opts.layer) or portal.config.layer_name
  return lname .. "|" .. (opts and opts.prefix or "PRJ_")
end
-- The caller owns the teleport (which world the player is in is game policy, not
-- geometry), so this is what it needs to keep its own side state straight after moving
-- the player or the portal. Only the PLANE part is cleared: moving a portal does not
-- end a fullscreen illusion, so the latch (see portal.uncommit) survives this call.
function portal.reset_plane(prefix, opts)
  local lname = (opts and opts.layer) or portal.config.layer_name
  local st = portal.cross_state[lname .. "|" .. (prefix or "PRJ_")]
  if not st then return false end
  st.prev_camera, st.last_sign, st.cooldown, st.cross_frames = nil, 0, 0, {}
  st.frames, st.band_side, st.band_reach = 0, 0, 0
  return true
end

-- The other half of the same state entry: the fullscreen render latch. Uncommitting writes
-- the solved shape on the NEXT frame instead of the identity chain; coverage may latch again
-- while still full. The latch stabilizes rendering only and has no teleport callbacks.
function portal.uncommit(prefix, opts)
  local lname = (opts and opts.layer) or portal.config.layer_name
  local st = portal.cross_state[lname .. "|" .. (prefix or "PRJ_")]
  if not st then return false end
  st.fullscreen_committed, st.force_apply = false, true
  return true
end

local CROSS_MODES = { ["aperture+cover"] = true, ["aperture"] = true, ["plane"] = true }

-- Ownership is GLOBAL per frame, so a per-portal call cannot decide it (PLAN_CROSSING.md
-- section J). portal.update_all measures every portal, decides who owns the screen, and only
-- then lets the winner draw. The record holds the last winner so ownership can be sticky
-- (J-4). It is state, so portal.clear_cache() drops it with the rest.
portal.ownership = {}

-- The pure part: this frame's plane test, measured against the position the state remembers.
-- Runs BEFORE main.solve on purpose: the crossing frame is usually the edge-on sliver where
-- the solve refuses to build a chain, and the crossing must still be decided.
local function cross_geometry(opts, points, camera, st, viewport, projection_opts)
  if not (camera and camera.position) then
    st.prev_camera = nil        -- a lost camera must not become a giant step
    return nil
  end
  local mode = opts.cross_mode or "aperture+cover"
  if not CROSS_MODES[mode] then mode = "aperture+cover" end
  local prev = opts.prev_camera or st.prev_camera
  if opts.portal_moved or opts.reanchor then
    -- the plane moved (portal_moved) or the player teleported (reanchor, J-0): the stored
    -- camera position and the stored side mean nothing any more, so both are dropped, the
    -- reverse band goes with them (it is measured against a plane that has moved), and the
    -- state re-anchors from this frame
    prev, st.last_sign = nil, 0
    st.band_side, st.band_reach = 0, 0
  end
  local actual = camera.position
  local frames = math.max(0, math.floor(tonumber(opts.cross_frames) or 1))
  local endpoint = actual
  if prev and frames > 0 then
    endpoint = { x = actual.x + (actual.x - prev.x) * frames,
      y = actual.y + (actual.y - prev.y) * frames,
      z = actual.z + (actual.z - prev.z) * frames }
  end
  local crossing_camera = camera
  if endpoint ~= actual then
    crossing_camera = {}
    for k, v in pairs(camera) do crossing_camera[k] = v end
    crossing_camera.position = endpoint
  end
  local x = main.cross_test(points, crossing_camera, prev, projection_opts, viewport,
    { cover_back = opts.cover_back })
  if not x then return nil end
  x.cross_mode, x.camera_position, x.predicted_position, x.prediction_frames = mode, actual, endpoint, frames
  return x
end

-- Silent bounded frame history; global access is intentional for in-game inspection.
PORTAL_DEBUG = PORTAL_DEBUG or { enabled = false, limit = 300, frames = {} }
local function debug_frame(opts, camera, result, name)
  local d = PORTAL_DEBUG
  if not (d.enabled or (opts and opts.debug == true)) then return end
  d.limit = math.max(1, math.floor(tonumber(opts and opts.debug_limit) or d.limit or 300))
  d.frames = d.frames or {}
  local x = result and result.predicted_position ~= nil and result or nil
  local pos = camera and camera.position
  local actual = pos and { x = pos.x, y = pos.y, z = pos.z } or nil
  local predicted = x and x.predicted_position
  d.frames[#d.frames + 1] = { name = name, camera = actual,
    predicted = predicted and { x = predicted.x, y = predicted.y, z = predicted.z },
    prediction_frames = x and x.prediction_frames,
    plane_distance = result and result.plane_distance, crossed = result and result.crossed_plane,
    candidate = result and result.cross_candidate, fired = result and result.cross_fired,
    suppressed = result and result.cross_suppressed, status = result and result.status,
    code = result and result.code }
  while #d.frames > d.limit do table.remove(d.frames, 1) end
end
function portal.debug_clear()
  PORTAL_DEBUG.frames = {}
end
function portal.debug_enable(limit)
  PORTAL_DEBUG.enabled = true
  if limit then PORTAL_DEBUG.limit = math.max(1, math.floor(tonumber(limit) or 300)) end
  return PORTAL_DEBUG
end
function portal.debug_disable()
  PORTAL_DEBUG.enabled = false
end

-- What the geometry and the state say for this frame, WITHOUT advancing anything: arbitration
-- must know which portal the player is passing through before it decides who owns the picture
-- (J-3), so this half is read-only. Returns side, candidate, state_suppressed.
local function crossing_read(opts, x, st)
  local side = 0
  if not x.on_plane then side = (x.distance > 0) and 1 or -1 end
  -- the last DEFINITE side, not this frame's raw sign: a camera that stalls inside the
  -- dead zone and then pushes through never shows opposite signs in one frame pair
  local side_changed = st.last_sign ~= 0 and side ~= 0 and side ~= st.last_sign
  local crossed = x.crossed or side_changed
  x.cross_candidate = crossed
  -- The mode picks which geometry counts. cross_test's own `verdict` is not used here:
  -- it contains the frame-pair sign test, while the loop replaces that with the state's
  -- definite-side test, so the parts are combined again here.
  local covered = x.coverage and x.coverage.covers_viewport
  local candidate = crossed
  if x.cross_mode == "aperture" then
    candidate = candidate and x.inside
  elseif x.cross_mode == "aperture+cover" then
    candidate = candidate and x.inside and covered
  end
  -- I-3: the REVERSE band, computed for every frame and returned as the fourth value (accept_cross
  -- stores it). A crossing that comes back FROM the side the last accepted crossing left the camera
  -- on (st.band_side) is refused until that side has been reached at least opts.cross_band deep.
  -- The measure is the DEEPEST |distance| seen on that side, not this frame's: a camera that walked
  -- 100 cm into the view and then creeps back to the plane has earned the crossing, while one the
  -- teleport parked 30 cm past the plane and that then shuffles back has not - that shuffle is the
  -- jitter. The band is a distance in cm, not an epsilon, because for a portal that follows the
  -- player the camera lands at a FIXED distance from the plane (PLAN_CROSSING.md section I-3); 0,
  -- the default, leaves the rule off. Reported as cross_suppressed = "cross_band".
  local band = opts.cross_band or 0
  local from = 0
  if x.prev_distance and math.abs(x.prev_distance) > (x.eps or 0) then
    from = (x.prev_distance > 0) and 1 or -1
  elseif side ~= 0 then
    from = side
  end
  local reach = st.band_reach or 0
  if st.band_side ~= 0 then
    if side == st.band_side then
      reach = math.max(reach, math.abs(x.distance))
    elseif from == st.band_side then
      -- this frame is already across: the reach of the side it came from stands as it was
      reach = math.max(reach, math.abs(x.prev_distance or 0))
    end
  end
  local suppressed
  if opts.portal_moved then
    suppressed = "portal_moved"
  elseif opts.reanchor then
    suppressed = "reanchor"
  elseif st.cooldown > 0 then
    suppressed = "cooldown"
  else
    local limit = opts.max_step
    if limit == nil then limit = 4 * (x.portal_size or 0) end
    if limit and limit ~= false and x.step and x.step > limit then
      suppressed = "step_span"
    elseif candidate and band > 0 and st.band_side ~= 0 and from == st.band_side and reach < band then
      suppressed = "cross_band"
    end
  end
  return side, candidate, suppressed, reach
end

-- Advances the state and applies the ownership block, once the winner is known: the reverse
-- band above, the cooldown, the storm bound and the re-anchor for the next frame. Returns
-- fired, suppressed, storm, candidate. The state still advances for a blocked portal, because
-- which side the camera is on and where it was last frame are facts, not decisions; only the
-- firing is refused, and a blocked portal is not counted in the storm window (J-3).
local function accept_cross(opts, x, st, blocked, camera)
  st.frames = st.frames + 1
  local side, candidate, suppressed, reach = crossing_read(opts, x, st)
  -- the reach of the armed side accumulates every frame: it is a measurement, not a decision,
  -- so a blocked portal still keeps it
  st.band_reach = reach
  local storm = false
  local fired = (candidate and not suppressed and not blocked) and true or false
  if fired then
    local kept, window = {}, (opts.cross_window or 90)
    for i = 1, #(st.cross_frames or {}) do
      if st.frames - st.cross_frames[i] < window then kept[#kept + 1] = st.cross_frames[i] end
    end
    if #kept >= (opts.cross_limit or 5) then
      storm, suppressed = true, "storm"
      fired = false
    else
      st.cooldown = (opts.cross_cooldown or 1)
      kept[#kept + 1] = st.frames
    end
    st.cross_frames = kept
  end
  -- I-3: an ACCEPTED crossing arms the band for the side it left the camera on, and the reach
  -- restarts at this frame's depth. Only a fire arms it: the band models the teleport at the
  -- boundary, so a crossing that was refused must not leave the band remembering it happened.
  if fired then
    st.band_side, st.band_reach = side, math.abs(x.distance or 0)
  end
  -- re-anchor for the next frame
  st.prev_camera = { x = camera.position.x, y = camera.position.y, z = camera.position.z }
  if side ~= 0 then st.last_sign = side end
  -- the cooldown counts frames AFTER the fire, so it is consumed only on a frame that
  -- did not fire: cross_cooldown = 1 holds the next frame, 0 holds none.
  if not fired and st.cooldown > 0 then st.cooldown = st.cooldown - 1 end
  return fired, suppressed or blocked, storm, candidate, reach
end

-- One frame of the portal, unprotected (see portal.update for the options).
-- The fullscreen latch is render stabilization only. It never triggers teleport callbacks.
local function fullscreen_edges(rec)
  local opts, st, res = rec.opts, rec.st, rec.result
  local ratio = res.cover_ratio
  if ratio == nil then ratio = res.fills_screen == true and 1 or 0 end
  local enter, leave = false, false
  if st.force_apply then
    -- portal.uncommit asked for the real shape once: the latch re-opens from here
    st.force_apply, st.fullscreen_committed = false, false
  elseif not st.fullscreen_committed and ratio >= (opts.cover_enter or 0.999) then
    st.fullscreen_committed, enter = true, true
  elseif st.fullscreen_committed and ratio <= (opts.cover_exit or 0.995) then
    st.fullscreen_committed, leave = false, true
  end
  res.cover_ratio = ratio
  res.fullscreen_enter, res.fullscreen_exit = enter, leave
  res.fullscreen_committed = st.fullscreen_committed
end

-- Half 1, the read: the points, the shape and what this frame says, WITHOUT firing anything
-- the caller could act on. Ownership has to be decided before anything is drawn, so
-- measure_portal has no callbacks and no game writes.
local function measure_portal(opts, camera, viewport)
  opts = opts or {}
  local key = portal.cross_key(opts)
  local rec = { opts = opts, camera = camera, viewport = viewport, key = key,
                name = opts.name or key }
  local names = discover_points(opts)
  if #names < 3 then
    rec.result = fail("input", { code = "invalid_points",
      message = "at least 3 point objects are required, found " .. #names ..
        " (" .. (opts.point_prefix or "point_") .. "001 ...)" })
    return rec
  end
  local points, pe = portal.read_points(names, opts)
  if not points then
    rec.result = fail("input", pe)
    return rec
  end
  local st = portal.cross_state[key]
  if not st then
    st = { frames = 0, last_sign = 0, cooldown = 0, cross_frames = {}, band_side = 0, band_reach = 0,
           fullscreen_committed = false, force_apply = false, arbitration_hidden = false }
    portal.cross_state[key] = st
  end
  rec.st, rec.points, rec.names = st, points, names
  -- copy: the caller's options table is reused between runs, so values derived
  -- from the current resolution must not be stored in it
  rec.options = {}
  for k, v in pairs(opts.options or {}) do rec.options[k] = v end
  rec.options.model = portal.ui_model(rec.options.model, viewport)
  rec.projection_opts = opts.projection or
    { type = "perspective", fov_deg = 90, near = projection.DEFAULT_NEAR }
  -- The crossing runs BEFORE main.solve on purpose: the crossing frame is usually the
  -- edge-on sliver, where the solve refuses to build a chain (PLAN_CROSSING.md section B).
  rec.cross = cross_geometry(opts, points, camera, st, viewport, rec.projection_opts)
  rec.candidate, rec.crossing, rec.covers_screen, rec.depth = false, false, false, nil
  if rec.cross then
    local side, candidate, state_suppressed = crossing_read(opts, rec.cross, st)
    rec.candidate, rec.crossing = candidate == true, candidate and not state_suppressed
  end
  rec.result = main.solve({ points = points, camera = camera, projection = rec.projection_opts,
                            viewport = viewport, options = rec.options })
  rec.result.point_names = names
  rec.pool = portal.pool_for_points(#names)
  if rec.result.status == "ok" then
    -- apply_chain usually reports pool_size; a COMMITTED frame never runs it, so the
    -- loop says it instead and the caller still knows the size of its chain
    rec.result.pool_size = rec.pool
    if rec.cross then
      -- J-1: a portal can own the picture only when the CURRENT camera measures full coverage,
      -- the plane is strictly in front (not on it) and nothing of it is behind the eye. A portal
      -- the player has already passed can never win, and that is what keeps the loop from
      -- answering for a portal behind the camera.
      local diag = rec.result.diagnostics
      rec.covers_screen = (rec.result.cover_ratio or 0) >= (opts.cover_enter or 0.999) and
        not rec.cross.on_plane and diag and diag.behind_camera == 0
      rec.depth = math.abs(rec.cross.distance)
    end
  end
  return rec
end

-- Half 2, the decision and the write, run once the winner is known. `active` means this portal
-- owns the picture, or that nobody does so it may draw its own shape; `ambiguous` refuses the
-- teleport for every candidate this frame (J-1) and a loser does not fire (J-3).
local function finish_portal(rec, active, ambiguous, winner_name)
  local opts, st, result = rec.opts, rec.st, rec.result
  if not st then return result end
  local contested = rec.covers_screen == true
  local blocked = nil

  if rec.cross_ambiguous then
    blocked = "ambiguous_portal"
  elseif rec.crossing and rec.cross_owner == false then
    blocked = "other_portal"
  elseif contested and ambiguous then
    blocked = "ambiguous_portal"
  elseif not active then
    blocked = "other_portal"
  end

  local allow_cb = active and not rec.cross_ambiguous
    and not (contested and ambiguous)
    and (not rec.crossing or rec.cross_owner ~= false)
  local fired, suppressed, storm, reach = false, nil, false, 0
  if rec.cross then
    local cand
    fired, suppressed, storm, cand, reach = accept_cross(opts, rec.cross, st, blocked, rec.camera)
  end
  -- every failure this frame can produce carries the crossing fields with it
  local function fields(f)
    if rec.cross then
      f.plane_distance, f.camera_on_plane, f.crossed_plane =
        rec.cross.distance, rec.cross.on_plane, rec.cross.crossed
      f.plane_step, f.cross_candidate, f.cross_fired, f.cross_mode =
        rec.cross.step, rec.cross.cross_candidate == true, fired, rec.cross.cross_mode
      f.predicted_position = rec.cross.predicted_position
      f.prediction_frames = rec.cross.prediction_frames
      f.camera_position = rec.cross.camera_position
      -- I-1: the direction of the pass is REPORTED, never filtered: the caller maps forward to
      -- side B and backward to side A, and teleports back with the negated offset it stored
      -- (PLAN_CROSSING.md section I-2). The plane geometry stays symmetric.
      f.cross_front_to_back = rec.cross.front_to_back
      if suppressed then f.cross_suppressed = suppressed end
      if suppressed == "cross_band" then f.cross_reach = reach end
      if suppressed == "ambiguous_portal" then f.ambiguous_portal = true end
      if storm then f.cross_storm = true end
    end
    -- section J: whose picture this is and whose decision it was
    f.covers_screen, f.owns_screen, f.depth = contested, active, rec.depth
    if contested and ambiguous then f.ambiguous_portal = true end
    if blocked and winner_name then f.suppressed_by = winner_name end
  end
  fields(result)
  -- J-5 snapshot, taken BEFORE the callbacks: the frame applies the vector it WAS CALLED WITH.
  -- A caller that negates its own offset table inside on_cross - the round trip, one vector
  -- flipped per pass, which is how a stored vector is usually kept - must not change what THIS
  -- frame moves; it flips the next frame. A portal_offset that is not three finite numbers is
  -- reported on every frame from now on: that is a configuration error, and saying so is
  -- cheaper than letting a portal sit still while the player keeps teleporting.
  local offset, offset_err
  if opts.portal_offset ~= nil then
    offset = vector.to3(opts.portal_offset)
    if not offset then
      offset_err = { code = "invalid_offset", message = "portal_offset must be three finite numbers" }
      result.portal_move_error, result.portal_move_message = offset_err.code, offset_err.message
    end
  end
  if allow_cb then
    -- on_plane_cross keeps its old meaning: the RAW plane test, no aperture test, no state.
    -- on_cross is the ACCEPTED crossing: filtered by cross_mode, by the state and by ownership.
    if rec.cross and rec.cross.crossed and opts.on_plane_cross then opts.on_plane_cross(rec.cross) end
    if fired and opts.on_cross then opts.on_cross(rec.cross) end
  end
  -- J-5: the portal moves. Only a crossing that was ACCEPTED travels, so a portal that lost the
  -- frame (J-3) never moves and neither does a candidate whose teleport was refused by a near
  -- tie (J-1). It runs after the callbacks, so the caller has teleported the player before the
  -- props jump, and before anything else this frame returns. The state re-anchors because the
  -- SEAM moved the plane itself: no next frame may measure an old camera against a new plane
  -- (PLAN_CROSSING.md section G-1 - here that rule is the seam's business, not the caller's).
  local move
  if fired and offset and opts.move_portal ~= false then
    local mv, me = portal.move_points(rec.names, offset, opts)
    if mv then
      move = mv
      st.prev_camera, st.last_sign = nil, 0
      st.band_side, st.band_reach = 0, 0
      result.portal_move, result.portal_reanchored = mv, true
    else
      result.portal_move_error = me.code
      result.portal_move_message = me.message
    end
  end
  if result.status ~= "ok" then
    if not active then
      -- nothing to draw for a portal that does not own the picture, and nothing to write:
      -- one visibility call is cheaper than identity for every box of its pool
      result.hidden = portal.set_chain_visible(opts.prefix or "PRJ_", false, opts)
      st.arbitration_hidden = true
      return result
    end
    -- all points behind the view: hide the chain instead of leaving a stale picture,
    -- unless the fullscreen latch is CLOSED: an identity chain has no stale picture, it
    -- IS the illusion, and a frame the solver cannot draw must not end it
    -- (PLAN_CROSSING.md section H-2).
    if result.code == "not_visible" and result.behind_camera == #rec.points then
      result.behind = true
      if not opts.keep_visible_behind and not st.fullscreen_committed then
        result.hidden = portal.set_chain_visible(opts.prefix or "PRJ_", false, opts)
      end
      if opts.on_behind then opts.on_behind(result) end
    end
    if st.fullscreen_committed and opts.commit_fullscreen ~= false then
      local cc, info = portal.commit_chain(opts.prefix or "PRJ_", opts, rec.pool)
      if cc then result.committed_boxes = info.boxes else result.commit_error = info.code end
    end
    -- The latch state is reported even here: this frame measured no coverage, but the
    -- illusion it is running (or not) is still the answer the caller needs.
    result.fullscreen_committed = st.fullscreen_committed
    result.fullscreen_enter, result.fullscreen_exit = false, false
    -- No fullscreen edge here: an error frame carries no MEASURED coverage (the crossing
    -- frame is usually one of them), so the latch stays as it was.
    return result
  end
  -- The latch runs BEFORE the write on purpose: the ENTER edge is the frame that commits
  -- the chain, and the EXIT edge is the frame that writes the real shape back.
  fullscreen_edges(rec)
  if not active then
    -- J-2: the loser must be told to stop drawing. One visibility call per loser is cheaper
    -- than writing IDENTITY_PARAMS into every box of its pool, and both are reversible: the pool
    -- is still there, so a loser that wins the next frame costs no spawns. Its edge was still
    -- computed above, so the latch itself does not get stuck while it is not drawing.
    result.hidden = portal.set_chain_visible(opts.prefix or "PRJ_", false, opts)
    st.arbitration_hidden = true
    return result
  end
  if st.arbitration_hidden then
    -- it drew for another portal last frame: show it again before anything else
    result.shown = portal.set_chain_visible(opts.prefix or "PRJ_", true, opts)
    st.arbitration_hidden = false
  end
  if st.fullscreen_committed and opts.commit_fullscreen ~= false then
    -- H-2: while COMMITTED every pool box holds IDENTITY_PARAMS, so the intersection of
    -- the chain is exactly the viewport rect and the image fills it. The shape this frame
    -- solved is deliberately NOT written - that is what removes the sliver of the real
    -- world at both edges of the illusion (and costs writes, not spawns).
    local cc, info = portal.commit_chain(opts.prefix or "PRJ_", opts, rec.pool)
    if not cc then
      local f = fail("commit", info)
      f.point_names = rec.names
      fields(f)
      if move then f.portal_move = move end
      if offset_err then f.portal_move_error, f.portal_move_message = offset_err.code, offset_err.message end
      return f
    end
    result.committed_boxes = info.boxes
  else
    local ok, ae = portal.apply(result, opts)
    if not ok then
      local f = fail("apply", ae)
      f.point_names = rec.names
      fields(f)
      if move then f.portal_move = move end
      if offset_err then f.portal_move_error, f.portal_move_message = offset_err.code, offset_err.message end
      return f
    end
  end
  return result
end

-- Half 3, ownership. Only portals that cover the screen from THIS camera can conflict: a portal
-- that covers nothing draws its own shape, which is what a window is, and the drawing order then
-- decides nothing that matters. Among candidates the nearest one wins, and ownership is STICKY
-- until another portal is closer by more than arbitrate_band (J-4), so two portals at nearly the
-- same depth cannot alternate frame by frame. When the gap is inside the band the picture is
-- still decided - the recorded owner draws - but the teleport is refused for every candidate,
-- because nobody can know which aperture the player would pass through (J-1).
-- A portal the player is passing through owns the picture for that frame whatever its coverage
-- measures: at the crossing frame the camera is already past its plane, so coverage cannot see
-- it, and that is exactly the frame where the wrong image would be shown.
local function arbitrate(recs, group, band)
  local own = portal.ownership[group]
  if not own then
    own = {}
    portal.ownership[group] = own
  end

  local cand, crossings = {}, {}
  for i = 1, #recs do
    local rec = recs[i]
    if rec.crossing then
      crossings[#crossings + 1] = rec
    end
    if rec.covers_screen then
      cand[#cand + 1] = rec
    end
  end

  -- Crossing ownership is based on the first eligible intersection along the
  -- tested segment, not the order of the portal list. `t` is supplied by
  -- main.cross_test; `step` is the length of that same tested segment.
  local crossing_owner, crossing_ambiguous = nil, false
  if #crossings > 0 then
    local function hit_distance(rec)
      local x = rec.cross
      if x and vector.is_finite(x.t) and vector.is_finite(x.step) then
        return x.t * x.step
      end
      -- A side-change candidate can lack a raw segment hit. Keep it deterministic,
      -- but do not treat its current plane distance as a segment intersection.
      return math.huge
    end

    table.sort(crossings, function(a, b)
      local da, db = hit_distance(a), hit_distance(b)
      if da == db then return a.key < b.key end
      return da < db
    end)

    crossing_owner = crossings[1]
    local first_distance = hit_distance(crossing_owner)

    if #crossings > 1 and first_distance < math.huge then
      local second_distance = hit_distance(crossings[2])
      crossing_ambiguous = second_distance < math.huge
        and (second_distance - first_distance) <= band
    end

    for i = 1, #recs do
      recs[i].cross_owner = recs[i] == crossing_owner
      recs[i].cross_ambiguous = crossing_ambiguous and recs[i].crossing or false
    end
  else
    for i = 1, #recs do
      recs[i].cross_owner = false
      recs[i].cross_ambiguous = false
    end
  end

  -- A portal being crossed owns the crossing frame even if it no longer measures
  -- full coverage. If crossing candidates are near-tied, refuse that override.
  if crossing_owner and not crossing_ambiguous then
    return crossing_owner, false, #cand
  end

  if #cand == 0 then return nil, false, 0 end

  local nearest, second = cand[1], nil
  for i = 2, #cand do
    if cand[i].depth < nearest.depth then
      second, nearest = nearest, cand[i]
    elseif second == nil or cand[i].depth < second.depth then
      second = cand[i]
    end
  end

  local winner = nearest
  if own.winner then
    for i = 1, #cand do
      if cand[i].key == own.winner and cand[i].depth - nearest.depth <= band then
        winner = cand[i]
        break
      end
    end
  end
  own.winner = winner.key

  local screen_ambiguous = second ~= nil and second.depth - nearest.depth < band
  return winner, screen_ambiguous or crossing_ambiguous, #cand
end

-- The single-portal case of the same three halves: nothing can be contested, so the portal owns
-- the picture and may fire.
local function update_unprotected(opts)
  opts = opts or {}
  local profile = opts.profile == true and type(os.clock) == "function"
  local started = profile and os.clock() or nil
  local camera_started = started
  local camera = opts.camera or portal.read_camera()
  local camera_seconds = profile and (os.clock() - camera_started) or nil
  local viewport_started = profile and os.clock() or nil
  local viewport = opts.viewport or portal.read_viewport()
  local viewport_seconds = profile and (os.clock() - viewport_started) or nil
  local measure_started = profile and os.clock() or nil
  local rec = measure_portal(opts, camera, viewport)
  local measure_seconds = profile and (os.clock() - measure_started) or nil
  local finish_started = profile and os.clock() or nil
  local result = finish_portal(rec, true, false, nil)
  local finish_seconds = profile and (os.clock() - finish_started) or nil
  local update_seconds = profile and (os.clock() - started) or nil
  if profile then
    result.profile = {
      camera_s = camera_seconds,
      viewport_s = viewport_seconds,
      measure_s = measure_seconds,
      finish_s = finish_seconds,
      update_s = update_seconds,
      overhead_s = math.max(0, update_seconds - camera_seconds - viewport_seconds - measure_seconds - finish_seconds),
    }
  end
  return result
end

-- One frame for several portals (PLAN_CROSSING.md section J): measure every candidate first,
-- decide who owns the picture, then write. The camera and the viewport are read ONCE, and every
-- option not given per portal is inherited from the outer table, so one frame costs one camera
-- read and one viewport read for the whole group.
local function run_all(input)
  input = input or {}
  local portals = input.portals or {}
  local group, band = input.group or "default", input.arbitrate_band or 20
  local shared = {}
  for k, v in pairs(input) do
    if k ~= "portals" and k ~= "group" and k ~= "band" and k ~= "arbitrate_band" and
       k ~= "arbitrate" then shared[k] = v end
  end
  local camera = input.camera or portal.read_camera()
  local viewport = input.viewport or portal.read_viewport()
  local recs = {}
  for i = 1, #portals do
    local o = {}
    for k, v in pairs(shared) do o[k] = v end
    for k, v in pairs(portals[i] or {}) do o[k] = v end
    -- the group read is the default; a portal that gives its own camera or viewport keeps it
    local ok, rec = pcall(measure_portal, o, o.camera or camera, o.viewport or viewport)
    if not ok then
      rec = { opts = o, camera = camera, viewport = viewport, name = portal.cross_key(o),
              result = fail("engine", { code = "engine_error", message = tostring(rec) }) }
    end
    recs[i] = rec
  end
  local winner, ambiguous, candidates = nil, false, 0
  if input.arbitrate ~= false and #recs > 1 then
    winner, ambiguous, candidates = arbitrate(recs, group, band)
  end
  if input.arbitrate == false or #recs <= 1 then
    -- Preserve single-portal behavior. With arbitration disabled, retain the
    -- legacy behavior that allows each portal to act independently.
    for i = 1, #recs do
      recs[i].cross_owner = true
      recs[i].cross_ambiguous = false
    end
  end
  local out = { status = "ok", group = group, band = band, portals = {}, candidates = candidates,
                ambiguous = ambiguous, hidden_by = {}, camera_position = camera and camera.position,
                viewport = viewport }
  for i = 1, #recs do
    -- A portal that covers nothing is not a candidate: it draws its own shape, which is what a
    -- window is, so only a candidate that lost the picture can be blocked.
    local active = (not recs[i].covers_screen) or (winner == nil) or (recs[i] == winner)
    local ok, res = pcall(finish_portal, recs[i], active, ambiguous, winner and winner.name)
    if not ok then res = fail("engine", { code = "engine_error", message = tostring(res) }) end
    out.portals[i] = res
    if not active then out.hidden_by[#out.hidden_by + 1] = recs[i].name end
    -- J-5: which portal's props actually moved this frame. More than one name is possible
    -- (a portal that covers nothing is active too), so this is a list, never a single name.
    if res.portal_move then
      out.moved = out.moved or {}
      out.moved[#out.moved + 1] = recs[i].name
    end
  end
  out.winner, out.winner_key, out.depth = winner and winner.name, winner and winner.key,
    winner and winner.depth
  return out
end

-- The single in-game entry point: read the scene, solve, write the pool.
-- opts = {
--   layer        = "Portal UI Layer",  UI layer of THIS portal; found or spawned (UILayer)
--   prefix       = "PRJ_",            box / render target names, searched only below the layer
--   point_names  = {...}              or automatic point_001, point_002, ... (N >= 3)
--   point_prefix = "point_",           for the automatic search
--   points_parent = "My Portal",      optional: search the points only below this object
--   projection   = { type = "perspective", fov_deg = 90, near = 0.01 },
--   options      = {...}, color, image_options, verify,
--   keep_visible_behind = false,       true: do not hide the portal when all points are
--                                      behind the view (it keeps its last written shape)
--   cross_frames = 1,                   predict this many frames along camera motion for crossing
--                                      tests; 0 disables prediction. Camera is always the reference
--   debug = false, debug_limit = 300,   opt into bounded diagnostic history for this portal
--   prev_camera = {x,y,z},             camera position of an earlier frame, OVERRIDES the
--                                      position portal remembers (that is how a caller
--                                      re-anchors after a teleport); without it the stored
--                                      one is used, so the loop is stateful now
--   portal_moved = true,               the frame where YOU moved the point props: the
--                                      crossing is suppressed and the state re-anchors from
--                                      this camera (measuring an old camera against a plane
--                                      that moved is meaningless - PLAN_CROSSING.md section G)
--   portal_offset = {x,y,z},           cm. The portal TRAVELS: when a crossing is ACCEPTED, this
--                                      world vector is added to the position of EVERY point prop,
--                                      so the aperture keeps its shape, size and normal and only
--                                      its place changes (PLAN_CROSSING.md section J-5, the
--                                      destination: move the portal, do not spawn one). It moves
--                                      only for the portal whose crossing fired, AFTER the callbacks
--                                      (the caller has teleported the player by then), and the
--                                      crossing state re-anchors on the spot: the seam moved the
--                                      plane, so no next frame may measure an old camera against
--                                      it. Reported as result.portal_move = {points, offset,
--                                      verified, max_error}; with it the caller must NOT pass
--                                      portal_moved = true on the next frame (that costs a
--                                      second dead frame).
--   move_portal = true,                the toggle for portal_offset: false keeps the portal where
--                                      it is - the one-end portal. The vector stays configured, so
--                                      flipping the switch does not mean recomputing it.
--   max_step     = cm,                 a step above this is a teleport: no crossing for a
--                                      segment that spans one (PLAN_CROSSING.md section J). Default
--                                      4 * portal_size; false turns the rule off, the result
--                                      still reports plane_step
--   cross_mode   = "aperture+cover",   which geometry counts: "plane" is the sign change
--                                      alone, "aperture" adds the hit point inside the
--                                      polygon, the default adds the coverage test (see
--                                      main.cross_test); "aperture+cover" is the DEFAULT and
--                                      is STRICTER than before this option existed
--   cover_back   = 0.25,               fraction of the portal size the coverage sample sits
--                                      before the crossing point (main.COVER_BACK)
--   cross_cooldown = 1,                frames after a fired crossing in which none may fire
--   cross_band = 0,                    cm; after a crossing has fired, a crossing BACK over the
--                                      same plane is refused until the camera is this far past it
--                                      (PLAN_CROSSING.md section I-3). It is a distance, not an
--                                      epsilon: a portal that follows the player leaves the camera
--                                      at a FIXED distance from the plane, and only you know that
--                                      number. 0 (the default) leaves the rule off; with the rule
--                                      off a boundary jitter fires every other frame and ends as
--                                      cross_storm instead. Reported as cross_suppressed =
--                                      "cross_band". Note the size of the number: a band BIGGER
--                                      than the depth a teleport leaves the player at makes that
--                                      portal ONE-WAY, because the crossing back can never fire
--                                      until the player has first walked that deep away from the
--                                      plane. cross_reach is reported so you can see the depth
--   cross_window = 90, cross_limit = 5,
--                                      the storm bound: more accepted crossings than cross_limit
--                                      inside cross_window frames stops the firing and sets
--                                      result.cross_storm
--   on_plane_cross = function(info),   the RAW plane test (unchanged meaning): fires on a
--                                      sign change between the two camera positions, before
--                                      projection, so it also works in a degenerate sliver
--                                      frame. info is the main.cross_test table.
--   on_cross = function(cross),        the ACCEPTED crossing: on_plane_cross's geometry,
--                                      filtered by cross_mode, by the state (the last definite
--                                      side, cooldown, storm bound) and by max_step /
--                                      portal_moved. cross carries hit, t, hit_margin, inside,
--                                      coverage, front_to_back, verdict. The teleport itself,
--                                      and which side the player is on, stay the caller's:
--                                      portal.reset_plane(prefix) is what it needs for that.
--   on_behind = function(result),      called on every run in which all points are behind
--                                      the view (also when keep_visible_behind is true)
--   on_fullscreen = function(result),  legacy option ignored; latch is rendering-only
--                                      (before it fired on every covering frame, which let
--                                      one pass teleport repeatedly - PLAN_CROSSING.md section H-3)
--   on_fullscreen_exit = function(result),
--                                      ONCE when it stops covering the screen: the end of the
--                                      illusion, the place to restore the real shape
--   cover_enter  = 0.999,              the latch ENTERS when the projected aperture covers
--                                      this fraction of the viewport AREA (result.cover_ratio)
--   cover_exit   = 0.995,              and EXITS below this: TWO thresholds, so a measurement
--                                      that jitters between them cannot flap the illusion on
--                                      and off. main.solve's fills_screen boolean is not used
--                                      for this, its tolerance is 1e-6, one hair, which is
--                                      exactly what flaps (PLAN_CROSSING.md section H-1).
--                                      cover_exit must stay below cover_enter.
--   commit_fullscreen = true,          while the latch is CLOSED every pool box is written
--                                      with IDENTITY_PARAMS (portal.commit_chain), so the
--                                      chain's intersection is exactly the viewport rect, the
--                                      image fills it, and no sliver of the real world is
--                                      possible at either edge: the chain is BINARY, full
--                                      cover or the actual shape. The shape the frame solved
--                                      is NOT written; the cost is writes, not spawns
--                                      (PLAN_CROSSING.md section H-2). false keeps the solved
--                                      shape on the boxes and the latch only decides the
--                                      callbacks and the fields.
--   name = "Portal A",                 the name arbitration reports for this portal; the state
--                                      key (layer .. "|" .. prefix) is used when it is not given
--   reanchor = true,                   the frame right after the PLAYER teleported (J-0): the
--                                      stored position would measure a segment that spans the
--                                      jump, so it is dropped and the state re-anchors from this
--                                      frame. portal.update_all applies it to EVERY portal of the
--                                      group, which is the point: after a teleport no portal may
--                                      answer from a memory of where the camera was before it.
--   camera, viewport                   an override for the read; portal.update_all reads them
--                                      ONCE for the whole group and a portal that gives its own
--                                      keeps it.
-- }
-- Returns the main.solve result with added point_names and pool_size, plus the crossing
-- fields (plane_distance, camera_on_plane, crossed_plane = the raw sign change, plane_step,
-- cross_candidate (the geometry said yes before the state filtered it), cross_fired,
-- cross_mode, cross_suppressed = why a candidate was filtered out, cross_storm) and the
-- fullscreen fields (cover_ratio, fullscreen_enter / fullscreen_exit edges, fullscreen_committed,
-- committed_boxes = the boxes held at identity this frame, commit_error); hidden/behind when the
-- chain was hidden; the ownership fields (covers_screen = this portal covers the screen from the
-- CURRENT camera and is strictly in front, owns_screen = it may draw and fire, depth = |distance|
-- in cm, ambiguous_portal, suppressed_by = whose decision it was); on error the failing result
-- with point_names kept. A game-function error is returned as code "engine_error" with the
-- original message, so a broken prop never stops the caller's frame.
function portal.update(opts)
  -- Keep the actual input for diagnostics, including the camera read from the game.
  local used_camera = opts and opts.camera
  local ok, r = pcall(function()
    if used_camera == nil then used_camera = portal.read_camera() end
    local effective = {}
    for k, v in pairs(opts or {}) do effective[k] = v end
    effective.camera = used_camera
    return update_unprotected(effective)
  end)

  if ok then
    debug_frame(opts, used_camera, r, opts and opts.name)
    return r
  end

  local result = fail("engine", { code = "engine_error", message = tostring(r) })
  debug_frame(opts, used_camera, result, opts and opts.name)
  return result
end
-- One frame for several portals. A single-portal loop cannot answer "which portal's picture am
-- I looking at", because that question needs all of them measured first (PLAN_CROSSING.md
-- section J). input = {
--   portals = { { layer, prefix, name, point_names, options, on_cross, ... }, ... },
--                                      every portal, in the order the results come back
--   -- anything else in input is inherited by every portal that does not give its own value:
--   -- projection, options, cover_enter / cover_exit, the callbacks, camera, viewport
--   group = "default",                 the ownership record, so two independent groups cannot
--                                      answer for each other
--   arbitrate_band = 20,               cm. Two candidates closer than this cannot be told apart
--                                      from here: the recorded owner keeps drawing, so the picture
--                                      does not flicker (J-4), and the teleport is refused for
--                                      every candidate (J-1)
--   arbitrate = true,                  false keeps the old behaviour: nothing is hidden and every
--                                      portal fires, so the engine's drawing order decides. It
--                                      defaults to true only when more than one portal is given,
--                                      so a single portal costs nothing extra.
-- }
-- Returns { status = "ok", portals = { the per-portal results, in the order given }, winner,
-- winner_key, depth, candidates, ambiguous, hidden_by = the names hidden this frame, group, band,
-- camera_position, viewport }. Only the winner's callbacks fire; every other candidate reports
-- suppressed_by = the winner's name and is hidden in the same frame (J-2, J-3). A portal that
-- covers nothing is not a candidate: it draws its own shape, which is what a window is, so it is
-- not hidden and its callbacks run as usual. The camera and the viewport are read once for the
-- whole group; the cost of the pass is one extra projection per extra portal, not one extra
-- spawn, and a loser is not written at all.
function portal.update_all(input)
  local ok, r = pcall(run_all, input)
  if ok then return r end
  return fail("engine", { code = "engine_error", message = tostring(r) })
end

return portal

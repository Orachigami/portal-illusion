-- frame_solver.lua : parallelograms -> nested UI frame parameters.
--
-- WIDGET MODEL (Slate / UMG render transform; see README "Transform order")
--
--   Every frame is a box whose layout rect inside its parent's local space is
--   base = {x, y, w, h} (default: fills the parent, {0, 0, W, H}). A point c in
--   the frame's own local space ([0,w] x [0,h]) maps into the parent's local
--   space by
--
--       G(c) = base.xy + p + T + M * (c - p)          p = pivot * (w, h)
--       M    = R(Rotation) * Sh(XShear, YShear) * S(XScale, YScale)
--
--   S  = [[sx, 0], [0, sy]]
--   Sh = [[1, tan(XShear)], [tan(YShear), 1]]     (angles in degrees)
--   R  = [[cos, -sin], [sin, cos]]                (degrees, clockwise on screen)
--   T  = (XPositionOffset, YPositionOffset)       (parent local units)
--
--   This is FWidgetTransform: Scale, then Shear, then Rotation, then
--   Translation, about the render-transform pivot.
--
--   Absolute (screen) transform of frame k:  A_k = root o G_1 o G_2 o ... o G_k
--   The frame shows only A_k([0,w] x [0,h]); the visible area of the deepest
--   content is the intersection of all frames.
--
-- SOLVER
--   target A_k maps the base rect onto parallelogram k. The local transform is
--   G_k = A_(k-1)^-1 o A_k  (relative, never the absolute one), decomposed into
--   the 7 options. A_(k-1) is the chain RECOMPOSED from the decoded options, so
--   rounding does not accumulate down the chain.

local vector = require("vector")
local matrix = require("matrix")

local abs, sqrt, tan, atan, deg, rad, cos, sin = math.abs, math.sqrt, math.tan, math.atan, math.deg, math.rad, math.cos, math.sin
local is_finite = vector.is_finite

local frame_solver = {}

frame_solver.PARAM_NAMES = {
  "XScale", "YScale", "XShear", "YShear", "RotationOffset", "XPositionOffset", "YPositionOffset",
}

local function err(code, message) return nil, { code = code, message = message } end

-- model defaults ----------------------------------------------------------

function frame_solver.make_model(opts)
  opts = opts or {}
  local W = opts.width or 1920
  local H = opts.height or 1080
  local m = {
    width = W,
    height = H,
    base = opts.base or { x = 0, y = 0, w = W, h = H },
    image_base = opts.image_base,
    image_rect = opts.image_rect,       -- screen rect {x,y,w,h} for the restored image; nil = viewport
    pivot = opts.pivot or { x = 0.5, y = 0.5 },
    root = opts.root or matrix.affine_identity(),
    -- "auto"     : rotation + scale if no shear is needed; else rotation 0 + shears
    --              while |shear| <= auto_shear_deg; else "optimal"
    -- "shear"    : rotation always 0 (fails for some matrices)
    -- "rotation" : rotation + XShear, YShear always 0 (QR decomposition)
    -- "optimal"  : rotation chosen to minimise the largest shear angle
    mode = opts.mode or "auto",
    auto_shear_deg = opts.auto_shear_deg or 60,
    max_shear_deg = opts.max_shear_deg or 89,
    scale_min = opts.scale_min or 1e-4,
    scale_max = opts.scale_max or 1e4,
    max_corner_error = opts.max_corner_error or 1e-4,  -- px
  }
  m.image_base = m.image_base or m.base
  return m
end

-- linear part ------------------------------------------------------------

function frame_solver.compose_linear(params)
  local sx, sy = params.XScale, params.YScale
  local a, b = tan(rad(params.XShear or 0)), tan(rad(params.YShear or 0))
  local th = rad(params.RotationOffset or 0)
  local c, s = cos(th), sin(th)
  -- Sh * S
  local n11, n12, n21, n22 = sx, a * sy, b * sx, sy
  -- R * (Sh * S)
  return c * n11 - s * n21, c * n12 - s * n22, s * n11 + c * n21, s * n12 + c * n22
end

local function check_params(p, model)
  for i = 1, #frame_solver.PARAM_NAMES do
    local k = frame_solver.PARAM_NAMES[i]
    if not is_finite(p[k]) then return false, "invalid_numbers", k .. " is not finite" end
  end
  if p.XScale < model.scale_min or p.XScale > model.scale_max
    or p.YScale < model.scale_min or p.YScale > model.scale_max then
    return false, "invalid_scale", string.format("scale (%.6g, %.6g) out of range", p.XScale, p.YScale)
  end
  if abs(p.XShear) > model.max_shear_deg or abs(p.YShear) > model.max_shear_deg then
    return false, "invalid_shear", string.format("shear (%.4g, %.4g) deg exceeds %.4g", p.XShear, p.YShear, model.max_shear_deg)
  end
  return true
end

-- M = Sh(a, b) * S(sx, sy), rotation 0. Needs m11 > 0 and m22 > 0.
local function decompose_shear(m11, m12, m21, m22)
  if not (m11 > 0 and m22 > 0) then return nil end
  return { XScale = m11, YScale = m22, XShear = deg(atan(m12 / m22)), YShear = deg(atan(m21 / m11)),
           RotationOffset = 0 }
end

-- M = R(th) * Sh(a, 0) * S(sx, sy)  (QR decomposition). Needs det(M) > 0.
local function decompose_rotation(m11, m12, m21, m22)
  local sx = sqrt(m11 * m11 + m21 * m21)
  if not (sx > 0) then return nil end
  local c, s = m11 / sx, m21 / sx
  local u12 = c * m12 + s * m22
  local sy = -s * m12 + c * m22
  if not (sy > 0) then return nil end
  return { XScale = sx, YScale = sy, XShear = deg(atan(u12 / sy)), YShear = 0,
           RotationOffset = deg(vector.atan2(s, c)) }
end

-- M = R(th) * Sh(a, b) * S(sx, sy) with th chosen to minimise max(|a|, |b|).
-- For a fixed th: P = R(-th) * M, sx = P11, sy = P22, a = P12 / P22, b = P21 / P11.
local function shear_cost(m11, m12, m21, m22, th)
  local c, s = cos(th), sin(th)
  local p11, p12 = c * m11 + s * m21, c * m12 + s * m22
  local p21, p22 = -s * m11 + c * m21, -s * m12 + c * m22
  if not (p11 > 0 and p22 > 0) then return math.huge end
  local a, b = abs(p12 / p22), abs(p21 / p11)
  return (a > b) and a or b
end

local function decompose_optimal(m11, m12, m21, m22)
  local best_th, best = 0, math.huge
  local steps = 720
  for i = 0, steps - 1 do
    local th = (i / steps) * 2 * math.pi - math.pi
    local f = shear_cost(m11, m12, m21, m22, th)
    if f < best then best, best_th = f, th end
  end
  if best == math.huge then return nil end
  -- golden-section refinement around the best sample
  local lo, hi = best_th - 2 * math.pi / steps, best_th + 2 * math.pi / steps
  local gr = (math.sqrt(5) - 1) / 2
  for _ = 1, 60 do
    local x1, x2 = hi - gr * (hi - lo), lo + gr * (hi - lo)
    if shear_cost(m11, m12, m21, m22, x1) <= shear_cost(m11, m12, m21, m22, x2) then hi = x2 else lo = x1 end
  end
  local th = (lo + hi) / 2
  if shear_cost(m11, m12, m21, m22, th) > best then th = best_th end
  local c, s = cos(th), sin(th)
  local p11, p12 = c * m11 + s * m21, c * m12 + s * m22
  local p21, p22 = -s * m11 + c * m21, -s * m12 + c * m22
  return { XScale = p11, YScale = p22, XShear = deg(atan(p12 / p22)), YShear = deg(atan(p21 / p11)),
           RotationOffset = deg(th) }
end

-- affine G (parent-local <- frame-local) -> 7 options, or nil, err
function frame_solver.params_from_local(G, model, base)
  base = base or model.base
  if not matrix.affine_is_finite(G) then return err("invalid_matrix", "local transform not finite") end
  local det = matrix.affine_det(G)
  if not (det > 0) then
    return err(det == 0 and "singular_matrix" or "mirrored_matrix", "local transform is singular or mirrored")
  end
  local candidates = {}
  local mode = model.mode
  if mode == "auto" then
    -- simplest form first: pure rotation + scale (no shear), e.g. the exact
    -- inverse of a parent that is only rotated and scaled
    local q = decompose_rotation(G.m11, G.m12, G.m21, G.m22)
    if q and abs(q.XShear) <= 1e-9 then candidates[#candidates + 1] = q end
  end
  if mode == "shear" or mode == "auto" then
    local p = decompose_shear(G.m11, G.m12, G.m21, G.m22)
    -- auto: keep rotation 0 only while the shear stays moderate
    if p and (mode == "shear" or (abs(p.XShear) <= model.auto_shear_deg and abs(p.YShear) <= model.auto_shear_deg)) then
      candidates[#candidates + 1] = p
    end
  end
  if mode == "rotation" then
    candidates[#candidates + 1] = decompose_rotation(G.m11, G.m12, G.m21, G.m22)
  end
  if mode == "optimal" or mode == "auto" then
    candidates[#candidates + 1] = decompose_optimal(G.m11, G.m12, G.m21, G.m22)
  end
  local last_code, last_msg = "invalid_matrix", "no valid decomposition for mode " .. tostring(model.mode)
  for i = 1, #candidates do
    local p = candidates[i]
    if p then
      -- translation: G(p) = base.xy + p + T
      local px, py = model.pivot.x * base.w, model.pivot.y * base.h
      local gx = G.m11 * px + G.m12 * py + G.tx
      local gy = G.m21 * px + G.m22 * py + G.ty
      p.XPositionOffset = gx - px - base.x
      p.YPositionOffset = gy - py - base.y
      local ok, code, msg = check_params(p, model)
      if ok then return p end
      last_code, last_msg = code, msg
    end
  end
  return err(last_code, last_msg)
end

-- 7 options -> affine G (the forward model, i.e. what the engine does)
function frame_solver.local_from_params(params, model, base)
  base = base or model.base
  local m11, m12, m21, m22 = frame_solver.compose_linear(params)
  local px, py = model.pivot.x * base.w, model.pivot.y * base.h
  return {
    m11 = m11, m12 = m12, m21 = m21, m22 = m22,
    tx = base.x + px + params.XPositionOffset - (m11 * px + m12 * py),
    ty = base.y + py + params.YPositionOffset - (m21 * px + m22 * py),
  }
end

-- affine that maps the frame-local base rect [0,w]x[0,h] onto parallelogram (o,u,v)
function frame_solver.target_absolute(par, base)
  return {
    m11 = par.u.x / base.w, m12 = par.v.x / base.h,
    m21 = par.u.y / base.w, m22 = par.v.y / base.h,
    tx = par.o.x, ty = par.o.y,
  }
end

function frame_solver.rect_corners(A, base)
  local w, h = base.w, base.h
  return {
    matrix.affine_apply(A, { x = 0, y = 0 }), matrix.affine_apply(A, { x = w, y = 0 }),
    matrix.affine_apply(A, { x = w, y = h }), matrix.affine_apply(A, { x = 0, y = h }),
  }
end

local function corner_error(A, B, base)
  local ca, cb = frame_solver.rect_corners(A, base), frame_solver.rect_corners(B, base)
  local m = 0
  for i = 1, 4 do
    local d = vector.dist2(ca[i], cb[i])
    if d > m then m = d end
  end
  return m
end

-- Forward chain: list of params -> list of absolute affines (engine emulation).
function frame_solver.chain_absolute(params_list, model)
  local A = model.root
  local out = {}
  for i = 1, #params_list do
    A = matrix.affine_mul(A, frame_solver.local_from_params(params_list[i], model))
    out[i] = A
  end
  return out
end

-- Main entry. parallelograms -> { frames = {...}, image = {...}, max_corner_error }
-- Params: parallelograms = parallelogram.decompose result; model = make_model result.
-- Returns frames = { { params (7 options), local_transform, absolute, target,
--                      corner_error } }, image (same shape + width, height),
--         max_corner_error   |   nil, { code, message }.
function frame_solver.solve(parallelograms, model)
  model = model or frame_solver.make_model()
  local frames = {}
  local A_prev = model.root
  local max_err = 0
  for k = 1, #parallelograms do
    local target = frame_solver.target_absolute(parallelograms[k], model.base)
    local inv, ie = matrix.affine_inverse(A_prev)
    if not inv then return err(ie, "parent transform of frame " .. k .. " is not invertible") end
    local G = matrix.affine_mul(inv, target)
    local params, pe = frame_solver.params_from_local(G, model)
    if not params then
      pe.message = "frame " .. k .. ": " .. pe.message
      return nil, pe
    end
    local G2 = frame_solver.local_from_params(params, model)
    local A = matrix.affine_mul(A_prev, G2)
    local e = corner_error(A, target, model.base)
    if not (e <= model.max_corner_error) then
      return err("solver_mismatch", string.format("frame %d recomposes with corner error %.3g px", k, e))
    end
    if e > max_err then max_err = e end
    frames[k] = { params = params, local_transform = G2, absolute = A, target = target, corner_error = e }
    A_prev = A
  end

  local img, ime = frame_solver.restore_image_from_absolute(A_prev, model)
  if not img then return nil, ime end
  if img.corner_error > max_err then max_err = img.corner_error end
  return { frames = frames, image = img, max_corner_error = max_err }
end

-- ------------------------------------------------------------------ image

-- Affine that maps the image's own rect [0,w]x[0,h] onto the screen rect
-- where the image must appear (default: the whole viewport).
function frame_solver.image_target(model)
  local ib, r = model.image_base, model.image_rect
  if not r then r = { x = 0, y = 0, w = model.width, h = model.height } end
  return { m11 = r.w / ib.w, m12 = 0, m21 = 0, m22 = r.h / ib.h, tx = r.x, ty = r.y }
end

-- "Revert all parent transformations": the image is the child of the deepest
-- box, whose absolute transform is A_parent. Its local transform must be
--     G_img = A_parent^-1 o target
-- so that A_parent o G_img = target, i.e. the image renders exactly where it
-- would be with no parents. For a single parent with only a scale s about the
-- shared pivot this gives scale 1/s; in general (shear, rotation, offsets,
-- several levels) the whole affine chain is inverted, not each option.
function frame_solver.restore_image_from_absolute(A_parent, model)
  local ib = model.image_base
  local target = frame_solver.image_target(model)
  local inv, ie = matrix.affine_inverse(A_parent)
  if not inv then return err(ie, "parent chain transform is not invertible") end
  local params, pe = frame_solver.params_from_local(matrix.affine_mul(inv, target), model, ib)
  if not params then
    pe.message = "content image: " .. pe.message
    return nil, pe
  end
  local G = frame_solver.local_from_params(params, model, ib)
  local A = matrix.affine_mul(A_parent, G)
  return { params = params, local_transform = G, absolute = A, target = target,
           corner_error = corner_error(A, target, ib), width = ib.w, height = ib.h }
end

-- Same, starting from the options of the parent boxes (outermost first), e.g.
-- read back from the game for a hierarchy built by hand.
-- Missing option values take their defaults (XScale/YScale = 1, others 0).
-- Returns the same table as restore_image_from_absolute, or nil, { code, message }.
function frame_solver.restore_image(parent_params_list, model)
  model = model or frame_solver.make_model()
  local list = {}
  for i = 1, #parent_params_list do
    local src, p = parent_params_list[i], {}
    for k = 1, #frame_solver.PARAM_NAMES do
      local n = frame_solver.PARAM_NAMES[k]
      local v = src[n]
      if v == nil then v = (n == "XScale" or n == "YScale") and 1 or 0 end  -- option defaults
      if not is_finite(v) then return err("invalid_numbers", "parent " .. i .. ": " .. n .. " is not finite") end
      p[n] = v
    end
    list[i] = p
  end
  local chain = frame_solver.chain_absolute(list, model)
  local A = (#chain > 0) and chain[#chain] or model.root
  return frame_solver.restore_image_from_absolute(A, model)
end

return frame_solver

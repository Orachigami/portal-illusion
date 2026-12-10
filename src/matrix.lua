-- matrix.lua : 4x4 matrices (projection) and 2D affine maps (UI frames).
--
-- mat4 : row-major array of 16 numbers, column vectors:  v' = M * v
-- affine2 : { m11, m12, m21, m22, tx, ty }
--     x' = m11*x + m12*y + tx
--     y' = m21*x + m22*y + ty
-- affine_mul(A, B) = A o B  (B is applied first, then A). Returns a new affine.

local vector = require("vector")
local is_finite = vector.is_finite
local abs = math.abs

local matrix = {}

matrix.SINGULAR_EPS = 1e-12

-- ---------------------------------------------------------------- mat4

function matrix.mat4(rows)
  local m = {}
  for i = 1, 16 do m[i] = rows[i] end
  return m
end

function matrix.mat4_identity()
  return { 1, 0, 0, 0,  0, 1, 0, 0,  0, 0, 1, 0,  0, 0, 0, 1 }
end

function matrix.mat4_mul(a, b)
  local r = {}
  for i = 0, 3 do
    for j = 0, 3 do
      local s = 0
      for k = 0, 3 do s = s + a[i * 4 + k + 1] * b[k * 4 + j + 1] end
      r[i * 4 + j + 1] = s
    end
  end
  return r
end

-- v = { x, y, z, w }  ->  { x, y, z, w }
function matrix.mat4_apply(m, v)
  return {
    x = m[1] * v.x + m[2] * v.y + m[3] * v.z + m[4] * v.w,
    y = m[5] * v.x + m[6] * v.y + m[7] * v.z + m[8] * v.w,
    z = m[9] * v.x + m[10] * v.y + m[11] * v.z + m[12] * v.w,
    w = m[13] * v.x + m[14] * v.y + m[15] * v.z + m[16] * v.w,
  }
end

function matrix.mat4_is_finite(m)
  for i = 1, 16 do if not is_finite(m[i]) then return false end end
  return true
end

-- ---------------------------------------------------------------- affine2

function matrix.affine(m11, m12, m21, m22, tx, ty)
  return { m11 = m11, m12 = m12, m21 = m21, m22 = m22, tx = tx or 0, ty = ty or 0 }
end

function matrix.affine_identity()
  return matrix.affine(1, 0, 0, 1, 0, 0)
end

function matrix.affine_translation(tx, ty)
  return matrix.affine(1, 0, 0, 1, tx, ty)
end

function matrix.affine_scale(sx, sy)
  return matrix.affine(sx, 0, 0, sy, 0, 0)
end

function matrix.affine_det(a)
  return a.m11 * a.m22 - a.m12 * a.m21
end

function matrix.affine_is_finite(a)
  return type(a) == "table" and is_finite(a.m11) and is_finite(a.m12) and is_finite(a.m21)
    and is_finite(a.m22) and is_finite(a.tx) and is_finite(a.ty)
end

-- A o B
function matrix.affine_mul(a, b)
  return {
    m11 = a.m11 * b.m11 + a.m12 * b.m21,
    m12 = a.m11 * b.m12 + a.m12 * b.m22,
    m21 = a.m21 * b.m11 + a.m22 * b.m21,
    m22 = a.m21 * b.m12 + a.m22 * b.m22,
    tx = a.m11 * b.tx + a.m12 * b.ty + a.tx,
    ty = a.m21 * b.tx + a.m22 * b.ty + a.ty,
  }
end

-- Returns inverse, or nil + "singular_matrix".
-- The singularity test is relative to the size of the entries.
function matrix.affine_inverse(a)
  if not matrix.affine_is_finite(a) then return nil, "invalid_matrix" end
  local d = matrix.affine_det(a)
  local scale = abs(a.m11) + abs(a.m12) + abs(a.m21) + abs(a.m22)
  if scale == 0 or abs(d) <= matrix.SINGULAR_EPS * scale * scale then
    return nil, "singular_matrix"
  end
  local i11, i12 = a.m22 / d, -a.m12 / d
  local i21, i22 = -a.m21 / d, a.m11 / d
  local inv = {
    m11 = i11, m12 = i12, m21 = i21, m22 = i22,
    tx = -(i11 * a.tx + i12 * a.ty),
    ty = -(i21 * a.tx + i22 * a.ty),
  }
  if not matrix.affine_is_finite(inv) then return nil, "invalid_matrix" end
  return inv
end

function matrix.affine_apply(a, p)
  return { x = a.m11 * p.x + a.m12 * p.y + a.tx, y = a.m21 * p.x + a.m22 * p.y + a.ty }
end

-- Linear part only (direction vectors).
function matrix.affine_apply_linear(a, v)
  return { x = a.m11 * v.x + a.m12 * v.y, y = a.m21 * v.x + a.m22 * v.y }
end

function matrix.affine_max_diff(a, b)
  local m = 0
  local keys = { "m11", "m12", "m21", "m22", "tx", "ty" }
  for i = 1, 6 do
    local d = abs(a[keys[i]] - b[keys[i]])
    if d > m then m = d end
  end
  return m
end

function matrix.affine_fmt(a)
  return string.format("[%.6f %.6f | %.3f ; %.6f %.6f | %.3f]", a.m11, a.m12, a.tx, a.m21, a.m22, a.ty)
end

return matrix

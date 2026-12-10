-- parallelogram.lua : convex polygon -> set of parallelograms whose
-- intersection is exactly the polygon.
--
-- Idea. A convex polygon is the intersection of the half-planes of its edges.
-- For every edge direction build a "strip": the band between the edge line
-- (tight side) and the farthest polygon point in the normal direction
-- (pushed outward by a margin, unless an opposite parallel edge lies there,
-- in which case that side is tight too). Two non-parallel strips intersect
-- in a parallelogram that contains the polygon, and its tight sides lie
-- exactly on polygon edges. So ceil(#strips / 2) parallelograms cover every
-- edge and their intersection is the polygon.
--
-- Edges that lie on the viewport border can be skipped (the screen clips them).

local vector = require("vector")
local polygon = require("polygon")

local abs = math.abs

local parallelogram = {}

parallelogram.DEFAULT_MARGIN = 4      -- px, distance of loose sides from the polygon
parallelogram.MIN_SIN = 0.02          -- min |sin| between the two side directions (~1.15 deg)
-- px; the polygon may stick out of a parallelogram by this much (rounding,
-- e.g. single-precision engine vector math); the final self-check in main.solve
-- uses the same 1e-3 px tolerance
parallelogram.CONTAIN_TOL = 1e-3
parallelogram.PARALLEL_EPS = 1e-13   -- 1 + dot(n1, n2); ~4.5e-7 rad, < 1e-3 px over a screen

local function err(code, message) return nil, { code = code, message = message } end

local function support(poly, nx, ny)
  local lo, hi = math.huge, -math.huge
  for i = 1, #poly do
    local d = nx * poly[i].x + ny * poly[i].y
    if d < lo then lo = d end
    if d > hi then hi = d end
  end
  return lo, hi
end

-- Strips for a positive convex polygon. opts.skip_border = {width, height}
-- to drop edges on the viewport border.
-- Returns the strip list: { nx, ny, lo, hi, lo_tight, hi_tight, edges }
-- (the band between the edge line and the farthest vertex, + margin on loose sides).
function parallelogram.strips(poly, opts)
  opts = opts or {}
  local hs = polygon.halfplanes(poly)
  local border = {}
  if opts.skip_border then
    border = polygon.border_edges(poly, opts.skip_border.width, opts.skip_border.height, opts.border_eps)
  end
  local used, strips = {}, {}
  for i = 1, #hs do
    local h = hs[i]
    if not used[h.edge] and not border[h.edge] then
      used[h.edge] = true
      local _, hi = support(poly, h.nx, h.ny)
      local s = { nx = h.nx, ny = h.ny, lo = -h.c, hi = hi, lo_tight = true, hi_tight = false,
                  edges = { h.edge } }
      for j = 1, #hs do
        local g = hs[j]
        if j ~= i and (h.nx * g.nx + h.ny * g.ny) < -1 + parallelogram.PARALLEL_EPS then
          -- opposite parallel edge: its line is n.p = hi
          -- g: -n.p + g.c >= 0  ->  n.p <= g.c. Keep the support value when
          -- it is larger (rounding), so the polygon stays inside the strip.
          s.hi, s.hi_tight = (g.c > hi) and g.c or hi, true
          if not border[g.edge] then
            used[g.edge] = true
            s.edges[#s.edges + 1] = g.edge
          end
        end
      end
      strips[#strips + 1] = s
    end
  end
  return strips
end

-- Loose strip perpendicular to s (used to complete an odd strip count).
function parallelogram.filler_strip(poly, s)
  local nx, ny = -s.ny, s.nx
  local lo, hi = support(poly, nx, ny)
  return { nx = nx, ny = ny, lo = lo, hi = hi, lo_tight = false, hi_tight = false, edges = {}, filler = true }
end

local function pair_sin(a, b) return abs(a.nx * b.ny - a.ny * b.nx) end

-- Pairing. Every strip is paired with another strip or, when no partner is
-- good enough, with its own perpendicular filler strip.
--   mode "best"     : among pairings whose smallest |sin| >= PAIR_MIN_SIN, use
--                     the fewest frames, then the largest smallest |sin|
--                     (exhaustive for <= 12 strips).
--   mode "adjacent" : pairs in edge order (1,2), (3,4) ...; a pair below
--                     PAIR_MIN_SIN is split into two filler frames.
-- Returns list of {a_index, b_index} (b_index = 0 -> filler).
parallelogram.PAIR_MIN_SIN = 0.2   -- ~11.5 deg; flatter pairs make huge frames

function parallelogram.pair(strips, mode)
  local n = #strips
  local out = {}
  if n == 0 then return out end
  local limit = parallelogram.PAIR_MIN_SIN

  if mode == "adjacent" or n > 12 then
    local i = 1
    while i <= n do
      if i + 1 <= n and pair_sin(strips[i], strips[i + 1]) >= limit then
        out[#out + 1] = { i, i + 1 }
        i = i + 2
      else
        out[#out + 1] = { i, 0 }
        i = i + 1
      end
    end
    return out
  end

  local best_count, best_min, best = math.huge, -1, nil
  local taken, cur = {}, {}
  local function rec(cur_min)
    if #cur > best_count then return end
    local first = nil
    for i = 1, n do if not taken[i] then first = i; break end end
    if not first then
      if #cur < best_count or (#cur == best_count and cur_min > best_min + 1e-12) then
        best_count, best_min = #cur, cur_min
        best = {}
        for k = 1, #cur do best[k] = { cur[k][1], cur[k][2] } end
      end
      return
    end
    taken[first] = true
    for j = first + 1, n do
      if not taken[j] then
        local s = pair_sin(strips[first], strips[j])
        if s >= limit then
          taken[j] = true
          cur[#cur + 1] = { first, j }
          rec((s < cur_min) and s or cur_min)
          cur[#cur] = nil
          taken[j] = nil
        end
      end
    end
    cur[#cur + 1] = { first, 0 }   -- perpendicular filler: |sin| = 1
    rec(cur_min)
    cur[#cur] = nil
    taken[first] = nil
  end
  rec(math.huge)
  return best
end

local function intersect(a, sa, b, sb)
  local det = a.nx * b.ny - a.ny * b.nx
  return { x = (sa * b.ny - a.ny * sb) / det, y = (a.nx * sb - sa * b.nx) / det }
end

-- Parallelogram from two strips. Returns { o, u, v, corners, strips, edges, sin } or nil, err.
function parallelogram.from_strips(a, b, margin)
  margin = margin or parallelogram.DEFAULT_MARGIN
  local s = pair_sin(a, b)
  if s < parallelogram.MIN_SIN then
    return err("degenerate_parallelogram", string.format("strip directions nearly parallel (|sin| = %.4g)", s))
  end
  local alo = a.lo - (a.lo_tight and 0 or margin)
  local ahi = a.hi + (a.hi_tight and 0 or margin)
  local blo = b.lo - (b.lo_tight and 0 or margin)
  local bhi = b.hi + (b.hi_tight and 0 or margin)
  local o = intersect(a, alo, b, blo)
  local p1 = intersect(a, ahi, b, blo)
  local p2 = intersect(a, alo, b, bhi)
  local u, v = vector.sub2(p1, o), vector.sub2(p2, o)
  if vector.cross2(u, v) < 0 then u, v = v, u end
  if not (vector.finite2(o) and vector.finite2(u) and vector.finite2(v)) then
    return err("invalid_numbers", "parallelogram corners are not finite")
  end
  if vector.len2(u) <= 1e-9 or vector.len2(v) <= 1e-9 then
    return err("degenerate_parallelogram", "zero-length parallelogram side")
  end
  local edges = {}
  for i = 1, #a.edges do edges[#edges + 1] = a.edges[i] end
  for i = 1, #b.edges do edges[#edges + 1] = b.edges[i] end
  local par = { o = o, u = u, v = v, strips = { a, b }, edges = edges, sin = s }
  par.corners = parallelogram.corners(par)
  return par
end

function parallelogram.corners(par)
  local o, u, v = par.o, par.u, par.v
  return { o, vector.add2(o, u), vector.add2(vector.add2(o, u), v), vector.add2(o, v) }
end

-- Positive-oriented corner polygon -> unit half-planes.
function parallelogram.halfplanes(par)
  return polygon.halfplanes(parallelogram.corners(par))
end

-- Full decomposition: polygon -> list of parallelograms.
-- opts: margin, pairing ("best" | "adjacent"), skip_border = {width, height}
-- Returns parallelograms = { { o, u, v, corners, strips, edges, sin } },
--         info = { strips, pairs }   |   nil, { code, message }.
function parallelogram.decompose(poly, opts)
  opts = opts or {}
  if not polygon.is_convex(poly) then return err("non_convex", "polygon must be convex and positive") end
  local strips = parallelogram.strips(poly, opts)
  local pairs_list = parallelogram.pair(strips, opts.pairing or "best")
  local out = {}
  for k = 1, #pairs_list do
    local a = strips[pairs_list[k][1]]
    local b = pairs_list[k][2] > 0 and strips[pairs_list[k][2]] or parallelogram.filler_strip(poly, a)
    local par, e = parallelogram.from_strips(a, b, opts.margin)
    if not par then return nil, e end
    -- containment check: the polygon must be inside every parallelogram
    local outside = polygon.max_outside(poly, par.corners)
    if outside > parallelogram.CONTAIN_TOL then
      return err("decomposition_failed", string.format("polygon leaves parallelogram %d by %.3g px", k, outside))
    end
    out[#out + 1] = par
  end
  return out, { strips = strips, pairs = pairs_list }
end

return parallelogram

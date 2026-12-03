-- Writes examples/<case>.svg and examples/<case>.txt for every named test case:
-- viewport, projected polygon, every frame parallelogram, and the frame
-- intersection recomputed from the solved options. Run from the project root:
--   lua tools/make_examples.lua

package.path = "src/?.lua;tests/?.lua;" .. package.path
local cases = require("cases")
local main = require("main")
local polygon = require("polygon")
local frame_solver = require("frame_solver")

local VW, VH = 1920, 1080
local COLORS = { "#1f77b4", "#2ca02c", "#9467bd", "#ff7f0e", "#8c564b", "#17becf" }

local function pts(poly)
  local s = ""
  for i = 1, #poly do s = s .. string.format("%.3f,%.3f ", poly[i].x, poly[i].y) end
  return s
end

local function write(path, s)
  local f = assert(io.open(path, "wb")); f:write(s); f:close()
end

for _, c in ipairs(cases.named_cases()) do
  local r = main.solve({ points = c.points, camera = c.camera, projection = c.projection,
                         viewport = { width = VW, height = VH } })
  if r.status ~= "ok" then
    print("skip " .. c.name .. ": " .. r.code)
  else
    local region = main.reconstruct(r)
    -- view box: viewport + frames, limited to 2x the screen around it
    local x0, y0, x1, y1 = 0, 0, VW, VH
    for i = 1, #r.frames do
      local b = polygon.bbox(r.frames[i].corners)
      x0, y0 = math.min(x0, b.x0), math.min(y0, b.y0)
      x1, y1 = math.max(x1, b.x1), math.max(y1, b.y1)
    end
    x0, y0 = math.max(x0, -VW) - 40, math.max(y0, -VH) - 90
    x1, y1 = math.min(x1, 2 * VW) + 40, math.min(y1, 2 * VH) + 40
    local svg = string.format('<svg xmlns="http://www.w3.org/2000/svg" viewBox="%.0f %.0f %.0f %.0f" width="960" height="%.0f" font-family="sans-serif">\n',
      x0, y0, x1 - x0, y1 - y0, 960 * (y1 - y0) / (x1 - x0))
    svg = svg .. string.format('<rect x="%.0f" y="%.0f" width="%.0f" height="%.0f" fill="#fafafa"/>\n', x0, y0, x1 - x0, y1 - y0)
    svg = svg .. '<rect x="0" y="0" width="1920" height="1080" fill="#ffffff" stroke="#000" stroke-width="4"/>\n'
    svg = svg .. '<polygon points="' .. pts(r.polygon) .. '" fill="#e45756" fill-opacity="0.35" stroke="none"/>\n'
    for i = 1, #r.frames do
      local col = COLORS[(i - 1) % #COLORS + 1]
      svg = svg .. '<polygon points="' .. pts(r.frames[i].corners) .. '" fill="none" stroke="' .. col ..
        '" stroke-width="6" stroke-dasharray="24 12"/>\n'
      local o = r.frames[i].corners[1]
      svg = svg .. string.format('<text x="%.0f" y="%.0f" font-size="44" fill="%s">frame %d</text>\n', o.x + 12, o.y + 48, col, i)
    end
    svg = svg .. '<polygon points="' .. pts(region) .. '" fill="none" stroke="#c00" stroke-width="3"/>\n'
    for i = 1, #r.polygon do
      svg = svg .. string.format('<circle cx="%.3f" cy="%.3f" r="9" fill="#c00"/>\n', r.polygon[i].x, r.polygon[i].y)
    end
    svg = svg .. string.format('<text x="%.0f" y="%.0f" font-size="48">%s — %d vertices, %d frame(s), planes cut: %s</text>\n',
      x0 + 20, y0 + 60, c.name, r.vertex_count, r.frame_count,
      (#r.diagnostics.active_planes > 0) and table.concat(r.diagnostics.active_planes, ", ") or "none")
    svg = svg .. "</svg>\n"
    write("examples/" .. c.name .. ".svg", svg)

    local t = string.format("case %s\nstatus %s\nvertices %d (clipped %d), frames %d, points behind camera %d, planes cut: %s\n",
      c.name, r.status, r.vertex_count, r.diagnostics.clipped_vertex_count, r.frame_count, r.diagnostics.behind_camera,
      table.concat(r.diagnostics.active_planes, ", "))
    t = t .. "polygon (px): " .. polygon.to_string(r.polygon) .. "\n"
    t = t .. string.format("verification: max vertex distance %.3g px, area %.3f vs %.3f px^2\n",
      r.verification.max_vertex_distance, r.verification.area_reference, r.verification.area_reconstructed)
    local names = frame_solver.PARAM_NAMES
    local function row(label, p)
      local s = label
      for k = 1, #names do s = s .. string.format("  %s=%.6f", names[k], p[names[k]]) end
      return s .. "\n"
    end
    for i = 1, #r.frames do t = t .. row("frame " .. i .. " (relative):", r.frames[i].params) end
    t = t .. row("content image (relative):", r.image.params)
    write("examples/" .. c.name .. ".txt", t)
    print("wrote examples/" .. c.name .. ".svg/.txt")
  end
end

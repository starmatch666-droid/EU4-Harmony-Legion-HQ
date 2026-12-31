-- map_overlay.lua: HQ theater map highlighting with dirty-key caching.
-- Lua 5.1 / 5.4 compatible.
local hq = require("hq")

local M = {}

local COLOR_SELECTED_HQ = { r = 255, g = 215, b = 0 }
local COLOR_OTHER_HQ = { r = 230, g = 140, b = 20 }
local COLOR_ZONE = { r = 45, g = 135, b = 235 }
local COLOR_ARMY = { r = 40, g = 210, b = 110 }

local last_key = nil

function M.reset()
  last_key = nil
end

function M.on_map_lost()
  last_key = nil
end

function M.release(game)
  if last_key ~= nil then
    pcall(game.map.release)
    last_key = nil
  end
end

function M.update(game, enabled, hqs, selected_army_id, legions, player, day)
  if not enabled then
    M.release(game)
    return false
  end

  local hq_ids = hq.sorted_hq_ids(hqs)
  local sel_lg = selected_army_id and legions[selected_army_id] or nil
  local sel_hq = sel_lg and sel_lg.hq or (hq_ids[1] or nil)
  local sel_army = selected_army_id and game.army.get(selected_army_id) or nil
  local sel_prov = sel_army and sel_army.province or nil

  local key_parts = { "on", tostring(sel_hq), tostring(sel_prov) }
  for _, hid in ipairs(hq_ids) do
    key_parts[#key_parts + 1] = tostring(hid)
  end
  local key = table.concat(key_parts, ":")
  if key == last_key then return false end

  local colors = {}

  -- Radius 1..2 owned theater zone for selected HQ
  if sel_hq and hqs[sel_hq] then
    local _, order = hq.bfs(game, sel_hq, 2, function(nid)
      return hq.is_owned_controlled_land(game, nid, player, day)
    end)
    for _, pid in ipairs(order) do
      colors[pid] = COLOR_ZONE
    end
  end

  -- Other HQs
  for _, hid in ipairs(hq_ids) do
    if hid ~= sel_hq then
      colors[hid] = COLOR_OTHER_HQ
    end
  end

  -- Selected HQ
  if sel_hq and hqs[sel_hq] then
    colors[sel_hq] = COLOR_SELECTED_HQ
  end

  -- Selected legion current province
  if sel_prov then
    colors[sel_prov] = COLOR_ARMY
  end

  local has_any = false
  for _ in pairs(colors) do has_any = true; break end
  if not has_any then
    M.release(game)
    return false
  end

  local ok = pcall(game.map.paint, colors)
  if ok then
    last_key = key
    return true
  end
  return false
end

return M

-- hq.lua: Multi-HQ theater network, supply-safe garrisoning, recall, leader assignment, and drill engine.
-- Lua 5.1 / 5.4 compatible.
local M = {}

local neighbors_cache = {}
local prov_cache = {} -- [pid] = { snap = table, day = number }

function M.reset()
  neighbors_cache = {}
  prov_cache = {}
end

function M.invalidate_province(pid)
  if pid then prov_cache[pid] = nil end
end

function M.neighbors(game, pid)
  local list = neighbors_cache[pid]
  if not list then
    list = {}
    local ok, raw = pcall(game.province.neighbors, pid)
    if ok and type(raw) == "table" then
      for _, n in ipairs(raw) do
        if type(n) == "table" and n.province then
          list[#list + 1] = n.province
        end
      end
    end
    neighbors_cache[pid] = list
  end
  return list
end

function M.get_province(game, pid, day)
  if not pid then return nil end
  local c = prov_cache[pid]
  if c and day and (day - c.day) < 10 then
    return c.snap
  end
  local snap, err = game.province.get(pid)
  if err or type(snap) ~= "table" then
    return c and c.snap or nil
  end
  prov_cache[pid] = { snap = snap, day = day or 0 }
  return snap
end

function M.has_flag(army, flag)
  if not army then return false end
  if army[flag] == true then return true end
  for _, b in ipairs(army.blocked or {}) do
    if b == flag then return true end
  end
  return false
end

function M.can_take_orders(army)
  if not army or army.kind ~= "army" then return false end
  if M.has_flag(army, "in_battle") or M.has_flag(army, "retreating") or M.has_flag(army, "movement_locked") then
    return false
  end
  return true
end

function M.is_drilling(army)
  return army and (army.mission == "drill" or army.mission == "drill_army_mission" or army.drilling == true) or false
end

-- BFS distances from `origin` up to `max_depth` land hops.
-- Returns { [pid] = dist }, ordered_pids
function M.bfs(game, origin, max_depth, filter_fn)
  local dist = { [origin] = 0 }
  local order = { origin }
  local head = 1
  while order[head] do
    local cur = order[head]
    head = head + 1
    local d = dist[cur]
    if d < max_depth then
      for _, nxt in ipairs(M.neighbors(game, cur)) do
        if dist[nxt] == nil then
          local ok = true
          if filter_fn then ok = filter_fn(nxt) end
          if ok then
            dist[nxt] = d + 1
            order[#order + 1] = nxt
          end
        end
      end
    end
  end
  return dist, order
end

function M.is_owned_controlled_land(game, pid, player, day)
  local snap = M.get_province(game, pid, day)
  if not snap then return false, nil end
  if snap.owner ~= player or snap.controller ~= player then return false, snap end
  -- Exclude sea/lake if kind is present
  if snap.kind and snap.kind ~= "land" then return false, snap end
  return true, snap
end

-- Auto-configure HQ network: Capital (tier="main") + up to 5 strategic fort/high-supply hubs spaced >= 4 hops apart.
function M.auto_setup(game, player, existing_hqs, day)
  local hqs = {}
  local csnap = game.country.get(player)
  local capital = csnap and csnap.capital or nil

  local list, err = game.province.list()
  if err or type(list) ~= "table" then
    return existing_hqs or {}
  end

  local owned = {}
  local owned_set = {}
  for _, p in ipairs(list) do
    if p.kind == "land" and p.owner == player and p.controller == player then
      owned[#owned + 1] = p
      owned_set[p.id] = p
    end
  end

  -- 1. Preserve valid existing HQs first (so player custom hubs aren't wiped)
  local picked = {}
  for pid, h in pairs(existing_hqs or {}) do
    if owned_set[pid] then
      local s = M.get_province(game, pid, day)
      hqs[pid] = {
        province = pid,
        name = (s and s.name) or h.name or ("Prov " .. tostring(pid)),
        tier = (capital and pid == capital) and "main" or (h.tier or "theater"),
        created_day = h.created_day or day,
      }
      picked[#picked + 1] = pid
    end
  end

  -- 2. Ensure Capital HQ
  if capital and owned_set[capital] and not hqs[capital] then
    local s = M.get_province(game, capital, day)
    hqs[capital] = {
      province = capital,
      name = (s and s.name) or owned_set[capital].name or ("Prov " .. tostring(capital)),
      tier = "main",
      created_day = day,
    }
    picked[#picked + 1] = capital
  end

  -- 3. Score remaining owned hubs by fort level + supply limit + development
  local candidates = {}
  for _, p in ipairs(owned) do
    if not hqs[p.id] then
      local s = M.get_province(game, p.id, day)
      if s then
        local fort = tonumber(s.fort) or 0
        local sup = tonumber(s.supply_limit) or 0
        local dev = tonumber(s.development) or 0
        local score = fort * 40 + sup * 2 + dev
        candidates[#candidates + 1] = { id = p.id, name = s.name or p.name or ("Prov " .. p.id), fort = fort, score = score }
      end
    end
  end
  table.sort(candidates, function(a, b)
    if a.score ~= b.score then return a.score > b.score end
    return a.id < b.id
  end)

  -- Limit total HQs to 6 (Capital + up to 5 theater hubs), spaced >= 4 land hops apart
  local MAX_HQS = 6
  local blocked_near = {}
  for _, hpid in ipairs(picked) do
    local dist = M.bfs(game, hpid, 3, function(nid) return owned_set[nid] ~= nil end)
    for nid in pairs(dist) do
      blocked_near[nid] = true
    end
  end

  for _, cand in ipairs(candidates) do
    if #picked >= MAX_HQS then break end
    if not blocked_near[cand.id] then
      hqs[cand.id] = {
        province = cand.id,
        name = cand.name,
        tier = cand.fort > 0 and "theater" or "forward",
        created_day = day,
      }
      picked[#picked + 1] = cand.id
      local dist = M.bfs(game, cand.id, 3, function(nid) return owned_set[nid] ~= nil end)
      for nid in pairs(dist) do
        blocked_near[nid] = true
      end
    end
  end

  -- Fallback if empire has no capital set and no hubs picked
  if #picked == 0 and #candidates > 0 then
    local top = candidates[1]
    hqs[top.id] = { province = top.id, name = top.name, tier = "main", created_day = day }
  end

  return hqs
end

function M.sorted_hq_ids(hqs)
  local ids = {}
  for pid in pairs(hqs or {}) do
    ids[#ids + 1] = pid
  end
  table.sort(ids, function(a, b)
    local ha, hb = hqs[a], hqs[b]
    local ta = (ha.tier == "main") and 0 or ((ha.tier == "theater") and 1 or 2)
    local tb = (hb.tier == "main") and 0 or ((hb.tier == "theater") and 1 or 2)
    if ta ~= tb then return ta < tb end
    return a < b
  end)
  return ids
end

function M.nearest_hq(game, from_pid, hqs, day)
  local ids = M.sorted_hq_ids(hqs)
  if #ids == 0 then return nil end
  if #ids == 1 then return ids[1] end
  if from_pid and hqs[from_pid] then return from_pid end

  -- Quick BFS up to 6 hops to find closest HQ by land
  if from_pid then
    local dist = M.bfs(game, from_pid, 6)
    local best_id, best_d = nil, 999
    for _, hid in ipairs(ids) do
      local d = dist[hid]
      if d and d < best_d then
        best_d = d
        best_id = hid
      end
    end
    if best_id then return best_id end
  end

  -- Fallback: check exact overland route length using the first army or return main HQ
  return ids[1]
end

-- Pick attrition-safe garrison province at or within radius 2 of HQ.
function M.pick_garrison_province(game, hq_pid, army, reserved_weights, player, day, supply_safe)
  if not hq_pid then return nil end
  local regs = tonumber(army and army.regiments) or 0
  if not supply_safe then
    return hq_pid
  end

  local hq_snap = M.get_province(game, hq_pid, day)
  local hq_sup = (hq_snap and tonumber(hq_snap.supply_limit)) or 999
  local hq_used = reserved_weights[hq_pid] or 0
  if (hq_used + regs) <= hq_sup then
    return hq_pid
  end

  -- Search radius 1..2 owned & controlled land provinces
  local dist, order = M.bfs(game, hq_pid, 2, function(nid)
    return M.is_owned_controlled_land(game, nid, player, day)
  end)

  local best_pid, best_score = nil, -999999
  for _, pid in ipairs(order) do
    if pid ~= hq_pid then
      local s = M.get_province(game, pid, day)
      if s and s.owner == player and s.controller == player then
        local sup = tonumber(s.supply_limit) or 0
        local used = reserved_weights[pid] or 0
        local headroom = sup - (used + regs)
        local d = dist[pid] or 2
        local fort = tonumber(s.fort) or 0
        if headroom >= 0 then
          local score = 1000 - d * 120 + fort * 40 + headroom
          if score > best_score then
            best_score = score
            best_pid = pid
          end
        else
          local score = headroom * 20 - d * 40 + fort * 10
          if score > best_score then
            best_score = score
            best_pid = pid
          end
        end
      end
    end
  end
  return best_pid or hq_pid
end

-- Returns (ok, dest_pid_or_err)
function M.recall_army(game, legion, hq_pid, reserved_weights, player, recall_jobs, day, opts)
  if not legion or not hq_pid then return false, "no_hq" end
  local army = game.army.get(legion.id)
  if not army or army.kind ~= "army" then return false, "no_army" end
  if not M.can_take_orders(army) then return false, "busy" end

  local dest = M.pick_garrison_province(game, hq_pid, army, reserved_weights, player, day, opts.supply_safe)
  if not dest then return false, "no_dest" end
  reserved_weights[dest] = (reserved_weights[dest] or 0) + (tonumber(army.regiments) or 0)

  if army.province == dest then
    recall_jobs[legion.id] = { army = legion.id, hq = hq_pid, dest = dest, started_day = day }
    return true, dest
  end

  if M.is_drilling(army) then
    pcall(game.army.stop_drill, legion.id)
  end

  -- Check overland route first
  local route, rerr = game.army.route_to(legion.id, dest)
  local ok_move, merr = nil, nil
  if not rerr and type(route) == "table" and #route > 0 then
    ok_move, merr = game.army.move(legion.id, dest)
  else
    -- Try transport fallback across sea zones
    ok_move, merr = game.army.move(legion.id, dest, { transports = true })
    if merr then
      -- Final attempt plain move (in case route_to was overly strict)
      ok_move, merr = game.army.move(legion.id, dest)
    end
  end

  if merr then
    return false, tostring(merr.message or merr.code or "move_failed")
  end

  recall_jobs[legion.id] = { army = legion.id, hq = hq_pid, dest = dest, started_day = day }
  return true, dest
end

function M.is_at_hq(game, army, hq_pid)
  if not army or not hq_pid then return false end
  if army.province == hq_pid then return true end
  local dist = M.bfs(game, hq_pid, 2)
  return dist[army.province] ~= nil
end

function M.pick_best_idle_general(game)
  local leaders, err = game.leader.list()
  if err or type(leaders) ~= "table" then return nil end
  local best, best_score = nil, -1
  for _, ld in ipairs(leaders) do
    if (ld.kind == "general" or ld.kind == "conquistador") and ld.army == nil then
      local score = (tonumber(ld.fire) or 0) + (tonumber(ld.shock) or 0)
        + (tonumber(ld.maneuver) or 0) + (tonumber(ld.siege) or 0)
      if score > best_score then
        best_score = score
        best = ld
      end
    end
  end
  return best
end

function M.tick_arrival_and_drill(game, legions, recall_jobs, hqs, player, day, in_war, opts)
  local arrived = 0
  for id, job in pairs(recall_jobs) do
    local lg = legions[id]
    local army = game.army.get(id)
    if not lg or not army or army.kind ~= "army" then
      recall_jobs[id] = nil
    elseif army.route and #army.route > 0 and army.route_by ~= "this_mod" then
      -- Player or another mod took over; stop tracking this recall
      recall_jobs[id] = nil
    elseif army.province == job.dest and (not army.route or #army.route == 0) then
      recall_jobs[id] = nil
      arrived = arrived + 1
      if not in_war and M.can_take_orders(army) then
        local has_leader = army.leader ~= nil
        if opts.auto_assign_leader and not has_leader then
          local best = M.pick_best_idle_general(game)
          if best then
            local _, aerr = game.leader.assign(best.id, id)
            if not aerr then
              has_leader = true
            end
          end
        end
        if opts.auto_drill_at_hq and has_leader and not M.is_drilling(army) then
          pcall(game.army.drill, id)
        end
      end
    elseif not M.has_flag(army, "in_battle") and not M.has_flag(army, "retreating")
      and (not army.route or #army.route == 0) and (day - (job.started_day or day)) >= 2 then
      -- Stalled before reaching destination; drop stale job
      recall_jobs[id] = nil
    end
  end
  return arrived
end

function M.stop_all_drills(game, legions)
  local n = 0
  for id in pairs(legions) do
    local army = game.army.get(id)
    if army and army.kind == "army" and M.is_drilling(army) then
      local _, err = game.army.stop_drill(id)
      if not err then n = n + 1 end
    end
  end
  return n
end

function M.schedule_peace_return(game, legions, hqs, recall_jobs, player, day, opts)
  if not opts.auto_return_on_peace then return 0 end
  local reserved = {}
  local ids = {}
  for id in pairs(legions) do ids[#ids + 1] = id end
  table.sort(ids)

  local ordered = 0
  for _, id in ipairs(ids) do
    local lg = legions[id]
    local hq_pid = lg.hq
    if hq_pid and hqs[hq_pid] then
      local army = game.army.get(id)
      if army and army.kind == "army" and M.can_take_orders(army) then
        -- Respect player or other-mod active routes
        if not (army.route and #army.route > 0 and army.route_by ~= "this_mod") then
          if M.is_at_hq(game, army, hq_pid) then
            reserved[army.province] = (reserved[army.province] or 0) + (tonumber(army.regiments) or 0)
            if opts.auto_drill_at_hq and army.leader ~= nil and not M.is_drilling(army) then
              pcall(game.army.drill, id)
            end
          else
            local ok = M.recall_army(game, lg, hq_pid, reserved, player, recall_jobs, day, opts)
            if ok then ordered = ordered + 1 end
          end
        end
      end
    end
  end
  return ordered
end

return M

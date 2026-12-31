-- corps.lua: Theater Corps (兵区) coordinated combat, attach/detach, and smart general assignment.
-- Lua 5.1 / 5.4 compatible.
local hq = require("hq")

local M = {}

local function general_combat_score(ld)
  return (tonumber(ld.fire) or 0) * 2 + (tonumber(ld.shock) or 0) * 2
    + (tonumber(ld.maneuver) or 0) + (tonumber(ld.siege) or 0)
end

local function general_siege_score(ld)
  return (tonumber(ld.siege) or 0) * 4 + (tonumber(ld.fire) or 0)
    + (tonumber(ld.shock) or 0) + (tonumber(ld.maneuver) or 0)
end

local function leader_map(game)
  local by_id = {}
  local list, err = game.leader.list()
  if err or type(list) ~= "table" then return by_id, {} end
  for _, ld in ipairs(list) do
    if ld.kind == "general" or ld.kind == "conquistador" then
      by_id[ld.id] = ld
    end
  end
  return by_id, list
end

function M.members(legions, hq_pid, alive_map)
  local out = {}
  if not hq_pid then return out end
  for id, lg in pairs(legions or {}) do
    if lg.hq == hq_pid and alive_map[id] and alive_map[id].kind == "army" then
      out[#out + 1] = alive_map[id]
    end
  end
  table.sort(out, function(a, b) return a.id < b.id end)
  return out
end

-- Pick the Theater Flagship: highest-scoring assigned general + largest regiment count.
function M.pick_flagship(game, legions, hq_pid, alive_map)
  local mems = M.members(legions, hq_pid, alive_map)
  if #mems == 0 then return nil end
  local leaders = leader_map(game)

  local best, best_score = nil, -1
  for _, a in ipairs(mems) do
    local score = (tonumber(a.regiments) or 0)
    if a.leader and leaders[a.leader] then
      score = score + 1000 + general_combat_score(leaders[a.leader]) * 10
    end
    if score > best_score then
      best_score = score
      best = a
    end
  end
  return best
end

-- Rally all armies in theater `hq_pid` to the Flagship and attach them so one general commands the whole corps.
-- Returns (ok_count, flagship_id_or_nil)
function M.rally_and_attach(game, legions, hq_pid, corps_jobs, day)
  if not hq_pid then return 0, nil end
  local alive = {}
  for _, a in ipairs(game.army.list() or {}) do
    if a.kind == "army" then alive[a.id] = a end
  end

  local flagship = M.pick_flagship(game, legions, hq_pid, alive)
  if not flagship then return 0, nil end

  local mems = M.members(legions, hq_pid, alive)
  local count = 0
  for _, a in ipairs(mems) do
    if a.id ~= flagship.id and hq.can_take_orders(a) then
      if a.attached_to == flagship.id then
        corps_jobs[a.id] = nil
      elseif a.province == flagship.province then
        if hq.is_drilling(a) then pcall(game.army.stop_drill, a.id) end
        local _, aerr = game.army.attach(a.id, flagship.id)
        if not aerr then
          corps_jobs[a.id] = nil
          count = count + 1
        end
      else
        if hq.is_drilling(a) then pcall(game.army.stop_drill, a.id) end
        local route, rerr = game.army.route_to(a.id, flagship.province)
        local _, merr
        if not rerr and type(route) == "table" and #route > 0 then
          _, merr = game.army.move(a.id, flagship.province)
        else
          _, merr = game.army.move(a.id, flagship.province, { transports = true })
          if merr then _, merr = game.army.move(a.id, flagship.province) end
        end
        if not merr then
          corps_jobs[a.id] = { target = flagship.id, hq = hq_pid, started_day = day }
          count = count + 1
        end
      end
    end
  end
  return count, flagship.id
end

function M.tick_rally_attach(game, legions, corps_jobs, day)
  local attached = 0
  for sub_id, job in pairs(corps_jobs) do
    local sub = game.army.get(sub_id)
    local flag = game.army.get(job.target)
    if not sub or not flag or not legions[sub_id] or not legions[job.target] then
      corps_jobs[sub_id] = nil
    elseif sub.attached_to == flag.id then
      corps_jobs[sub_id] = nil
    elseif sub.route and #sub.route > 0 and sub.route_by ~= "this_mod" then
      corps_jobs[sub_id] = nil
    elseif sub.province == flag.province and hq.can_take_orders(sub) then
      if hq.is_drilling(sub) then pcall(game.army.stop_drill, sub_id) end
      local _, aerr = game.army.attach(sub_id, flag.id)
      if not aerr then
        corps_jobs[sub_id] = nil
        attached = attached + 1
      end
    elseif (not sub.route or #sub.route == 0) and hq.can_take_orders(sub) then
      if (day - (job.started_day or day)) >= 3 then
        -- Flagship may have moved; follow it once more
        local _, merr = game.army.move(sub_id, flag.province)
        if merr then
          corps_jobs[sub_id] = nil
        else
          job.started_day = day
        end
      end
    end
  end
  return attached
end

function M.detach_all(game, legions, hq_pid, corps_jobs)
  local detached = 0
  for sub_id, job in pairs(corps_jobs) do
    if not hq_pid or job.hq == hq_pid then
      corps_jobs[sub_id] = nil
    end
  end
  local alive = {}
  for _, a in ipairs(game.army.list() or {}) do
    if a.kind == "army" then alive[a.id] = a end
  end
  for id, lg in pairs(legions or {}) do
    if (not hq_pid or lg.hq == hq_pid) and alive[id] and alive[id].attached_to ~= nil then
      local _, derr = game.army.detach(id)
      if not derr then detached = detached + 1 end
    end
  end
  return detached
end

-- Smart general assignment / wartime shuttle:
-- Protects generals on in_battle / sieging / retreating / movement_locked armies.
-- Reuses idle generals and (in war) generals sitting on idle/attached subordinate stacks.
function M.assign_generals_smart(game, legions, hqs, in_war)
  local alive = {}
  for _, a in ipairs(game.army.list() or {}) do
    if a.kind == "army" then alive[a.id] = a end
  end
  local leaders_by_id = leader_map(game)

  -- Determine flagship per HQ
  local flagships = {}
  for hq_pid in pairs(hqs or {}) do
    local f = M.pick_flagship(game, legions, hq_pid, alive)
    if f then flagships[f.id] = true end
  end

  -- Build available general pool
  local pool = {}
  for _, ld in pairs(leaders_by_id) do
    local cur_army = ld.army and alive[ld.army] or nil
    if not cur_army then
      pool[#pool + 1] = ld
    elseif in_war then
      local busy = hq.has_flag(cur_army, "in_battle")
        or hq.has_flag(cur_army, "sieging")
        or hq.has_flag(cur_army, "retreating")
        or hq.has_flag(cur_army, "movement_locked")
      local is_attached_sub = cur_army.attached_to ~= nil
      local is_idle_non_flag = (not flagships[cur_army.id]) and (not cur_army.route or #cur_army.route == 0)
      if (not busy) and (is_attached_sub or is_idle_non_flag) then
        pool[#pool + 1] = ld
      end
    end
  end
  if #pool == 0 then return 0 end

  -- Collect armies needing generals by priority
  local needs = {}
  for id, lg in pairs(legions or {}) do
    local a = alive[id]
    if a and a.leader == nil and a.attached_to == nil and hq.can_take_orders(a) then
      local prio = 0
      local mode = "combat"
      if hq.has_flag(a, "sieging") then
        prio = 300 + (tonumber(a.regiments) or 0)
        mode = "siege"
      elseif (a.route and #a.route > 0) or flagships[id] then
        prio = 200 + (tonumber(a.regiments) or 0)
        mode = "combat"
      else
        prio = 100 + (tonumber(a.regiments) or 0)
        mode = "combat"
      end
      needs[#needs + 1] = { army = a, prio = prio, mode = mode }
    end
  end
  table.sort(needs, function(x, y)
    if x.prio ~= y.prio then return x.prio > y.prio end
    return x.army.id < y.army.id
  end)

  local assigned = 0
  local used_ld = {}
  for _, n in ipairs(needs) do
    local best_ld, best_score = nil, -1
    for _, ld in ipairs(pool) do
      if not used_ld[ld.id] then
        local sc = (n.mode == "siege") and general_siege_score(ld) or general_combat_score(ld)
        if sc > best_score then
          best_score = sc
          best_ld = ld
        end
      end
    end
    if best_ld then
      local _, aerr = game.leader.assign(best_ld.id, n.army.id)
      if not aerr then
        used_ld[best_ld.id] = true
        assigned = assigned + 1
      end
    end
  end
  return assigned
end

return M

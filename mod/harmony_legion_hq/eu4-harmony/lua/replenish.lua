-- replenish.lua: Standard legion composition templates and distributed HQ recruit/rally/merge pipeline.
-- Issues at most 1 game.recruit.order per frame to respect Harmony's same-frame treasury/manpower check.
-- Lua 5.1 / 5.4 compatible.
local hq = require("hq")

local M = {}

M.MIN_TREASURY = 100
M.MIN_MANPOWER = 2000

M.DEFAULT_TEMPLATES = {
  guard = { inf = 20, cav = 4, art = 16 },
  field = { inf = 16, cav = 4, art = 12 },
  siege = { inf = 12, cav = 0, art = 15 },
  garrison = { inf = 12, cav = 2, art = 4 },
  suppress = { inf = 10, cav = 4, art = 2 },
  expedition = { inf = 10, cav = 2, art = 6 },
  reserve = { inf = 10, cav = 0, art = 0 },
}

local KIND_KEY = {
  infantry = "inf",
  cavalry = "cav",
  artillery = "art",
}

local SHORT_TO_KIND = {
  inf = "infantry",
  cav = "cavalry",
  art = "artillery",
}

function M.default_template(role)
  local base = M.DEFAULT_TEMPLATES[role] or M.DEFAULT_TEMPLATES.field
  return { inf = base.inf, cav = base.cav, art = base.art }
end

function M.ensure_template(legion)
  if type(legion.template) ~= "table" then
    legion.template = M.default_template(legion.role)
  else
    legion.template.inf = math.max(0, math.floor(tonumber(legion.template.inf) or 0))
    legion.template.cav = math.max(0, math.floor(tonumber(legion.template.cav) or 0))
    legion.template.art = math.max(0, math.floor(tonumber(legion.template.art) or 0))
  end
  return legion.template
end

function M.compute_deficit(army, tpl, in_flight)
  local units = (army and army.units) or {}
  in_flight = in_flight or {}
  local cur_inf = (tonumber(units.infantry) or 0) + (tonumber(in_flight.infantry) or 0)
  local cur_cav = (tonumber(units.cavalry) or 0) + (tonumber(in_flight.cavalry) or 0)
  local cur_art = (tonumber(units.artillery) or 0) + (tonumber(in_flight.artillery) or 0)

  local inf = math.max(0, (tonumber(tpl.inf) or 0) - cur_inf)
  local cav = math.max(0, (tonumber(tpl.cav) or 0) - cur_cav)
  local art = math.max(0, (tonumber(tpl.art) or 0) - cur_art)
  return { inf = inf, cav = cav, art = art, total = inf + cav + art }
end

-- Gather owned, player-controlled land provinces within radius 2 of HQ ordered by distance then active queue size.
function M.candidate_provinces(game, hq_pid, player, day)
  local dist, order = hq.bfs(game, hq_pid, 2, function(nid)
    return hq.is_owned_controlled_land(game, nid, player, day)
  end)

  local cands = {}
  for _, pid in ipairs(order) do
    local ok, snap = hq.is_owned_controlled_land(game, pid, player, day)
    if ok and snap then
      local q = 0
      for _, c in ipairs(snap.constructions or {}) do
        if type(c) == "table" and (tostring(c.kind or ""):find("unit") or tostring(c.kind or ""):find("land")) then
          q = q + 1
        end
      end
      cands[#cands + 1] = {
        pid = pid,
        dist = dist[pid] or 2,
        queue = q,
      }
    end
  end

  table.sort(cands, function(a, b)
    if a.dist ~= b.dist then return a.dist < b.dist end
    if a.queue ~= b.queue then return a.queue < b.queue end
    return a.pid < b.pid
  end)
  return cands
end

-- Start or refresh a replenishment job for one legion.
-- Returns (job_or_nil, status_tag, count_or_err)
function M.start_job(game, legion, hq_pid, player, existing_jobs, known_ids, day)
  if not legion or not hq_pid then return nil, "err", "no_hq" end
  local ok_hq = hq.is_owned_controlled_land(game, hq_pid, player, day)
  if not ok_hq then return nil, "err", "hq_not_controlled" end

  local army = game.army.get(legion.id)
  if not army or army.kind ~= "army" then return nil, "err", "no_army" end

  local tpl = M.ensure_template(legion)
  local prev = existing_jobs[legion.id]
  local in_flight = { infantry = 0, cavalry = 0, artillery = 0 }
  if prev then
    for k, v in pairs(prev.ordered or {}) do in_flight[k] = (in_flight[k] or 0) + v end
  end

  local def = M.compute_deficit(army, tpl, in_flight)
  if def.total <= 0 then
    return nil, "full", 0
  end

  local cands = M.candidate_provinces(game, hq_pid, player, day)
  if #cands == 0 then return nil, "err", "no_provinces" end

  -- Build balanced queue across candidate provinces (round-robin load balancing)
  local queue = {}
  local idx = 1
  local function push_kind(kind, count)
    for _ = 1, count do
      local c = cands[((idx - 1) % #cands) + 1]
      queue[#queue + 1] = { pid = c.pid, kind = kind }
      idx = idx + 1
    end
  end
  push_kind("infantry", def.inf)
  push_kind("cavalry", def.cav)
  push_kind("artillery", def.art)

  local zone = {}
  for _, c in ipairs(cands) do zone[c.pid] = true end

  -- Track known army IDs so newly spawned recruits are cleanly claimed
  local seen = {}
  for k, v in pairs(known_ids or {}) do seen[k] = v end

  local job = {
    legion_id = legion.id,
    hq = hq_pid,
    zone = zone,
    queue = queue,
    cursor = 1,
    ordered = { infantry = 0, cavalry = 0, artillery = 0 },
    needed = { infantry = def.inf, cavalry = def.cav, artillery = def.art },
    merged = 0,
    started_day = day,
    last_error = nil,
  }
  existing_jobs[legion.id] = job
  return job, "started", def.total
end

local function is_kind_allowed(options, kind)
  for _, opt in ipairs(options or {}) do
    if opt.kind == kind then
      return opt.allowed == true
    end
  end
  return false
end

-- Execute at most ONE game.recruit.order per frame across all active jobs.
-- Returns true if an order was issued, false otherwise.
function M.step_recruit(game, jobs, player, day)
  local has_pending = false
  local job_ids = {}
  for id, j in pairs(jobs) do
    if j.cursor <= #j.queue then
      has_pending = true
      job_ids[#job_ids + 1] = id
    end
  end
  if not has_pending then return false end
  table.sort(job_ids)

  local cinfo = game.country.get(player)
  if cinfo then
    if type(cinfo.treasury) == "number" and cinfo.treasury < M.MIN_TREASURY then
      return false
    end
    if type(cinfo.manpower) == "number" and cinfo.manpower < M.MIN_MANPOWER then
      return false
    end
  end

  for _, id in ipairs(job_ids) do
    local job = jobs[id]
    local item = job.queue[job.cursor]
    if item then
      local opts, oerr = game.recruit.options(item.pid)
      if not oerr and is_kind_allowed(opts, item.kind) then
        local _, rerr = game.recruit.order(item.pid, item.kind)
        if not rerr then
          job.cursor = job.cursor + 1
          job.ordered[item.kind] = (job.ordered[item.kind] or 0) + 1
          job.last_error = nil
          hq.invalidate_province(item.pid)
          return true
        else
          job.last_error = tostring(rerr.message or rerr.code or "recruit_failed")
          job.cursor = job.cursor + 1
          return false
        end
      else
        job.last_error = "recruit_disallowed"
        job.cursor = job.cursor + 1
        return false
      end
    end
  end
  return false
end

local function stack_matches_need(army, need)
  local units = army.units or {}
  for kind, count in pairs(units) do
    if (tonumber(count) or 0) > 0 and (need[kind] or 0) <= 0 then
      return false
    end
  end
  return (tonumber(army.regiments) or 0) > 0
end

local function subtract_need(need, army)
  for kind, count in pairs(army.units or {}) do
    if need[kind] then
      need[kind] = math.max(0, need[kind] - (tonumber(count) or 0))
    end
  end
end

local function total_needed(need)
  return (need.infantry or 0) + (need.cavalry or 0) + (need.artillery or 0)
end

-- Claim newly spawned recruit stacks near a job's HQ, march them to rally point, and merge into the target legion.
-- Target legion ID is ALWAYS placed FIRST in game.army.merge({ target_id, recruit_id }) to preserve name/leader/HQ.
function M.tick_rally_and_merge(game, jobs, legions, claimed_recruits, day)
  local any_job = false
  for _ in pairs(jobs) do any_job = true; break end
  if not any_job then return 0 end

  local list = game.army.list() or {}
  local by_id = {}
  for _, a in ipairs(list) do
    if a.kind == "army" then by_id[a.id] = a end
  end

  local merged_count = 0

  -- 1. Match unregistered small stacks inside each job's HQ zone
  for _, a in ipairs(list) do
    if a.kind == "army" and not legions[a.id] and not claimed_recruits[a.id] then
      for target_id, job in pairs(jobs) do
        if job.zone[a.province] and total_needed(job.needed) > 0 and stack_matches_need(a, job.needed) then
          claimed_recruits[a.id] = target_id
          break
        end
      end
    end
  end

  -- 2. Move or merge claimed recruits
  for rid, target_id in pairs(claimed_recruits) do
    local r = by_id[rid]
    local job = jobs[target_id]
    local t = by_id[target_id]
    if not r or not job or not t then
      claimed_recruits[rid] = nil
    else
      local rally = job.zone[t.province] and t.province or job.hq
      if r.province == t.province and hq.can_take_orders(r) and hq.can_take_orders(t) then
        if hq.is_drilling(t) then
          pcall(game.army.stop_drill, target_id)
        end
        local _, merr = game.army.merge({ target_id, rid })
        if not merr then
          subtract_need(job.needed, r)
          job.merged = job.merged + (tonumber(r.regiments) or 1)
          claimed_recruits[rid] = nil
          merged_count = merged_count + 1
        end
      elseif r.province ~= rally and hq.can_take_orders(r) and (not r.route or #r.route == 0) then
        pcall(game.army.move, rid, rally)
      end
    end
  end

  -- 3. Clean up completed jobs (all queue orders issued, no claimed recruits left, all needs satisfied or timed out)
  for target_id, job in pairs(jobs) do
    if not legions[target_id] or not by_id[target_id] then
      jobs[target_id] = nil
    elseif job.cursor > #job.queue then
      local has_claimed = false
      for _, tid in pairs(claimed_recruits) do
        if tid == target_id then has_claimed = true; break end
      end
      if (not has_claimed and total_needed(job.needed) <= 0) or (not has_claimed and (day - job.started_day) >= 180) then
        jobs[target_id] = nil
      end
    end
  end

  return merged_count
end

return M

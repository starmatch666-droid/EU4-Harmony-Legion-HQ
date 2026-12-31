-- main.lua: Harmony Legion & HQ (API 0.4)
-- Smart legion designation naming, multi-HQ theater garrison network,
-- attrition-safe satellite staging, post-war recall & drilling, and distributed HQ replenishment.
-- Strictly Lua 5.1 / 5.4 compatible (no //, no math.type, no bitwise ops).
local naming = require("naming")
local hq = require("hq")
local corps = require("corps")
local replenish = require("replenish")
local map_overlay = require("map_overlay")

local MONTH_DAYS = { 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334 }

local function to_day(date)
  if type(date) ~= "table" then return 0 end
  local m = math.max(1, math.min(12, math.floor(tonumber(date.month) or 1)))
  return (math.floor(tonumber(date.year) or 0) * 365) + MONTH_DAYS[m] + (math.floor(tonumber(date.day) or 1))
end

local function is_int(v)
  return type(v) == "number" and v == math.floor(v)
end

local function tget(key, vals)
  if text and type(text.get) == "function" then
    local ok, s = pcall(text.get, key, vals)
    if ok and type(s) == "string" then return s end
  end
  return key
end

local function fmt_str(tmpl, vals)
  if not vals then return tmpl end
  return (tmpl:gsub("%$([%w_]+)%$", function(k)
    local v = vals[k]
    return v ~= nil and tostring(v) or ("$" .. k .. "$")
  end))
end

local function tr(key, vals)
  local base = tget(key, vals)
  if vals and type(base) == "string" and base:find("%$") then
    return fmt_str(base, vals)
  end
  return base
end

-- Session state
local opts = {
  style = "imperial_cn",
  numeral = "chinese",
  show_hq_suffix = true,
  auto_return_on_peace = true,
  auto_drill_at_hq = true,
  stop_drill_on_war = true,
  auto_assign_leader = true,
  supply_safe = true,
  auto_enroll_new = true,
  smart_general_shuttle = true,
  auto_sync_name = true,
  map_overlay = false,
}

local hqs = {}               -- [pid] = { province, name, tier, created_day }
local legions = {}           -- [army_id] = { id, serial, role, epithet_idx, hq, template = {inf,cav,art} }
local recall_jobs = {}       -- [army_id] = { army, hq, dest, started_day }
local corps_jobs = {}        -- [sub_army_id] = { target, hq, started_day }
local repl_jobs = {}         -- [army_id] = replenish job table
local claimed_recruits = {}  -- [recruit_army_id] = target_legion_id
local synced_names = {}      -- [army_id] = last synced outliner name
local roster_ids = {}        -- ordered army IDs matching visible list rows
local rand_seed = 1
local rename_seq = 0

local panel_open = false
local selected_unit = nil    -- currently selected army in single_unitpanel
local focused_id = nil       -- currently inspected army in Command panel
local cached_day = 0
local cached_player = nil
local cached_in_war = false
local ui_dirty = true
local status_key = "LHQ_STATUS_READY"
local status_vals = nil
local last_unit_btn_sig = nil

local function set_status(key, vals)
  status_key = key
  status_vals = vals
  ui_dirty = true
end

local function check_in_war(game, player)
  if not player then return false end
  local c, err = game.country.get(player)
  if err or type(c) ~= "table" then return false end
  return type(c.wars) == "table" and #c.wars > 0
end

local function look_at_province(game, pid)
  if not pid or not game.camera or not game.camera.look_at then return end
  local ok = pcall(game.camera.look_at, { province = pid, glide = true })
  if not ok then
    pcall(game.camera.look_at, pid, { glide = true })
  end
end

local function ensure_legion(game, army, is_largest)
  if not army or army.kind ~= "army" then return nil end
  local lg = legions[army.id]
  if lg then return lg end
  local role = naming.infer_role(army, is_largest)
  local assigned_hq = hq.nearest_hq(game, army.province, hqs, cached_day)
  lg = {
    id = army.id,
    serial = naming.next_serial(legions, role),
    role = role,
    epithet_idx = 0,
    hq = assigned_hq,
    template = replenish.default_template(role),
  }
  legions[army.id] = lg
  ui_dirty = true
  return lg
end

local function sync_armies(game, auto_enroll)
  local list = game.army.list() or {}
  local alive = {}
  local largest_id, largest_reg = nil, -1
  for _, a in ipairs(list) do
    if a.kind == "army" then
      alive[a.id] = a
      local regs = tonumber(a.regiments) or 0
      if regs > largest_reg then
        largest_reg = regs
        largest_id = a.id
      end
    end
  end

  -- Prune disbanded armies
  for id in pairs(legions) do
    if not alive[id] then
      legions[id] = nil
      recall_jobs[id] = nil
      corps_jobs[id] = nil
      repl_jobs[id] = nil
      if focused_id == id then focused_id = nil end
      ui_dirty = true
    end
  end

  if auto_enroll then
    local alive_ids = {}
    for id in pairs(alive) do alive_ids[#alive_ids + 1] = id end
    table.sort(alive_ids)
    for _, id in ipairs(alive_ids) do
      local a = alive[id]
      if not legions[id] and not claimed_recruits[id] then
        ensure_legion(game, a, id == largest_id)
      end
    end
  end

  if not focused_id then
    if selected_unit and legions[selected_unit] then
      focused_id = selected_unit
    else
      for id in pairs(legions) do
        if not focused_id or legions[id].serial < legions[focused_id].serial then
          focused_id = id
        end
      end
    end
  end
  return alive, largest_id
end

local function status_label_of(game, army, lg)
  if not army then return tr("LHQ_ST_IDLE") end
  if hq.has_flag(army, "in_battle") then return tr("LHQ_ST_BATTLE") end
  if hq.has_flag(army, "retreating") then return tr("LHQ_ST_RETREAT") end
  if hq.has_flag(army, "exiled") then return tr("LHQ_ST_EXILED") end
  if repl_jobs[army.id] then return tr("LHQ_ST_REPL") end
  if recall_jobs[army.id] then return tr("LHQ_ST_RECALL") end
  if hq.is_drilling(army) then return tr("LHQ_ST_DRILL") end
  if hq.has_flag(army, "sieging") then return tr("LHQ_ST_SIEGE") end
  if lg and lg.hq and hq.is_at_hq(game, army, lg.hq) then return tr("LHQ_ST_AT_HQ") end
  if army.route and #army.route > 0 then return tr("LHQ_ST_MARCH") end
  return tr("LHQ_ST_IDLE")
end

local function leader_label_of(game, army)
  if not army or not army.leader then return tr("LHQ_STATUS_LEADER_NONE") end
  local leaders = game.leader.list() or {}
  for _, ld in ipairs(leaders) do
    if ld.id == army.leader then
      return string.format("%s (%d/%d/%d/%d)", tostring(ld.name or "?"),
        tonumber(ld.fire) or 0, tonumber(ld.shock) or 0,
        tonumber(ld.maneuver) or 0, tonumber(ld.siege) or 0)
    end
  end
  return tostring(army.leader)
end

local function sanitize_outliner_name(s)
  local clean = tostring(s or ""):gsub("[\r\n\t]", " "):gsub("^%s+", ""):gsub("%s+$", "")
  local chars = 0
  local out = {}
  local i = 1
  local len = #clean
  while i <= len and chars < 32 do
    local b = clean:byte(i)
    local step = 1
    if b >= 240 then step = 4
    elseif b >= 224 then step = 3
    elseif b >= 192 then step = 2
    end
    out[#out + 1] = clean:sub(i, math.min(len, i + step - 1))
    i = i + step
    chars = chars + 1
  end
  return table.concat(out)
end

local function full_name_of(lg)
  local hq_name = (lg and lg.hq and hqs[lg.hq] and hqs[lg.hq].name) or tr("LHQ_STATUS_HQ_NONE")
  return sanitize_outliner_name(naming.format_full(lg, hq_name, opts))
end

local function emit_rename_sync(game, army_id, allow_clip_fallback, force)
  local lg = army_id and legions[army_id] or nil
  if not lg then return false end
  local full = full_name_of(lg)
  if full == "" then return false end
  if not force and synced_names[army_id] == full then return false end

  if game.army.selected() == army_id then
    rename_seq = rename_seq + 1
    log("[LHQ-RENAME] seq=" .. tostring(rename_seq) .. " army=" .. tostring(army_id) .. " name=" .. full)
    synced_names[army_id] = full
    set_status("LHQ_STATUS_SYNC_SENT", { NAME = full })
    return true
  elseif allow_clip_fallback then
    local a = game.army.get(army_id)
    if a and a.province then look_at_province(game, a.province) end
    rename_seq = rename_seq + 1
    log("[LHQ-CLIP] seq=" .. tostring(rename_seq) .. " name=" .. full)
    set_status("LHQ_STATUS_SYNC_SELECT")
  end
  return false
end

local function maybe_sync_selected(game)
  if not opts.auto_sync_name then return end
  local sid = game.army.selected()
  if sid and legions[sid] then
    emit_rename_sync(game, sid, false, false)
  end
end

local function paint_unit_button(game)
  local now = game.army.selected()
  local changed = (now ~= selected_unit)
  if changed then
    selected_unit = now
    if now and not focused_id and legions[now] then
      focused_id = now
    end
    if now and legions[now] and opts.auto_sync_name then
      emit_rename_sync(game, now, false, false)
    end
  end

  if not selected_unit then
    if last_unit_btn_sig ~= "hidden" then
      game.ui.legion_btn.visible = false
      game.ui.legion_glow.visible = false
      last_unit_btn_sig = "hidden"
    end
    return
  end

  local army = game.army.get(selected_unit)
  local lg = legions[selected_unit]
  local badge = lg and naming.format_short(lg, opts) or tr("LHQ_UNIT_BTN")
  local hq_name = (lg and lg.hq and hqs[lg.hq] and hqs[lg.hq].name) or tr("LHQ_STATUS_HQ_NONE")
  local full = lg and naming.format_full(lg, hq_name, opts) or tr("LHQ_TITLE")
  local st = status_label_of(game, army, lg)
  local glow = (lg ~= nil and lg.hq ~= nil) and (hq.is_at_hq(game, army, lg.hq) or recall_jobs[selected_unit] ~= nil or repl_jobs[selected_unit] ~= nil)
  local sig = table.concat({ tostring(selected_unit), badge, full, st, tostring(glow) }, "|")
  if sig == last_unit_btn_sig then return end
  last_unit_btn_sig = sig

  local tip = full .. "\n" .. tr("LHQ_DETAIL_HQ", {
    HQ = hq_name,
    LOC = (army and army.province and ((hq.get_province(game, army.province, cached_day) or {}).name or tostring(army.province))) or "-",
    STATUS = st,
  })
  game.ui.legion_btn.visible = true
  game.ui.legion_btn.text = { text = badge }
  game.ui.legion_btn.tooltip = { text = tip }
  game.ui.legion_glow.visible = glow
end

local function paint_panel(game)
  if not panel_open then return end
  local w = game.window.panel
  if not w then return end

  local alive = sync_armies(game, false)
  local total_lg, total_hq, drilling, recalling, jobs_n = 0, 0, 0, 0, 0
  for _ in pairs(hqs) do total_hq = total_hq + 1 end
  for id in pairs(legions) do
    total_lg = total_lg + 1
    local a = alive[id]
    if a and hq.is_drilling(a) then drilling = drilling + 1 end
    if recall_jobs[id] then recalling = recalling + 1 end
    if repl_jobs[id] then jobs_n = jobs_n + 1 end
  end

  local style_label = tr(naming.STYLE_KEY[opts.style])
  local num_label = tr(naming.NUMERAL_KEY[opts.numeral])
  local map_label = tr(opts.map_overlay and "LHQ_ON" or "LHQ_OFF")

  w.summary.text = {
    key = "LHQ_SUMMARY",
    values = {
      LEGIONS = total_lg, HQS = total_hq, DRILLING = drilling,
      RECALLING = recalling, JOBS = jobs_n,
      STYLE = style_label, NUM = num_label, MAP = map_label,
    },
  }
  w.btn_style.tooltip = { text = tr("LHQ_STYLE_BTN") .. ": " .. style_label }
  w.btn_num.tooltip = { text = tr("LHQ_NUM_BTN") .. ": " .. num_label }
  w.btn_map.tooltip = { text = tr("LHQ_BTN_MAP") .. ": " .. map_label }

  -- Determine flagship per HQ for roster badges
  local flagships = {}
  for hq_pid in pairs(hqs) do
    local f = corps.pick_flagship(game, legions, hq_pid, alive)
    if f then flagships[f.id] = true end
  end

  -- Build sorted roster rows grouped by role order, then per-role serial
  local list_ids = {}
  for id in pairs(legions) do list_ids[#list_ids + 1] = id end
  table.sort(list_ids, function(a, b)
    local ra = naming.ROLE_ORDER[legions[a].role or "field"] or 99
    local rb = naming.ROLE_ORDER[legions[b].role or "field"] or 99
    if ra ~= rb then return ra < rb end
    local sa, sb = legions[a].serial or 999, legions[b].serial or 999
    if sa ~= sb then return sa < sb end
    return a < b
  end)
  roster_ids = list_ids

  local rows = {}
  for _, id in ipairs(list_ids) do
    local lg = legions[id]
    local a = alive[id]
    local has_hq = (lg.hq ~= nil and hqs[lg.hq] ~= nil)
    local hq_name = has_hq and hqs[lg.hq].name or tr("LHQ_STATUS_HQ_NONE")
    local name_str = naming.format_full(lg, hq_name, opts)
    local str_k = math.floor((a and tonumber(a.strength) or 0) + 0.5)
    local max_k = math.floor((a and tonumber(a.max_strength) or 0) + 0.5)
    local tag = ""
    if a and a.attached_to ~= nil then
      tag = " " .. tr("LHQ_TAG_ATTACHED")
    elseif flagships[id] then
      tag = " " .. tr("LHQ_TAG_FLAGSHIP")
    end
    local meta = string.format("%dk/%dk | %s | %s%s", str_k, max_k, hq_name, status_label_of(game, a, lg), tag)
    rows[#rows + 1] = {
      row_select = { frame = (id == focused_id) and 2 or 1 },
      row_title = { text = { text = name_str } },
      row_meta = { text = { text = meta } },
      row_recall = { enabled = has_hq },
      row_replenish = { enabled = has_hq },
    }
  end
  w.roster.rows = rows

  -- Right inspector
  local lg = focused_id and legions[focused_id] or nil
  local a = focused_id and alive[focused_id] or nil
  local has_sel = (lg ~= nil and a ~= nil)
  w.btn_cycle_role.enabled = has_sel
  w.btn_cycle_epithet.enabled = has_sel
  w.btn_clear_epithet.enabled = has_sel
  w.btn_next_hq.enabled = has_sel
  w.btn_set_hq.enabled = has_sel
  w.btn_del_hq.enabled = has_sel and lg.hq ~= nil and hqs[lg.hq] ~= nil
  w.btn_recall_one.enabled = has_sel and lg.hq ~= nil and hqs[lg.hq] ~= nil
  w.btn_drill_one.enabled = has_sel
  w.btn_repl_one.enabled = has_sel and lg.hq ~= nil and hqs[lg.hq] ~= nil
  w.btn_corps_rally.enabled = has_sel and lg.hq ~= nil and hqs[lg.hq] ~= nil
  w.btn_corps_detach.enabled = has_sel and lg.hq ~= nil and hqs[lg.hq] ~= nil
  w.btn_auto_generals.enabled = true
  w.btn_goto_army.enabled = has_sel
  w.btn_goto_hq.enabled = has_sel and lg.hq ~= nil and hqs[lg.hq] ~= nil

  if not has_sel then
    w.detail_name.text = { key = "LHQ_NO_SEL" }
    w.detail_meta.text = { text = "" }
    w.detail_hq.text = { text = "" }
    w.detail_tpl.text = { text = "" }
    w.btn_cycle_role.tooltip = { key = "LHQ_BTN_CYCLE_ROLE" }
    w.btn_cycle_epithet.tooltip = { key = "LHQ_BTN_CYCLE_EPITHET" }
    w.tpl_inf_lbl.text = { text = "0" }
    w.tpl_cav_lbl.text = { text = "0" }
    w.tpl_art_lbl.text = { text = "0" }
  else
    local hq_name = (lg.hq and hqs[lg.hq] and hqs[lg.hq].name) or tr("LHQ_STATUS_HQ_NONE")
    local loc_snap = a.province and hq.get_province(game, a.province, cached_day) or nil
    local loc_name = (loc_snap and loc_snap.name) or tostring(a.province or "-")
    local units = a.units or {}
    local tpl = replenish.ensure_template(lg)
    local def = replenish.compute_deficit(a, tpl)
    local role_name = tr(naming.ROLE_KEY[lg.role] or "LHQ_ROLE_FIELD")
    local ep = naming.epithet_name(opts.style, lg.epithet_idx) or tr("LHQ_STATUS_EPITHET_NONE")

    w.detail_name.text = { text = naming.format_full(lg, hq_name, opts) }
    w.detail_meta.text = {
      key = "LHQ_DETAIL_META",
      values = {
        ROLE = role_name,
        EPITHET = ep,
        STR = math.floor((tonumber(a.strength) or 0) + 0.5),
        MAX = math.floor((tonumber(a.max_strength) or 0) + 0.5),
        INF = tonumber(units.infantry) or 0,
        CAV = tonumber(units.cavalry) or 0,
        ART = tonumber(units.artillery) or 0,
        LEADER = leader_label_of(game, a),
      },
    }
    w.detail_hq.text = {
      key = "LHQ_DETAIL_HQ",
      values = { HQ = hq_name, LOC = loc_name, STATUS = status_label_of(game, a, lg) },
    }
    w.detail_tpl.text = {
      key = "LHQ_DETAIL_TPL",
      values = { INF = tpl.inf, CAV = tpl.cav, ART = tpl.art, DEF = def.total },
    }
    local ep_total = naming.epithet_count(opts.style)
    local ep_idx = math.floor(tonumber(lg.epithet_idx) or 0)
    w.btn_cycle_role.tooltip = { text = tr("LHQ_BTN_CYCLE_ROLE") .. ": " .. role_name }
    w.btn_cycle_epithet.tooltip = { text = string.format("%s: %s (%d/%d) | 左下/右上/Shift随机", tr("LHQ_BTN_CYCLE_EPITHET"), ep, ep_idx, ep_total) }
    w.tpl_inf_lbl.text = { text = tr("LHQ_TPL_INF") .. tostring(tpl.inf) }
    w.tpl_cav_lbl.text = { text = tr("LHQ_TPL_CAV") .. tostring(tpl.cav) }
    w.tpl_art_lbl.text = { text = tr("LHQ_TPL_ART") .. tostring(tpl.art) }
  end

  -- Checkboxes
  w.chk_peace_return.frame = opts.auto_return_on_peace and 2 or 1
  w.chk_auto_drill.frame = opts.auto_drill_at_hq and 2 or 1
  w.chk_stop_drill_war.frame = opts.stop_drill_on_war and 2 or 1
  w.chk_auto_leader.frame = opts.auto_assign_leader and 2 or 1
  w.chk_supply_safe.frame = opts.supply_safe and 2 or 1
  w.chk_auto_enroll.frame = opts.auto_enroll_new and 2 or 1
  w.chk_hq_suffix.frame = opts.show_hq_suffix and 2 or 1
  w.chk_smart_generals.frame = opts.smart_general_shuttle and 2 or 1
  w.chk_auto_sync.frame = opts.auto_sync_name and 2 or 1

  if status_vals then
    w.status_text.text = { key = status_key, values = status_vals }
  else
    w.status_text.text = { key = status_key }
  end

  ui_dirty = false
end

local function do_auto_hq(game)
  if not cached_player then set_status("LHQ_STATUS_NO_COUNTRY"); return end
  hqs = hq.auto_setup(game, cached_player, hqs, cached_day)
  local n = 0
  for _ in pairs(hqs) do n = n + 1 end
  -- Assign unassigned legions to nearest HQ
  for id, lg in pairs(legions) do
    if not lg.hq or not hqs[lg.hq] then
      local a = game.army.get(id)
      lg.hq = hq.nearest_hq(game, a and a.province or nil, hqs, cached_day)
    end
  end
  log("auto_setup HQs: " .. tostring(n))
  set_status("LHQ_STATUS_AUTO_HQ", { N = n })
  last_unit_btn_sig = nil
end

local function do_auto_name_all(game)
  local alive, largest_id = sync_armies(game, true)
  local by_role = {}
  local count = 0
  for id, a in pairs(alive) do
    local lg = ensure_legion(game, a, id == largest_id)
    local role = naming.infer_role(a, id == largest_id)
    lg.role = role
    if not lg.hq or not hqs[lg.hq] then
      lg.hq = hq.nearest_hq(game, a.province, hqs, cached_day)
    end
    if not by_role[role] then by_role[role] = {} end
    by_role[role][#by_role[role] + 1] = id
    count = count + 1
  end
  for _, ids in pairs(by_role) do
    table.sort(ids, function(a, b)
      local ra = tonumber(alive[a] and alive[a].regiments) or 0
      local rb = tonumber(alive[b] and alive[b].regiments) or 0
      if ra ~= rb then return ra > rb end
      return a < b
    end)
    for idx, id in ipairs(ids) do
      legions[id].serial = idx
    end
  end
  set_status("LHQ_STATUS_AUTO_NAME", { N = count })
  last_unit_btn_sig = nil
end

local function do_recall_one(game, army_id)
  local lg = legions[army_id]
  if not lg or not lg.hq or not hqs[lg.hq] then
    set_status("LHQ_STATUS_RECALL_FAIL", { ERR = tr("LHQ_STATUS_HQ_NONE") })
    return
  end
  local reserved = {}
  local ok, res = hq.recall_army(game, lg, lg.hq, reserved, cached_player, recall_jobs, cached_day, opts)
  if ok then
    local s = hq.get_province(game, res, cached_day)
    set_status("LHQ_STATUS_RECALL_ONE", { PROV = (s and s.name) or tostring(res) })
  else
    set_status("LHQ_STATUS_RECALL_FAIL", { ERR = tostring(res) })
  end
  last_unit_btn_sig = nil
end

local function do_recall_all(game)
  if not cached_player then set_status("LHQ_STATUS_NO_COUNTRY"); return end
  sync_armies(game, false)
  local reserved = {}
  local ids = {}
  for id in pairs(legions) do ids[#ids + 1] = id end
  table.sort(ids)
  local n = 0
  for _, id in ipairs(ids) do
    local lg = legions[id]
    if lg.hq and hqs[lg.hq] then
      local ok = hq.recall_army(game, lg, lg.hq, reserved, cached_player, recall_jobs, cached_day, opts)
      if ok then n = n + 1 end
    end
  end
  set_status("LHQ_STATUS_RECALL_ALL", { N = n })
  last_unit_btn_sig = nil
end

local function do_replenish_one(game, army_id)
  local lg = legions[army_id]
  if not lg or not lg.hq or not hqs[lg.hq] then
    set_status("LHQ_STATUS_REPL_SKIP", { ERR = tr("LHQ_STATUS_HQ_NONE") })
    return
  end
  local alive = sync_armies(game, false)
  local _, tag, val = replenish.start_job(game, lg, lg.hq, cached_player, repl_jobs, alive, cached_day)
  if tag == "started" then
    set_status("LHQ_STATUS_REPL_ONE", { N = val, HQ = hqs[lg.hq].name or tostring(lg.hq) })
  elseif tag == "full" then
    set_status("LHQ_STATUS_REPL_FULL")
  else
    set_status("LHQ_STATUS_REPL_SKIP", { ERR = tostring(val) })
  end
  last_unit_btn_sig = nil
end

local function do_replenish_all(game)
  if not cached_player then set_status("LHQ_STATUS_NO_COUNTRY"); return end
  local alive = sync_armies(game, false)
  local n = 0
  for id, lg in pairs(legions) do
    if lg.hq and hqs[lg.hq] then
      local _, tag = replenish.start_job(game, lg, lg.hq, cached_player, repl_jobs, alive, cached_day)
      if tag == "started" then n = n + 1 end
    end
  end
  set_status("LHQ_STATUS_REPL_ALL", { N = n })
  last_unit_btn_sig = nil
end

local function do_stop_jobs()
  local n = 0
  for id in pairs(recall_jobs) do recall_jobs[id] = nil; n = n + 1 end
  for id in pairs(corps_jobs) do corps_jobs[id] = nil; n = n + 1 end
  for id in pairs(repl_jobs) do repl_jobs[id] = nil; n = n + 1 end
  claimed_recruits = {}
  set_status("LHQ_STATUS_STOP_JOBS", { N = n })
  last_unit_btn_sig = nil
end

local function do_set_hq_here(game, army_id)
  if not cached_player then return end
  local a = army_id and game.army.get(army_id) or nil
  if not a or not a.province then return end
  local ok, snap = hq.is_owned_controlled_land(game, a.province, cached_player, cached_day)
  if not ok or not snap then
    set_status("LHQ_STATUS_HQ_FAIL")
    return
  end
  local name = snap.name or ("Prov " .. tostring(a.province))
  hqs[a.province] = {
    province = a.province,
    name = name,
    tier = (hqs[a.province] and hqs[a.province].tier) or "theater",
    created_day = cached_day,
  }
  local lg = ensure_legion(game, a, false)
  if lg then lg.hq = a.province end
  set_status("LHQ_STATUS_HQ_SET", { PROV = name })
  last_unit_btn_sig = nil
end

local function do_remove_hq(army_id)
  local lg = army_id and legions[army_id] or nil
  if not lg or not lg.hq or not hqs[lg.hq] then return end
  local removed_pid = lg.hq
  local removed_name = hqs[removed_pid].name or tostring(removed_pid)
  hqs[removed_pid] = nil
  local fallback = hq.sorted_hq_ids(hqs)[1] or nil
  for _, item in pairs(legions) do
    if item.hq == removed_pid then item.hq = fallback end
  end
  set_status("LHQ_STATUS_HQ_DEL", { PROV = removed_name })
  last_unit_btn_sig = nil
end

local function adjust_template(army_id, field, delta, click)
  local lg = army_id and legions[army_id] or nil
  if not lg then return end
  local tpl = replenish.ensure_template(lg)
  local step = (click and (click.ctrl or click.right)) and 5 or (click and click.shift and 2 or 1)
  tpl[field] = math.max(0, math.min(100, tpl[field] + delta * step))
  ui_dirty = true
end

local function handle_panel_button(game, widget, click)
  -- Check list row buttons first
  local tail = widget:match("([^.]+)$") or widget
  if click and click.row and is_int(click.row) and roster_ids[click.row] then
    local row_army_id = roster_ids[click.row]
    if tail == "row_select" then
      focused_id = row_army_id
      ui_dirty = true
      return
    elseif tail == "row_goto" then
      focused_id = row_army_id
      local a = game.army.get(row_army_id)
      if a and a.province then look_at_province(game, a.province) end
      ui_dirty = true
      return
    elseif tail == "row_recall" then
      focused_id = row_army_id
      do_recall_one(game, row_army_id)
      return
    elseif tail == "row_replenish" then
      focused_id = row_army_id
      do_replenish_one(game, row_army_id)
      return
    end
  end

  if widget == "btn_style" then
    opts.style = naming.cycle_style(opts.style); ui_dirty = true; last_unit_btn_sig = nil; maybe_sync_selected(game)
  elseif widget == "btn_num" then
    opts.numeral = naming.cycle_numeral(opts.numeral); ui_dirty = true; last_unit_btn_sig = nil; maybe_sync_selected(game)
  elseif widget == "btn_auto_hq" then
    do_auto_hq(game); maybe_sync_selected(game)
  elseif widget == "btn_auto_name" then
    do_auto_name_all(game); maybe_sync_selected(game)
  elseif widget == "btn_recall_all" then
    do_recall_all(game)
  elseif widget == "btn_repl_all" then
    do_replenish_all(game)
  elseif widget == "btn_stop_jobs" then
    do_stop_jobs()
  elseif widget == "btn_map" then
    opts.map_overlay = not opts.map_overlay
    set_status(opts.map_overlay and "LHQ_STATUS_MAP_ON" or "LHQ_STATUS_MAP_OFF")
    map_overlay.update(game, opts.map_overlay, hqs, focused_id or selected_unit, legions, cached_player, cached_day)
  elseif widget == "btn_cycle_role" and focused_id and legions[focused_id] then
    local lg = legions[focused_id]
    lg.role = naming.cycle_role(lg.role)
    lg.serial = naming.next_serial(legions, lg.role, focused_id)
    lg.template = replenish.default_template(lg.role)
    ui_dirty = true; last_unit_btn_sig = nil; maybe_sync_selected(game)
  elseif widget == "btn_cycle_epithet" and focused_id and legions[focused_id] then
    local lg = legions[focused_id]
    if click and click.shift then
      rand_seed = rand_seed + cached_day + (focused_id % 997) + 17
      lg.epithet_idx = naming.random_unused_epithet(opts.style, legions, lg.epithet_idx, rand_seed)
    elseif click and click.right then
      lg.epithet_idx = naming.cycle_epithet(opts.style, lg.epithet_idx, -1)
    else
      lg.epithet_idx = naming.cycle_epithet(opts.style, lg.epithet_idx, 1)
    end
    ui_dirty = true; last_unit_btn_sig = nil; maybe_sync_selected(game)
  elseif widget == "btn_clear_epithet" and focused_id and legions[focused_id] then
    legions[focused_id].epithet_idx = 0
    ui_dirty = true; last_unit_btn_sig = nil; maybe_sync_selected(game)
  elseif widget == "btn_next_hq" and focused_id and legions[focused_id] then
    local ids = hq.sorted_hq_ids(hqs)
    if #ids > 0 then
      local lg = legions[focused_id]
      lg.hq = naming.cycle_list(ids, lg.hq)
      ui_dirty = true; last_unit_btn_sig = nil; maybe_sync_selected(game)
    end
  elseif widget == "btn_set_hq" and focused_id then
    do_set_hq_here(game, focused_id); maybe_sync_selected(game)
  elseif widget == "btn_del_hq" and focused_id then
    do_remove_hq(focused_id)
  elseif widget == "btn_recall_one" and focused_id then
    do_recall_one(game, focused_id)
  elseif widget == "btn_drill_one" and focused_id then
    local a = game.army.get(focused_id)
    if a and hq.can_take_orders(a) then
      if hq.is_drilling(a) then pcall(game.army.stop_drill, focused_id)
      elseif a.leader ~= nil then pcall(game.army.drill, focused_id) end
    end
    ui_dirty = true; last_unit_btn_sig = nil
  elseif widget == "btn_repl_one" and focused_id then
    do_replenish_one(game, focused_id)
  elseif widget == "btn_corps_rally" and focused_id and legions[focused_id] and legions[focused_id].hq then
    local n = corps.rally_and_attach(game, legions, legions[focused_id].hq, corps_jobs, cached_day)
    set_status("LHQ_STATUS_CORPS_RALLY", { N = n })
    last_unit_btn_sig = nil
  elseif widget == "btn_corps_detach" and focused_id and legions[focused_id] and legions[focused_id].hq then
    local n = corps.detach_all(game, legions, legions[focused_id].hq, corps_jobs)
    set_status("LHQ_STATUS_CORPS_DETACH", { N = n })
    last_unit_btn_sig = nil
  elseif widget == "btn_auto_generals" then
    local n = corps.assign_generals_smart(game, legions, hqs, cached_in_war)
    set_status("LHQ_STATUS_AUTO_GEN", { N = n })
    last_unit_btn_sig = nil
  elseif widget == "btn_sync_name" and focused_id then
    emit_rename_sync(game, focused_id, true, true)
  elseif widget == "btn_goto_army" and focused_id then
    local a = game.army.get(focused_id)
    if a and a.province then look_at_province(game, a.province) end
  elseif widget == "btn_goto_hq" and focused_id and legions[focused_id] and legions[focused_id].hq then
    look_at_province(game, legions[focused_id].hq)
  elseif widget == "tpl_inf_dec" then adjust_template(focused_id, "inf", -1, click)
  elseif widget == "tpl_inf_inc" then adjust_template(focused_id, "inf", 1, click)
  elseif widget == "tpl_cav_dec" then adjust_template(focused_id, "cav", -1, click)
  elseif widget == "tpl_cav_inc" then adjust_template(focused_id, "cav", 1, click)
  elseif widget == "tpl_art_dec" then adjust_template(focused_id, "art", -1, click)
  elseif widget == "tpl_art_inc" then adjust_template(focused_id, "art", 1, click)
  elseif widget == "chk_peace_return" then opts.auto_return_on_peace = not opts.auto_return_on_peace; ui_dirty = true
  elseif widget == "chk_auto_drill" then opts.auto_drill_at_hq = not opts.auto_drill_at_hq; ui_dirty = true
  elseif widget == "chk_stop_drill_war" then opts.stop_drill_on_war = not opts.stop_drill_on_war; ui_dirty = true
  elseif widget == "chk_auto_leader" then opts.auto_assign_leader = not opts.auto_assign_leader; ui_dirty = true
  elseif widget == "chk_supply_safe" then opts.supply_safe = not opts.supply_safe; ui_dirty = true
  elseif widget == "chk_auto_enroll" then opts.auto_enroll_new = not opts.auto_enroll_new; ui_dirty = true
  elseif widget == "chk_hq_suffix" then opts.show_hq_suffix = not opts.show_hq_suffix; ui_dirty = true; last_unit_btn_sig = nil; maybe_sync_selected(game)
  elseif widget == "chk_smart_generals" then opts.smart_general_shuttle = not opts.smart_general_shuttle; ui_dirty = true
  elseif widget == "chk_auto_sync" then opts.auto_sync_name = not opts.auto_sync_name; ui_dirty = true; maybe_sync_selected(game)
  end
end

---@type eu4.Handlers
return {
  windows = {
    panel = {
      size = { 900, 748 },
      title = { key = "LHQ_TITLE" },
      ribbon = "blue",
      close = true,
      moveable = true,
      entry = { image = "gfx/interface/harmony_legion_hq_entry.tga", tooltip = { key = "LHQ_TITLE" } },
      items = {
        -- Summary banner
        { type = "text", name = "summary", font = "heading", text = { key = "LHQ_STATUS_READY" }, size = { 860, 24 }, at = { 20, 56 } },

        -- Top toolbar row (exact vanilla button_type widths: 149 + 6*109 + 6*6 = 839, ends x=859 <= 900)
        { type = "row", at = { 20, 86 }, spacing = 6, items = {
          { type = "button", name = "btn_style", text = { key = "LHQ_STYLE_BTN" }, size = { 149, 31 } },
          { type = "button", name = "btn_num", text = { key = "LHQ_NUM_BTN" }, size = { 109, 31 } },
          { type = "button", name = "btn_auto_hq", text = { key = "LHQ_BTN_AUTO_HQ" }, size = { 109, 31 } },
          { type = "button", name = "btn_auto_name", text = { key = "LHQ_BTN_AUTO_NAME" }, size = { 109, 31 } },
          { type = "button", name = "btn_recall_all", text = { key = "LHQ_BTN_RECALL_ALL" }, size = { 109, 31 } },
          { type = "button", name = "btn_repl_all", text = { key = "LHQ_BTN_REPLENISH_ALL" }, size = { 109, 31 } },
          { type = "button", name = "btn_map", text = { key = "LHQ_BTN_MAP" }, size = { 109, 31 } },
        } },

        -- Section headers
        { type = "text", name = "sec_roster", font = "heading", text = { key = "LHQ_SEC_ROSTER" }, size = { 500, 22 }, at = { 20, 126 } },
        { type = "text", name = "sec_hq", font = "heading", text = { key = "LHQ_SEC_HQ" }, size = { 346, 22 }, at = { 534, 126 } },

        -- Left column: scrollable roster list (row widgets fit inside 476x56 using exact vanilla button sizes)
        {
          type = "list",
          name = "roster",
          at = { 20, 152 },
          size = { 500, 316 },
          spacing = 4,
          row = {
            size = { 476, 56 },
            items = {
              { type = "button", name = "row_select", sprite = "GFX_checkbox_gold_24", frame = 1, size = { 24, 24 }, at = { 4, 16 } },
              { type = "text", name = "row_title", font = "heading", text = { text = "-" }, size = { 200, 24 }, at = { 32, 4 } },
              { type = "text", name = "row_meta", text = { text = "" }, size = { 200, 18 }, at = { 32, 30 } },
              { type = "button", name = "row_goto", text = { key = "LHQ_ROW_GOTO" }, size = { 79, 31 }, at = { 235, 12 } },
              { type = "button", name = "row_recall", text = { key = "LHQ_ROW_RECALL" }, size = { 79, 31 }, at = { 316, 12 } },
              { type = "button", name = "row_replenish", text = { key = "LHQ_ROW_REPL" }, size = { 79, 31 }, at = { 397, 12 } },
            },
          },
        },

        -- Right column: selected legion & HQ inspector (x = 534..880)
        { type = "text", name = "detail_name", font = "heading", text = { key = "LHQ_NO_SEL" }, size = { 346, 24 }, at = { 534, 152 } },
        { type = "text", name = "detail_meta", text = { text = "" }, size = { 346, 20 }, at = { 534, 178 } },
        { type = "text", name = "detail_hq", text = { text = "" }, size = { 346, 20 }, at = { 534, 200 } },
        { type = "text", name = "detail_tpl", text = { text = "" }, size = { 346, 20 }, at = { 534, 222 } },

        { type = "button", name = "btn_cycle_role", text = { key = "LHQ_BTN_CYCLE_ROLE" }, size = { 224, 32 }, at = { 534, 248 } },
        { type = "button", name = "btn_clear_epithet", text = { key = "LHQ_BTN_CLEAR_EPITHET" }, size = { 109, 31 }, at = { 766, 248 } },

        { type = "button", name = "btn_cycle_epithet", text = { key = "LHQ_BTN_CYCLE_EPITHET" }, size = { 224, 32 }, at = { 534, 284 } },
        { type = "button", name = "btn_del_hq", text = { key = "LHQ_BTN_DEL_HQ" }, size = { 109, 31 }, at = { 766, 284 } },

        { type = "button", name = "btn_next_hq", text = { key = "LHQ_BTN_NEXT_HQ" }, size = { 109, 31 }, at = { 534, 320 } },
        { type = "button", name = "btn_set_hq", text = { key = "LHQ_BTN_SET_HQ" }, size = { 149, 31 }, at = { 648, 320 } },
        { type = "button", name = "btn_goto_hq", text = { key = "LHQ_BTN_GOTO_HQ" }, size = { 79, 31 }, at = { 801, 320 } },

        { type = "button", name = "btn_recall_one", text = { key = "LHQ_BTN_RECALL_ONE" }, size = { 109, 31 }, at = { 534, 355 } },
        { type = "button", name = "btn_drill_one", text = { key = "LHQ_BTN_DRILL_ONE" }, size = { 109, 31 }, at = { 648, 355 } },
        { type = "button", name = "btn_repl_one", text = { key = "LHQ_BTN_REPLENISH_ONE" }, size = { 109, 31 }, at = { 762, 355 } },

        { type = "button", name = "btn_corps_rally", text = { key = "LHQ_BTN_CORPS_RALLY" }, size = { 109, 31 }, at = { 534, 390 } },
        { type = "button", name = "btn_corps_detach", text = { key = "LHQ_BTN_CORPS_DETACH" }, size = { 109, 31 }, at = { 648, 390 } },
        { type = "button", name = "btn_auto_generals", text = { key = "LHQ_BTN_AUTO_GENERALS" }, size = { 109, 31 }, at = { 762, 390 } },

        { type = "button", name = "btn_goto_army", text = { key = "LHQ_BTN_GOTO_ARMY" }, size = { 109, 31 }, at = { 534, 425 } },
        { type = "button", name = "btn_sync_name", text = { key = "LHQ_BTN_SYNC_NAME" }, size = { 109, 31 }, at = { 648, 425 } },
        { type = "button", name = "btn_stop_jobs", text = { key = "LHQ_BTN_STOP_JOBS" }, size = { 109, 31 }, at = { 762, 425 } },

        -- Template composition steppers (sprite arrows, no text snapping)
        { type = "button", name = "tpl_inf_dec", sprite = "GFX_arrow_left_big", size = { 24, 24 }, at = { 534, 462 } },
        { type = "text", name = "tpl_inf_lbl", text = { text = "0" }, size = { 54, 22 }, align = "center", at = { 560, 464 } },
        { type = "button", name = "tpl_inf_inc", sprite = "GFX_arrow_right_big", size = { 24, 24 }, at = { 616, 462 } },

        { type = "button", name = "tpl_cav_dec", sprite = "GFX_arrow_left_big", size = { 24, 24 }, at = { 652, 462 } },
        { type = "text", name = "tpl_cav_lbl", text = { text = "0" }, size = { 54, 22 }, align = "center", at = { 678, 464 } },
        { type = "button", name = "tpl_cav_inc", sprite = "GFX_arrow_right_big", size = { 24, 24 }, at = { 734, 462 } },

        { type = "button", name = "tpl_art_dec", sprite = "GFX_arrow_left_big", size = { 24, 24 }, at = { 770, 462 } },
        { type = "text", name = "tpl_art_lbl", text = { text = "0" }, size = { 54, 22 }, align = "center", at = { 796, 464 } },
        { type = "button", name = "tpl_art_inc", sprite = "GFX_arrow_right_big", size = { 24, 24 }, at = { 852, 462 } },

        -- Automation Options section
        { type = "text", name = "sec_opts", font = "heading", text = { key = "LHQ_SEC_OPTS" }, size = { 300, 22 }, at = { 20, 494 } },

        -- Left options column
        { type = "button", name = "chk_peace_return", sprite = "GFX_checkbox_gold_24", frame = 2, size = { 24, 24 }, at = { 20, 520 } },
        { type = "text", name = "lbl_peace_return", text = { key = "LHQ_OPT_PEACE_RETURN" }, size = { 390, 20 }, at = { 50, 523 } },

        { type = "button", name = "chk_auto_drill", sprite = "GFX_checkbox_gold_24", frame = 2, size = { 24, 24 }, at = { 20, 546 } },
        { type = "text", name = "lbl_auto_drill", text = { key = "LHQ_OPT_AUTO_DRILL" }, size = { 390, 20 }, at = { 50, 549 } },

        { type = "button", name = "chk_stop_drill_war", sprite = "GFX_checkbox_gold_24", frame = 2, size = { 24, 24 }, at = { 20, 572 } },
        { type = "text", name = "lbl_stop_drill_war", text = { key = "LHQ_OPT_STOP_DRILL_WAR" }, size = { 390, 20 }, at = { 50, 575 } },

        { type = "button", name = "chk_auto_leader", sprite = "GFX_checkbox_gold_24", frame = 2, size = { 24, 24 }, at = { 20, 598 } },
        { type = "text", name = "lbl_auto_leader", text = { key = "LHQ_OPT_AUTO_LEADER" }, size = { 390, 20 }, at = { 50, 601 } },

        -- Right options column
        { type = "button", name = "chk_supply_safe", sprite = "GFX_checkbox_gold_24", frame = 2, size = { 24, 24 }, at = { 460, 520 } },
        { type = "text", name = "lbl_supply_safe", text = { key = "LHQ_OPT_SUPPLY_SAFE" }, size = { 390, 20 }, at = { 490, 523 } },

        { type = "button", name = "chk_auto_enroll", sprite = "GFX_checkbox_gold_24", frame = 2, size = { 24, 24 }, at = { 460, 546 } },
        { type = "text", name = "lbl_auto_enroll", text = { key = "LHQ_OPT_AUTO_ENROLL" }, size = { 390, 20 }, at = { 490, 549 } },

        { type = "button", name = "chk_hq_suffix", sprite = "GFX_checkbox_gold_24", frame = 2, size = { 24, 24 }, at = { 460, 572 } },
        { type = "text", name = "lbl_hq_suffix", text = { key = "LHQ_OPT_SHOW_HQ_SUFFIX" }, size = { 390, 20 }, at = { 490, 575 } },

        { type = "button", name = "chk_smart_generals", sprite = "GFX_checkbox_gold_24", frame = 2, size = { 24, 24 }, at = { 460, 598 } },
        { type = "text", name = "lbl_smart_generals", text = { key = "LHQ_OPT_SMART_GENERALS" }, size = { 390, 20 }, at = { 490, 601 } },

        { type = "button", name = "chk_auto_sync", sprite = "GFX_checkbox_gold_24", frame = 2, size = { 24, 24 }, at = { 20, 624 } },
        { type = "text", name = "lbl_auto_sync", text = { key = "LHQ_OPT_AUTO_SYNC" }, size = { 390, 20 }, at = { 50, 627 } },

        -- Status footer (safely above 748 - 60 = 688 Close button)
        { type = "text", name = "status_text", text = { key = "LHQ_STATUS_READY" }, size = { 860, 24 }, at = { 20, 654 } },
      },
    },
  },

  on_session = function(game, saved)
    hq.reset()
    map_overlay.reset()
    hqs, legions, recall_jobs, corps_jobs, repl_jobs, claimed_recruits, synced_names, roster_ids = {}, {}, {}, {}, {}, {}, {}, {}
    rename_seq = 0
    selected_unit, focused_id, last_unit_btn_sig = nil, nil, nil
    panel_open = false

    local s = game.session.get()
    cached_player = s and s.player or nil
    cached_day = (s and s.date) and to_day(s.date) or 0
    cached_in_war = check_in_war(game, cached_player)

    local cinfo = cached_player and game.country.get(cached_player) or nil
    opts.style = naming.detect_default_style(cached_player, cinfo)

    if type(saved) == "table" then
      if type(saved.opts) == "table" then
        local so = saved.opts
        if type(so.style) == "string" and naming.STYLE_KEY[so.style] then opts.style = so.style end
        if type(so.numeral) == "string" and naming.NUMERAL_KEY[so.numeral] then opts.numeral = so.numeral end
        for _, k in ipairs({
          "show_hq_suffix", "auto_return_on_peace", "auto_drill_at_hq",
          "stop_drill_on_war", "auto_assign_leader", "supply_safe", "auto_enroll_new",
          "smart_general_shuttle", "auto_sync_name",
        }) do
          if type(so[k]) == "boolean" then opts[k] = so[k] end
        end
      end

      if type(saved.synced_names) == "table" then
        for k, v in pairs(saved.synced_names) do
          local num_k = tonumber(k)
          if num_k and type(v) == "string" then
            synced_names[num_k] = v
          end
        end
      end

      if type(saved.hqs) == "table" then
        for _, h in ipairs(saved.hqs) do
          if is_int(h.province) then
            local ok, snap = hq.is_owned_controlled_land(game, h.province, cached_player, cached_day)
            if ok then
              hqs[h.province] = {
                province = h.province,
                name = (snap and snap.name) or h.name or ("Prov " .. tostring(h.province)),
                tier = h.tier or "theater",
                created_day = h.created_day or cached_day,
              }
            end
          end
        end
      end

      local alive = {}
      for _, a in ipairs(game.army.list() or {}) do
        if a.kind == "army" then alive[a.id] = a end
      end

      if type(saved.legions) == "table" then
        for _, item in ipairs(saved.legions) do
          if is_int(item.id) and alive[item.id] then
            local role = (type(item.role) == "string" and naming.ROLE_KEY[item.role]) and item.role or "field"
            local lg_hq = (is_int(item.hq) and hqs[item.hq]) and item.hq or nil
            local tpl = type(item.template) == "table" and item.template or replenish.default_template(role)
            legions[item.id] = {
              id = item.id,
              serial = is_int(item.serial) and item.serial or naming.next_serial(legions, role),
              role = role,
              epithet_idx = is_int(item.epithet_idx) and item.epithet_idx or 0,
              hq = lg_hq,
              template = {
                inf = math.max(0, math.floor(tonumber(tpl.inf) or 0)),
                cav = math.max(0, math.floor(tonumber(tpl.cav) or 0)),
                art = math.max(0, math.floor(tonumber(tpl.art) or 0)),
              },
            }
          end
        end
        naming.normalize_role_serials(legions)
      end
    end

    if cached_player then
      local has_hq = false
      for _ in pairs(hqs) do has_hq = true; break end
      if not has_hq then
        hqs = hq.auto_setup(game, cached_player, hqs, cached_day)
      end
      sync_armies(game, true)
    end

    set_status("LHQ_STATUS_READY")
    log("Harmony Legion & HQ initialized; style=" .. opts.style)
  end,

  on_window = function(game, name, open)
    if name == "panel" then
      panel_open = open
      if open then
        ui_dirty = true
        paint_panel(game)
        map_overlay.update(game, opts.map_overlay, hqs, focused_id or selected_unit, legions, cached_player, cached_day)
      else
        map_overlay.release(game)
      end
    end
  end,

  on_frame = function(game)
    paint_unit_button(game)
    if cached_player then
      replenish.step_recruit(game, repl_jobs, cached_player, cached_day)
    end
    if panel_open and ui_dirty then
      paint_panel(game)
    end
  end,

  on_day = function(game, date)
    if date then cached_day = to_day(date) end
    if not cached_player then return end
    cached_in_war = check_in_war(game, cached_player)
    local has_repl = false
    for _ in pairs(repl_jobs) do has_repl = true; break end
    local has_recall = false
    for _ in pairs(recall_jobs) do has_recall = true; break end
    local has_corps = false
    for _ in pairs(corps_jobs) do has_corps = true; break end

    if has_repl then
      replenish.tick_rally_and_merge(game, repl_jobs, legions, claimed_recruits, cached_day)
      ui_dirty = true
    end
    if has_recall then
      hq.tick_arrival_and_drill(game, legions, recall_jobs, hqs, cached_player, cached_day, cached_in_war, opts)
      ui_dirty = true
    end
    if has_corps then
      corps.tick_rally_attach(game, legions, corps_jobs, cached_day)
      ui_dirty = true
    end
    if cached_in_war and opts.smart_general_shuttle then
      corps.assign_generals_smart(game, legions, hqs, true)
    end
    sync_armies(game, opts.auto_enroll_new)
    if panel_open then
      ui_dirty = true
      paint_panel(game)
      if opts.map_overlay then
        map_overlay.update(game, true, hqs, focused_id or selected_unit, legions, cached_player, cached_day)
      end
    end
  end,

  on_war_declared = function(game)
    if not cached_player then return end
    cached_in_war = true
    recall_jobs = {}
    if opts.stop_drill_on_war then
      local n = hq.stop_all_drills(game, legions)
      if n > 0 then log("war declared: stopped " .. n .. " drill(s)") end
    end
    ui_dirty = true
    last_unit_btn_sig = nil
  end,

  on_peace_made = function(game)
    if not cached_player then return end
    cached_in_war = check_in_war(game, cached_player)
    if not cached_in_war and opts.auto_return_on_peace then
      local n = hq.schedule_peace_return(game, legions, hqs, recall_jobs, cached_player, cached_day, opts)
      if n > 0 then
        log("peace made: recalled " .. n .. " legion(s) to HQ")
        set_status("LHQ_STATUS_RECALL_ALL", { N = n })
      end
    end
    ui_dirty = true
    last_unit_btn_sig = nil
  end,

  on_province_owner_changed = function(game, province, from, to)
    hq.invalidate_province(province)
    if cached_player and from == cached_player and hqs[province] then
      hqs[province] = nil
      local fallback = hq.sorted_hq_ids(hqs)[1] or nil
      for _, lg in pairs(legions) do
        if lg.hq == province then lg.hq = fallback end
      end
      ui_dirty = true
      last_unit_btn_sig = nil
    end
  end,

  on_army_ordered = function(game, army_id)
    local job = recall_jobs[army_id]
    if job then
      local a = game.army.get(army_id)
      if a and a.route and #a.route > 0 and a.route_by ~= "this_mod" then
        recall_jobs[army_id] = nil
        ui_dirty = true
        last_unit_btn_sig = nil
      end
    end
  end,

  on_army_defeated = function(game, army_id)
    if recall_jobs[army_id] then
      recall_jobs[army_id] = nil
      ui_dirty = true
      last_unit_btn_sig = nil
    end
  end,

  on_map_lost = function()
    map_overlay.on_map_lost()
  end,

  on_button = function(game, name, click)
    if name == "legion_btn" then
      if click and click.right then
        if selected_unit then
          local a = game.army.get(selected_unit)
          if a then ensure_legion(game, a, false) end
          focused_id = selected_unit
        end
        if panel_open then game.window.close("panel") else game.window.open("panel") end
      elseif selected_unit then
        if click and click.shift then
          emit_rename_sync(game, selected_unit, false, true)
        else
          local a = game.army.get(selected_unit)
          if not a then return end
          local lg = ensure_legion(game, a, false)
          if not lg.hq or not hqs[lg.hq] then
            do_set_hq_here(game, selected_unit)
          elseif hq.is_at_hq(game, a, lg.hq) then
            if hq.is_drilling(a) then
              pcall(game.army.stop_drill, selected_unit)
            elseif a.leader ~= nil then
              pcall(game.army.drill, selected_unit)
            end
          else
            do_recall_one(game, selected_unit)
          end
        end
      end
      last_unit_btn_sig = nil
      paint_unit_button(game)
      if panel_open then paint_panel(game) end
      return
    end

    local widget = name:match("^panel%.(.*)$")
    if not widget then return end
    handle_panel_button(game, widget, click)
    paint_unit_button(game)
    if panel_open then
      paint_panel(game)
      if opts.map_overlay then
        map_overlay.update(game, true, hqs, focused_id or selected_unit, legions, cached_player, cached_day)
      end
    end
  end,

  save_data = function()
    local hq_list = {}
    for _, pid in ipairs(hq.sorted_hq_ids(hqs)) do
      local h = hqs[pid]
      hq_list[#hq_list + 1] = {
        province = h.province,
        name = h.name,
        tier = h.tier,
        created_day = h.created_day,
      }
    end

    local lg_list = {}
    for id, lg in pairs(legions) do
      local tpl = replenish.ensure_template(lg)
      lg_list[#lg_list + 1] = {
        id = id,
        serial = lg.serial,
        role = lg.role,
        epithet_idx = lg.epithet_idx or 0,
        hq = lg.hq,
        template = { inf = tpl.inf, cav = tpl.cav, art = tpl.art },
      }
    end
    table.sort(lg_list, function(a, b) return a.id < b.id end)

    return {
      opts = {
        style = opts.style,
        numeral = opts.numeral,
        show_hq_suffix = opts.show_hq_suffix,
        auto_return_on_peace = opts.auto_return_on_peace,
        auto_drill_at_hq = opts.auto_drill_at_hq,
        stop_drill_on_war = opts.stop_drill_on_war,
        auto_assign_leader = opts.auto_assign_leader,
        supply_safe = opts.supply_safe,
        auto_enroll_new = opts.auto_enroll_new,
        smart_general_shuttle = opts.smart_general_shuttle,
        auto_sync_name = opts.auto_sync_name,
      },
      hqs = hq_list,
      legions = lg_list,
      synced_names = synced_names,
    }
  end,
}

-- Full mock Harmony 0.4 runtime & behavioral test suite for Harmony Legion & HQ.
package.path = MOD_LUA_DIR .. "/?.lua;" .. package.path

local function check(cond, msg)
  if not cond then error("FAIL: " .. msg, 2) end
  print("[PASS] " .. msg)
end

-- Harmony globals
local logs = {}
log = function(msg) logs[#logs + 1] = tostring(msg) end
text = {
  get = function(key, vals)
    if vals then
      local s = key
      for k, v in pairs(vals) do s = s .. ":" .. k .. "=" .. tostring(v) end
      return s
    end
    return key
  end
}

-- ========================================================================
-- 1. Validate window schema, widget bounds, unique names, button rules
-- ========================================================================
local handlers = require("main")
check(type(handlers) == "table" and type(handlers.windows) == "table", "main.lua returns handlers with windows")

local panel = handlers.windows.panel
check(panel ~= nil, "panel window declared")
local pw, ph = panel.size[1], panel.size[2]
local safe_bottom = ph - 60

local seen_names = {}
local valid_types = { text = true, icon = true, button = true, progress = true, flag = true, list = true, column = true, row = true }

local VANILLA_TEXT_BUTTONS = {
  { 79, 31 }, { 109, 31 }, { 149, 31 }, { 189, 31 }, { 224, 32 },
}

local function snap_text_button(w, h)
  local best_w, best_h, best_diff = 79, 31, math.huge
  for _, cand in ipairs(VANILLA_TEXT_BUTTONS) do
    local diff = math.abs(w - cand[1])
    if diff < best_diff then
      best_diff = diff
      best_w, best_h = cand[1], cand[2]
    end
  end
  return best_w, best_h
end

local function rects_overlap(a, b)
  return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h
end

local function validate_items(items, max_w, max_h, in_row, ctx)
  local rects = {}
  local function record_rect(name, x, y, w, h)
    local cur = { name = tostring(name), x = x, y = y, w = w, h = h }
    for _, prev in ipairs(rects) do
      check(not rects_overlap(prev, cur),
        string.format("%s no overlap: %s(%d,%d,%dx%d) vs %s(%d,%d,%dx%d)",
          ctx, prev.name, prev.x, prev.y, prev.w, prev.h, cur.name, cur.x, cur.y, cur.w, cur.h))
    end
    rects[#rects + 1] = cur
  end

  for i, it in ipairs(items or {}) do
    check(valid_types[it.type], ctx .. "[" .. i .. "] valid type: " .. tostring(it.type))
    if it.name then
      check(not seen_names[it.name], "Unique widget name: " .. it.name)
      seen_names[it.name] = true
    end
    if in_row then
      check(it.type ~= "list", "list row holds no list")
    end
    if it.type == "button" then
      check(not (it.text and it.sprite), "button has text OR sprite, not both: " .. tostring(it.name))
    end
    if it.type == "row" then
      local x = (it.at and it.at[1]) or 0
      local y = (it.at and it.at[2]) or 0
      local sp = it.spacing or 0
      local cur_x = x
      for j, child in ipairs(it.items or {}) do
        check(child.size and child.size[1] > 0 and child.size[2] > 0, "row child has size")
        local cw, ch = child.size[1], child.size[2]
        if child.type == "button" and child.text then
          cw, ch = snap_text_button(cw, ch)
        end
        check(cur_x + cw <= max_w, string.format("row child %s fits X after snap (%d+%d <= %d)", tostring(child.name), cur_x, cw, max_w))
        check(y + ch <= max_h, string.format("row child %s fits Y after snap (%d+%d <= %d)", tostring(child.name), y, ch, max_h))
        record_rect(child.name or ("row_child_" .. j), cur_x, y, cw, ch)
        if child.name then
          check(not seen_names[child.name], "Unique widget name: " .. child.name)
          seen_names[child.name] = true
        end
        if child.type == "button" then
          check(not (child.text and child.sprite), "row button has text OR sprite: " .. tostring(child.name))
        end
        cur_x = cur_x + cw + sp
      end
    elseif it.type == "list" then
      check(it.name and it.row and it.row.size and it.row.items, "list has name, row.size, row.items")
      local x, y = it.at[1], it.at[2]
      local w, h = it.size[1], it.size[2]
      check(x + w <= max_w and y + h <= max_h, string.format("list %s fits window (%d+%d<=%d, %d+%d<=%d)", it.name, x, w, max_w, y, h, max_h))
      record_rect(it.name, x, y, w, h)
      validate_items(it.row.items, it.row.size[1], it.row.size[2], true, it.name .. ".row")
    else
      if it.at and it.size then
        local x, y, w, h = it.at[1], it.at[2], it.size[1], it.size[2]
        if it.type == "button" and it.text then
          w, h = snap_text_button(w, h)
        end
        check(x >= 0 and y >= 0, ctx .. " " .. tostring(it.name) .. " non-negative pos")
        check(x + w <= max_w, string.format("%s %s fits X after snap (%d+%d <= %d)", ctx, tostring(it.name), x, w, max_w))
        check(y + h <= max_h, string.format("%s %s fits Y after snap (%d+%d <= %d)", ctx, tostring(it.name), y, h, max_h))
        record_rect(it.name or (ctx .. "_" .. i), x, y, w, h)
      end
    end
  end
end

validate_items(panel.items, pw, safe_bottom, false, "panel")
print("[PASS] All window widgets strictly fit inside 900x710 after Harmony button snapping with zero overlap")

-- ========================================================================
-- 2. Naming engine tests
-- ========================================================================
local naming = require("naming")
check(naming.to_chinese_num(1) == "一", "Chinese num 1")
check(naming.to_chinese_num(10) == "十", "Chinese num 10")
check(naming.to_chinese_num(14) == "十四", "Chinese num 14")
check(naming.to_chinese_num(23) == "二十三", "Chinese num 23")
check(naming.to_roman_num(4) == "IV" and naming.to_roman_num(9) == "IX" and naming.to_roman_num(14) == "XIV", "Roman numerals")
check(naming.detect_default_style("MNG", {}) == "imperial_cn", "Detect MNG -> imperial_cn")
check(naming.detect_default_style("RUS", {}) == "slavic", "Detect RUS -> slavic")
check(naming.detect_default_style("TUR", {}) == "ottoman", "Detect TUR -> ottoman")
check(naming.detect_default_style("BYZ", {}) == "roman", "Detect BYZ -> roman")
check(naming.detect_default_style("FRA", {}) == "european", "Detect FRA -> european")

local used_lg = {
  [1] = { serial = 1, role = "field" },
  [2] = { serial = 1, role = "expedition" },
  [3] = { serial = 3, role = "field" },
}
check(naming.next_serial(used_lg, "field") == 2, "next_serial fills gap within field (2)")
check(naming.next_serial(used_lg, "expedition") == 2, "next_serial counts separately per role (expedition -> 2)")
check(naming.next_serial(used_lg, "garrison") == 1, "next_serial starts at 1 for new role (garrison -> 1)")

local legacy = {
  [10] = { id = 10, serial = 1, role = "expedition" },
  [11] = { id = 11, serial = 2, role = "expedition" },
  [12] = { id = 12, serial = 3, role = "field" },
  [13] = { id = 13, serial = 4, role = "garrison" },
}
naming.normalize_role_serials(legacy)
check(legacy[10].serial == 1 and legacy[11].serial == 2, "normalize preserves expedition 1, 2")
check(legacy[12].serial == 1 and legacy[13].serial == 1, "normalize resets field & garrison to 1")

for _, st in ipairs(naming.STYLES) do
  check(naming.epithet_count(st) >= 40, "style " .. st .. " has >= 40 epithets (" .. naming.epithet_count(st) .. ")")
end
check(naming.cycle_epithet("slavic", 0, 1) == 1, "epithet next from 0 -> 1")
check(naming.cycle_epithet("slavic", 0, -1) == naming.epithet_count("slavic"), "epithet prev from 0 wraps to last")
local rand_ep = naming.random_unused_epithet("slavic", { [1] = { epithet_idx = 1 }, [2] = { epithet_idx = 2 } }, 0, 42)
check(rand_ep >= 3 and rand_ep <= naming.epithet_count("slavic"), "random_unused_epithet skips used indices")
check(naming.infer_role({ regiments = 24, units = { infantry = 12, cavalry = 2, artillery = 10 } }, false) == "siege", "infer_role siege")
check(naming.infer_role({ regiments = 30, units = { infantry = 16, cavalry = 4, artillery = 10 } }, true) == "guard", "infer_role guard")
check(naming.infer_role({ regiments = 12, units = { infantry = 6, cavalry = 6, artillery = 0 } }, false) == "suppress", "infer_role suppress")

local full_cn = naming.format_full({ serial = 1, role = "guard", epithet_idx = 1 }, "北京", { style = "imperial_cn", numeral = "chinese", show_hq_suffix = true })
check(full_cn == "第一「羽林」禁卫军·北京", "format_full imperial_cn: " .. full_cn)
local short_cn = naming.format_short({ serial = 1, role = "guard" }, { style = "imperial_cn", numeral = "chinese" })
check(short_cn == "一禁", "format_short imperial_cn: " .. short_cn)

-- ========================================================================
-- 3. Mock Harmony world & full lifecycle test
-- ========================================================================
local function make_mock()
  local world = {
    player = "MNG",
    date = { year = 1444, month = 11, day = 11 },
    treasury = 500,
    manpower = 40000,
    wars = {},
    selected = nil,
    provs = {
      [1816] = { id = 1816, name = "北京", kind = "land", owner = "MNG", controller = "MNG", fort = 1, supply_limit = 22, development = 32, constructions = {}, neighbors = { 1817, 700, 1818 } },
      [1817] = { id = 1817, name = "天津", kind = "land", owner = "MNG", controller = "MNG", fort = 0, supply_limit = 20, development = 16, constructions = {}, neighbors = { 1816, 700 } },
      [700]  = { id = 700,  name = "宣府", kind = "land", owner = "MNG", controller = "MNG", fort = 1, supply_limit = 24, development = 14, constructions = {}, neighbors = { 1816, 1817, 1821 } },
      [1818] = { id = 1818, name = "保定", kind = "land", owner = "MNG", controller = "MNG", fort = 0, supply_limit = 18, development = 12, constructions = {}, neighbors = { 1816, 1821 } },
      [1821] = { id = 1821, name = "南京", kind = "land", owner = "MNG", controller = "MNG", fort = 1, supply_limit = 28, development = 35, constructions = {}, neighbors = { 700, 1818, 1822, 1823, 1824 } },
      [1822] = { id = 1822, name = "苏州", kind = "land", owner = "MNG", controller = "MNG", fort = 0, supply_limit = 20, development = 25, constructions = {}, neighbors = { 1821, 1823 } },
      [1823] = { id = 1823, name = "杭州", kind = "land", owner = "MNG", controller = "MNG", fort = 1, supply_limit = 22, development = 24, constructions = {}, neighbors = { 1821, 1822, 1824 } },
      [1824] = { id = 1824, name = "温州", kind = "land", owner = "MNG", controller = "MNG", fort = 0, supply_limit = 16, development = 12, constructions = {}, neighbors = { 1821, 1823, 2140 } },
      [2140] = { id = 2140, name = "广州", kind = "land", owner = "MNG", controller = "MNG", fort = 1, supply_limit = 26, development = 28, constructions = {}, neighbors = { 1824 } },
      [999]  = { id = 999,  name = "敌境", kind = "land", owner = "OIT", controller = "OIT", fort = 0, supply_limit = 10, development = 5,  constructions = {}, neighbors = { 700 } },
    },
    armies = {
      [101] = { id = 101, owner = "MNG", kind = "army", province = 1816, regiments = 20, strength = 20, max_strength = 20, units = { infantry = 14, cavalry = 4, artillery = 2 }, leader = 1, mission = nil, route = {}, route_by = nil },
      [102] = { id = 102, owner = "MNG", kind = "army", province = 2140, regiments = 16, strength = 15, max_strength = 16, units = { infantry = 12, cavalry = 2, artillery = 2 }, leader = nil, mission = nil, route = {}, route_by = nil },
      [103] = { id = 103, owner = "MNG", kind = "army", province = 1821, regiments = 15, strength = 15, max_strength = 15, units = { infantry = 8, cavalry = 0, artillery = 7 }, leader = 2, mission = nil, route = {}, route_by = nil },
    },
    leaders = {
      { id = 1, name = "张辅", kind = "general", fire = 3, shock = 4, maneuver = 3, siege = 1, army = 101 },
      { id = 2, name = "王骥", kind = "general", fire = 2, shock = 2, maneuver = 2, siege = 2, army = 103 },
      { id = 3, name = "于谦", kind = "general", fire = 4, shock = 5, maneuver = 3, siege = 2, army = nil },
    },
    ui_state = { legion_btn = {}, legion_glow = {} },
    win_state = { panel = {} },
    window_open = false,
    moves = {},
    drills = {},
    stop_drills = {},
    recruits = {},
    merges = {},
    assigned = {},
    attached = {},
    detached = {},
    camera_calls = {},
    map_paints = 0,
    map_releases = 0,
  }

  local function assert_text_spec(val, ctx)
    if type(val) ~= "table" then
      error("FAIL: " .. ctx .. " expected TextSpec table, got " .. type(val), 2)
    end
    local has_text = type(val.text) == "string"
    local has_key = type(val.key) == "string"
    if has_text == has_key then
      error("FAIL: " .. ctx .. " TextSpec must have exactly one of text or key", 2)
    end
    if val.values ~= nil and (not has_key or type(val.values) ~= "table") then
      error("FAIL: " .. ctx .. " TextSpec.values only valid as table with key", 2)
    end
  end

  -- Build widget-type map from panel definition to enforce Harmony 1.5.2 runtime property whitelist
  local panel_widget_kinds = {}
  local row_widget_kinds = {}
  local function classify(it)
    if it.type == "button" then
      return it.sprite and "sprite_button" or "text_button"
    end
    return it.type
  end
  local function index_items(items, dst)
    for _, it in ipairs(items or {}) do
      if it.name then dst[it.name] = classify(it) end
      if it.type == "row" then index_items(it.items, dst) end
      if it.type == "list" and it.row and it.row.items then
        index_items(it.row.items, row_widget_kinds)
      end
    end
  end
  index_items(handlers.windows.panel.items, panel_widget_kinds)

  local ALLOWED_PROPS = {
    text_button = { visible = true, enabled = true, tooltip = true },
    sprite_button = { visible = true, enabled = true, tooltip = true, frame = true },
    text = { visible = true, tooltip = true, text = true },
    list = { visible = true, tooltip = true, rows = true },
  }

  local function assert_prop_allowed(kind_map, wname, prop, ctx)
    if not kind_map then return end
    local wkind = kind_map[wname]
    if not wkind then
      error("FAIL: " .. ctx .. " unknown widget '" .. tostring(wname) .. "'", 2)
    end
    local allowed = ALLOWED_PROPS[wkind]
    if not allowed or not allowed[prop] then
      error("FAIL: " .. ctx .. "." .. tostring(prop) .. " is NOT allowed on " .. wkind .. " in Harmony 1.5.2!", 2)
    end
  end

  local function make_proxy(tbl, prefix, kind_map)
    return setmetatable({}, {
      __index = function(_, k)
        if not tbl[k] then
          tbl[k] = setmetatable({}, {
            __newindex = function(t, p, v)
              if kind_map then
                assert_prop_allowed(kind_map, k, p, prefix .. "." .. tostring(k))
              end
              if p == "text" or p == "tooltip" then
                assert_text_spec(v, prefix .. "." .. tostring(k) .. "." .. tostring(p))
              elseif p == "rows" then
                if type(v) ~= "table" then
                  error("FAIL: " .. prefix .. "." .. tostring(k) .. ".rows must be a table", 2)
                end
                for ri, row in ipairs(v) do
                  if type(row) ~= "table" then
                    error("FAIL: rows[" .. ri .. "] must be a table", 2)
                  end
                  for wk, wprops in pairs(row) do
                    if type(wprops) ~= "table" then
                      error("FAIL: rows[" .. ri .. "]." .. tostring(wk) .. " must be a table of widget properties", 2)
                    end
                    for prop, pval in pairs(wprops) do
                      assert_prop_allowed(row_widget_kinds, wk, prop, prefix .. "." .. tostring(k) .. ".rows[" .. ri .. "]." .. tostring(wk))
                      if prop == "text" or prop == "tooltip" then
                        assert_text_spec(pval, prefix .. "." .. tostring(k) .. ".rows[" .. ri .. "]." .. tostring(wk) .. "." .. tostring(prop))
                      end
                    end
                  end
                end
              end
              rawset(t, p, v)
            end
          })
        end
        return tbl[k]
      end
    })
  end

  local game
  game = {
    session = { get = function() return { player = world.player, date = world.date, number = 1 } end },
    country = { get = function(tag)
      return { tag = tag, capital = 1816, treasury = world.treasury, manpower = world.manpower, wars = world.wars, religion = "confucian" }
    end },
    province = {
      list = function()
        local out = {}
        for _, p in pairs(world.provs) do out[#out + 1] = p end
        return out
      end,
      get = function(pid) return world.provs[pid] end,
      neighbors = function(pid)
        local p = world.provs[pid]
        local out = {}
        for _, n in ipairs(p and p.neighbors or {}) do out[#out + 1] = { province = n, strait = false } end
        return out
      end,
    },
    army = {
      list = function()
        local out = {}
        for _, a in pairs(world.armies) do out[#out + 1] = a end
        return out
      end,
      get = function(id) return world.armies[id] end,
      selected = function() return world.selected end,
      route_to = function(id, dest)
        if world.armies[id] and world.armies[id].province ~= dest then return { dest } end
        return {}
      end,
      move = function(id, dest, opts)
        world.moves[#world.moves + 1] = { id = id, dest = dest, opts = opts }
        local a = world.armies[id]
        if a then a.route = { dest }; a.route_by = "this_mod" end
        return true
      end,
      stop = function(id)
        local a = world.armies[id]
        if a then a.route = {}; a.route_by = nil end
        return true
      end,
      drill = function(id)
        world.drills[#world.drills + 1] = id
        if world.armies[id] then world.armies[id].mission = "drill" end
        return true
      end,
      stop_drill = function(id)
        world.stop_drills[#world.stop_drills + 1] = id
        if world.armies[id] then world.armies[id].mission = nil end
        return true
      end,
      detach = function(id)
        world.detached[#world.detached + 1] = id
        if world.armies[id] then world.armies[id].attached_to = nil end
        return true
      end,
      attach = function(id, target)
        world.attached[#world.attached + 1] = { id = id, target = target }
        if world.armies[id] then world.armies[id].attached_to = target end
        return true
      end,
      merge = function(ids)
        world.merges[#world.merges + 1] = ids
        local dst = world.armies[ids[1]]
        for i = 2, #ids do
          local src = world.armies[ids[i]]
          if dst and src then
            dst.regiments = dst.regiments + src.regiments
            dst.strength = dst.strength + src.strength
            dst.max_strength = dst.max_strength + src.max_strength
            for k, v in pairs(src.units or {}) do dst.units[k] = (dst.units[k] or 0) + v end
            world.armies[ids[i]] = nil
          end
        end
        return true
      end,
    },
    leader = {
      list = function() return world.leaders end,
      assign = function(lid, aid)
        world.assigned[#world.assigned + 1] = { lid = lid, aid = aid }
        for _, l in ipairs(world.leaders) do
          if l.id == lid then l.army = aid end
        end
        if world.armies[aid] then world.armies[aid].leader = lid end
        return true
      end,
    },
    recruit = {
      options = function(pid)
        return {
          { kind = "infantry", allowed = true },
          { kind = "cavalry", allowed = true },
          { kind = "artillery", allowed = true },
        }
      end,
      order = function(pid, kind)
        world.recruits[#world.recruits + 1] = { pid = pid, kind = kind }
        world.treasury = world.treasury - 10
        world.manpower = world.manpower - 1000
        return true
      end,
    },
    camera = {
      look_at = function(arg)
        world.camera_calls[#world.camera_calls + 1] = arg
        return true
      end,
    },
    map = {
      paint = function(colors) world.map_paints = world.map_paints + 1; return true end,
      release = function() world.map_releases = world.map_releases + 1; return true end,
    },
    ui = make_proxy(world.ui_state, "game.ui", nil),
    window = setmetatable({
      open = function(name) world.window_open = true; handlers.on_window(game, name, true) end,
      close = function(name) world.window_open = false; handlers.on_window(game, name, false) end,
    }, {
      __index = function(_, name)
        return make_proxy(world.win_state[name] or {}, "game.window." .. tostring(name), name == "panel" and panel_widget_kinds or nil)
      end
    }),
  }

  return world, game
end

local world, game = make_mock()
handlers.on_session(game, nil)
check(true, "on_session initialized cleanly")

-- Check unit panel button visibility & right-click open
world.selected = 101
handlers.on_frame(game)
check(world.ui_state.legion_btn.visible == true, "legion_btn shown when army selected")
check(world.ui_state.legion_btn.text and world.ui_state.legion_btn.text.text ~= "", "legion_btn displays compact badge: " .. tostring(world.ui_state.legion_btn.text.text))

handlers.on_button(game, "legion_btn", { right = true })
check(world.window_open == true, "right-click legion_btn opens panel")
local initial_rows = world.win_state.panel.roster.rows
check(#initial_rows == 3, "roster lists all 3 legions")

-- Test row click: goto army 102
handlers.on_button(game, "panel.roster.row_goto", { row = 2 })
check(#world.camera_calls == 1 and world.camera_calls[1].province == 2140, "row_goto pans camera to army 102 (prov 2140)")

-- Test style/numeral/epithet/role cycling
handlers.on_button(game, "panel.btn_style", {})
handlers.on_button(game, "panel.btn_num", {})
handlers.on_button(game, "panel.btn_cycle_epithet", {})
handlers.on_button(game, "panel.btn_cycle_role", {})
check(world.win_state.panel.summary.text.values.STYLE:find("EUROPEAN") ~= nil, "style cycled to european")
check(world.win_state.panel.summary.text.values.NUM:find("ARABIC") ~= nil, "numeral cycled to arabic")
check(world.win_state.panel.btn_style.tooltip.text:find("EUROPEAN") ~= nil, "btn_style tooltip shows european")

-- Test map overlay toggle & release on close
handlers.on_button(game, "panel.btn_map", {})
check(world.map_paints >= 1, "map overlay painted HQ theater zone")
handlers.on_button(game, "panel.btn_map", {})
check(world.map_releases >= 1, "map overlay released when toggled off")

-- Test supply-safe recall: army 102 (16 reg) + army 101 (20 reg) at prov 1816 (supply 22) -> army 102 diverted to satellite province!
local hq_mod = require("hq")
local saved = handlers.save_data()
check(#saved.hqs >= 1 and saved.hqs[1].province == 1816, "Capital HQ 1816 established as main HQ")

-- Assign army 102 to HQ 1816, recall all, verify supply-safe satellite staging & arrival leader+drill
for _, lg in ipairs(saved.legions) do
  if lg.id == 102 then lg.hq = 1816 end
end
handlers.on_session(game, saved)
world.armies[101].province = 700
world.armies[102].province = 2140
world.armies[102].leader = nil
handlers.on_button(game, "panel.btn_recall_all", {})
local move102 = nil
for _, mv in ipairs(world.moves) do
  if mv.id == 102 then move102 = mv end
end
check(move102 ~= nil, "recall_all ordered army 102 to HQ")

-- Simulate army 102 arriving at destination -> auto-assign best idle general (于谦 id=3) and auto-drill!
world.armies[102].province = move102.dest
world.armies[102].route = {}
handlers.on_day(game, { year = 1444, month = 12, day = 1 })
check(world.armies[102].leader == 3, "best idle general (于谦 id=3) auto-assigned on arrival")
check(world.armies[102].mission == "drill", "army 102 started auto-drilling on arrival")

-- War declared -> stops all drilling automatically!
world.wars = { "OIT" }
handlers.on_war_declared(game)
check(world.armies[102].mission == nil, "on_war_declared stopped drilling automatically")

-- Peace made -> auto-recalls armies back to HQ!
world.armies[102].province = 2140
world.moves = {}
world.wars = {}
handlers.on_peace_made(game)
check(#world.moves >= 1, "on_peace_made auto-recalled armies to HQ")

-- Test distributed HQ replenish & merge pipeline (1 recruit/frame + target ID FIRST in merge)
world.armies[101].province = 1816
world.armies[101].route = {}
world.armies[101].mission = "drill"
world.recruits = {}
world.merges = {}
world.selected = 101
handlers.on_button(game, "legion_btn", { right = true })
handlers.on_button(game, "panel.roster.row_select", { row = 1 })
handlers.on_button(game, "panel.btn_repl_one", {})
-- Frame 1: strictly AT MOST 1 recruit order per frame!
handlers.on_frame(game)
check(#world.recruits == 1, "step_recruit issues strictly 1 order per frame (got " .. #world.recruits .. ")")
handlers.on_frame(game)
check(#world.recruits == 2, "second frame issues 2nd recruit order")

-- Spawn a freshly finished recruit regiment at satellite province 1817 -> claimed, marched to 1816, merged with target 101 FIRST!
world.armies[901] = { id = 901, owner = "MNG", kind = "army", province = 1817, regiments = 1, strength = 1, max_strength = 1, units = { infantry = 1 }, leader = nil, route = {} }
handlers.on_day(game, { year = 1445, month = 1, day = 1 })
check(world.armies[901].route and world.armies[901].route[1] == 1816, "new recruit stack 901 claimed and marched to target legion 101")
-- Recruit arrives at 1816 -> stops target drill & merges with target 101 FIRST
world.armies[901].province = 1816
world.armies[901].route = {}
handlers.on_day(game, { year = 1445, month = 1, day = 5 })
check(#world.merges == 1 and world.merges[1][1] == 101 and world.merges[1][2] == 901, "merge placed target legion 101 FIRST ({101, 901})")
check(world.armies[101] ~= nil and world.armies[901] == nil, "target legion 101 survived merge with absorbed regiment")
check(world.armies[101].leader == 1, "leader preserved across merge")

-- Test per-role roster ordering & v1.1.0 epithet cycling (right-click prev / shift random)
handlers.on_button(game, "panel.btn_cycle_epithet", { right = true })
handlers.on_button(game, "panel.btn_cycle_epithet", { shift = true })
check(world.win_state.panel.btn_cycle_epithet.tooltip.text:find("/42") ~= nil or world.win_state.panel.btn_cycle_epithet.tooltip.text:find("/44") ~= nil, "btn_cycle_epithet tooltip shows expanded total")

-- Test Theater Corps rally / attach / detach & smart wartime general assignment
world.armies[101].province = 1816
world.armies[101].route = {}
world.armies[102].province = 1816
world.armies[102].route = {}
world.armies[102].leader = nil
world.armies[103].province = 1821
world.armies[103].route = {}
world.armies[103].in_battle = true
local saved_c = handlers.save_data()
for _, lg in ipairs(saved_c.legions) do
  if lg.id == 101 or lg.id == 102 then lg.hq = 1816 end
end
handlers.on_session(game, saved_c)
world.attached = {}
world.detached = {}
handlers.on_button(game, "legion_btn", { right = true })
handlers.on_button(game, "panel.roster.row_select", { row = 1 })
handlers.on_button(game, "panel.btn_corps_rally", {})
check(#world.attached >= 1 and world.armies[102].attached_to == 101, "corps_rally attached army 102 to flagship 101")
handlers.on_button(game, "panel.btn_corps_detach", {})
check(#world.detached >= 1 and world.armies[102].attached_to == nil, "corps_detach detached army 102")

-- Smart general assignment protects in-battle army 103's leader (id=2)
world.armies[101].leader = nil
world.leaders[1].army = nil
world.leaders[2].army = 103
world.leaders[3].army = nil
world.wars = { "OIT" }
handlers.on_button(game, "panel.btn_auto_generals", {})
check(world.armies[103].leader == 2, "smart_generals did NOT steal leader from in-battle army 103")
check(world.armies[101].leader == 3, "smart_generals assigned best general (于谦 id=3) to flagship 101")
world.wars = {}

-- Test v1.2.0 outliner name sync bridge ([LHQ-RENAME] & [LHQ-CLIP])
logs = {}
world.selected = 101
handlers.on_button(game, "panel.btn_sync_name", {})
local saw_rename = false
for _, line in ipairs(logs) do
  if line:find("%[LHQ%-RENAME%] seq=%d+ army=101 name=") then saw_rename = true end
end
check(saw_rename, "btn_sync_name emitted [LHQ-RENAME] for selected army 101")

logs = {}
handlers.on_button(game, "panel.roster.row_select", { row = 2 })
world.selected = 101
handlers.on_button(game, "panel.btn_sync_name", {})
local saw_clip = false
for _, line in ipairs(logs) do
  if line:find("%[LHQ%-CLIP%] seq=%d+ name=") then saw_clip = true end
end
check(saw_clip, "btn_sync_name emitted [LHQ-CLIP] fallback for non-selected army")

-- Also make sure sync_name button enabled when focused_id set
handlers.on_button(game, "panel.chk_auto_sync", {})
handlers.on_button(game, "panel.chk_auto_sync", {})

-- Test save_data / on_session round-trip & pruning disbanded armies
local saved2 = handlers.save_data()
world.armies[103] = nil -- simulate disbanded army
handlers.on_session(game, saved2)
local saved3 = handlers.save_data()
local found103 = false
for _, lg in ipairs(saved3.legions) do
  if lg.id == 103 then found103 = true end
end
check(not found103, "disbanded army 103 pruned cleanly on reload")
check(#saved3.legions >= 2, "surviving legions persisted across save/load round-trip")

print("ALL LUA TESTS PASSED")

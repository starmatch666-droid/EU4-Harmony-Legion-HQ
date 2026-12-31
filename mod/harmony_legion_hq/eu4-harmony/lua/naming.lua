-- naming.lua: Legion designation & honorific naming engine for Harmony Legion & HQ.
-- Per-role ordinal numbering (第几XX军 counts strictly within that role).
-- Lua 5.1 / 5.4 compatible (no //, no math.type, no bitwise ops).
local M = {}

M.STYLES = { "imperial_cn", "european", "roman", "slavic", "ottoman", "modern" }
M.NUMERALS = { "chinese", "arabic", "roman" }
M.ROLES = { "guard", "field", "siege", "expedition", "garrison", "suppress", "reserve" }

M.ROLE_ORDER = {
  guard = 1,
  field = 2,
  siege = 3,
  expedition = 4,
  garrison = 5,
  suppress = 6,
  reserve = 7,
}

M.STYLE_KEY = {
  imperial_cn = "LHQ_STYLE_IMPERIAL_CN",
  european = "LHQ_STYLE_EUROPEAN",
  roman = "LHQ_STYLE_ROMAN",
  slavic = "LHQ_STYLE_SLAVIC",
  ottoman = "LHQ_STYLE_OTTOMAN",
  modern = "LHQ_STYLE_MODERN",
}

M.NUMERAL_KEY = {
  chinese = "LHQ_NUM_CHINESE",
  arabic = "LHQ_NUM_ARABIC",
  roman = "LHQ_NUM_ROMAN",
}

M.ROLE_KEY = {
  guard = "LHQ_ROLE_GUARD",
  field = "LHQ_ROLE_FIELD",
  siege = "LHQ_ROLE_SIEGE",
  garrison = "LHQ_ROLE_GARRISON",
  suppress = "LHQ_ROLE_SUPPRESS",
  expedition = "LHQ_ROLE_EXPEDITION",
  reserve = "LHQ_ROLE_RESERVE",
}

local STYLE_EPITHETS = {
  imperial_cn = {
    "羽林", "龙骧", "虎贲", "神策", "天武", "骁骑", "威远", "定边", "靖难", "镇岳",
    "玄甲", "御林", "禁卫", "飞熊", "白虎", "朱雀", "玄武", "青龙", "忠武", "昭烈",
    "镇北", "定西", "平南", "征东", "伏波", "横海", "破虏", "骠骑", "车骑", "虎威",
    "鹰扬", "锐士", "无当", "陷阵", "白毦", "铁骑", "神机", "天策", "凌烟", "靖海",
    "安西", "北庭", "瀚海", "长城",
  },
  slavic = {
    "双头鹰", "近卫", "暴风", "寒铁", "哥萨克", "铁锤", "雷鸣", "圣乔治", "红旗", "远东",
    "普列奥布拉任斯基", "谢苗诺夫", "伊兹梅洛夫", "顿河", "库班", "乌拉尔", "西伯利亚", "涅瓦", "莫斯科", "伏尔加",
    "北极星", "暴雪", "白桦", "雄熊", "沙皇", "帝国", "铁血", "荣耀", "圣安德烈", "圣亚历山大",
    "骑炮", "掷弹兵", "黑海", "波罗的海", "高加索", "彼得", "叶卡捷琳娜", "苏沃洛夫", "库图佐夫", "近卫胸甲",
    "雪狼", "风暴",
  },
  european = {
    "铁血", "近卫", "王冠", "狮心", "黑鹰", "荣耀", "先锋", "雷霆", "皇家", "曙光",
    "十字军", "圣殿", "金百合", "金狮", "白鹰", "苍穹", "铁卫", "龙骑", "掷弹", "火枪",
    "骠骑", "胸甲", "禁卫", "王室", "自由", "胜利", "光辉", "烈焰", "风暴", "破阵",
    "铁壁", "无畏", "雄狮", "银鹰", "圣剑", "盾墙", "远征", "凯旋", "黑骑", "帝国",
    "老近卫", "皇家炮兵",
  },
  roman = {
    "奥古斯都", "凯撒", "铁壁", "雷霆", "胜利", "雄鹰", "朱庇特", "马尔斯", "不败", "元老院",
    "弗拉维", "图拉真", "哈德良", "米纳娃", "阿波罗", "海王", "西西里", "日耳曼", "帕提亚", "不列颠",
    "高卢", "西班牙", "马其顿", "塞琉古", "阿非利加", "埃及", "叙利亚", "多瑙", "莱茵", "罗马",
    "禁卫", "黄金鹰", "红盾", "百战", "忠义", "神圣", "永恒", "帝国", "征服者", "复仇者",
    "铁面", "烈日",
  },
  ottoman = {
    "新月", "征服者", "耶尼切里", "苏丹", "赤月", "雷电", "苍狼", "黄金", "铁骑", "星月",
    "安纳托利亚", "鲁米利亚", "君士坦丁", "巴尔干", "黑海", "爱琴海", "大马士革", "开罗", "巴格达", "麦加",
    "麦地那", "阿纳多卢", "法提赫", "卡努尼", "西帕希", "阿金吉", "博斯坦吉", "卡皮库鲁", "帕迪沙", "帝国",
    "烈风", "砂暴", "弯刀", "赤焰", "狮鹫", "雄鹰", "荣耀", "圣旗", "铁炮", "天佑",
  },
  modern = {
    "合成", "重装", "突击", "装甲", "快反", "铁拳", "锋刃", "利剑", "长城", "飓风",
    "雷霆", "闪电", "钢铁", "猛虎", "雄鹰", "苍龙", "飞虎", "猎豹", "战狼", "先锋",
    "破晓", "长空", "怒涛", "火山", "震岳", "北辰", "天盾", "神盾", "金盾", "红盾",
    "铁流", "雄狮", "暴风", "极光", "瀚海", "远征", "机动", "重炮", "卫戍", "荣誉",
  },
}

local STYLE_NOUNS = {
  imperial_cn = {
    guard = "禁卫军",
    field = "野战军",
    siege = "神机炮军",
    garrison = "镇守军",
    suppress = "巡抚骑军",
    expedition = "征讨军",
    reserve = "预备营",
  },
  european = {
    guard = "皇家卫队",
    field = "野战军团",
    siege = "攻城炮团",
    garrison = "边防军团",
    suppress = "龙骑兵团",
    expedition = "远征军团",
    reserve = "后备兵团",
  },
  roman = {
    guard = "近卫军团",
    field = "野战军团",
    siege = "攻城工兵团",
    garrison = "边疆军团",
    suppress = "辅助骑兵团",
    expedition = "征服军团",
    reserve = "预备军团",
  },
  slavic = {
    guard = "近卫军",
    field = "野战军",
    siege = "炮兵旅",
    garrison = "卫戍军",
    suppress = "哥萨克师",
    expedition = "远征军",
    reserve = "预备师",
  },
  ottoman = {
    guard = "禁卫军团",
    field = "帝国主力军",
    siege = "巨炮军团",
    garrison = "总督守军",
    suppress = "西帕希骑军",
    expedition = "圣战远征军",
    reserve = "地方征召军",
  },
  modern = {
    guard = "集团军",
    field = "野战军",
    siege = "重炮兵群",
    garrison = "守备师",
    suppress = "机动旅",
    expedition = "远征特遣军",
    reserve = "预备役旅",
  },
}

local STYLE_SHORT = {
  imperial_cn = { guard = "禁", field = "野", siege = "炮", garrison = "守", suppress = "骑", expedition = "征", reserve = "备" },
  european = { guard = "卫", field = "野", siege = "炮", garrison = "防", suppress = "骑", expedition = "远", reserve = "备" },
  roman = { guard = "近", field = "团", siege = "工", garrison = "疆", suppress = "辅", expedition = "征", reserve = "备" },
  slavic = { guard = "近", field = "野", siege = "炮", garrison = "卫", suppress = "哥", expedition = "远", reserve = "备" },
  ottoman = { guard = "禁", field = "主", siege = "炮", garrison = "守", suppress = "骑", expedition = "征", reserve = "备" },
  modern = { guard = "集", field = "野", siege = "炮", garrison = "守", suppress = "机", expedition = "远", reserve = "备" },
}

local CN_DIGITS = { "", "一", "二", "三", "四", "五", "六", "七", "八", "九" }
local ROMAN_TABLE = {
  { 100, "C" }, { 90, "XC" }, { 50, "L" }, { 40, "XL" },
  { 10, "X" }, { 9, "IX" }, { 5, "V" }, { 4, "IV" }, { 1, "I" },
}

local CN_TAGS = {
  MNG = true, QNG = true, YUA = true, CHU = true, CSK = true, CSH = true, CXI = true,
  QIC = true, YAN = true, JIN = true, SHU = true, WUU = true, YUE = true, MIN = true,
  NNG = true, HUA = true, TANG = true, TNG = true, CHC = true, CYI = true, CDL = true,
  KOR = true, JOS = true, JAP = true, ASK = true, ODA = true, TKG = true, DAI = true,
  MJZ = true, MHX = true, MYR = true, MCH = true,
}

local SLAVIC_TAGS = {
  MOS = true, RUS = true, NOV = true, TVE = true, RYA = true, YAR = true, OKA = true,
  PSK = true, PRM = true, LIT = true, POL = true, PLC = true, UKR = true, ZAZ = true,
  SER = true, BUL = true, WAL = true, MOL = true, CRO = true, BOH = true,
}

local OTTOMAN_TAGS = {
  TUR = true, RUM = true, MAM = true, EGY = true, PER = true, TIM = true, QAR = true,
  AKK = true, AKKO = true, DUL = true, KAR = true, RAM = true, CND = true, TUN = true,
  MOR = true, ALG = true, TLC = true, HEJ = true, NAJ = true, OMA = true, YEM = true,
}

local ROMAN_TAGS = {
  BYZ = true, ROM = true, ITA = true, PAP = true, VEN = true, GEN = true, NAP = true,
  SIC = true, TTS = true, TUS = true, LAN = true, MLO = true, SAV = true, SPI = true,
  FER = true, MAN = true, URB = true, SIE = true, LUC = true,
}

function M.to_chinese_num(n)
  n = math.max(1, math.floor(tonumber(n) or 1))
  if n < 10 then
    return CN_DIGITS[n + 1]
  elseif n == 10 then
    return "十"
  elseif n < 20 then
    return "十" .. CN_DIGITS[(n - 10) + 1]
  elseif n < 100 then
    local tens = math.floor(n / 10)
    local ones = n - tens * 10
    return CN_DIGITS[tens + 1] .. "十" .. (ones > 0 and CN_DIGITS[ones + 1] or "")
  end
  return tostring(n)
end

function M.to_roman_num(n)
  n = math.max(1, math.floor(tonumber(n) or 1))
  if n > 399 then return tostring(n) end
  local out = {}
  local rem = n
  for _, pair in ipairs(ROMAN_TABLE) do
    local val, sym = pair[1], pair[2]
    while rem >= val do
      out[#out + 1] = sym
      rem = rem - val
    end
  end
  return table.concat(out)
end

function M.format_ordinal(n, numeral_mode)
  n = math.max(1, math.floor(tonumber(n) or 1))
  if numeral_mode == "arabic" then
    return tostring(n)
  elseif numeral_mode == "roman" then
    return M.to_roman_num(n)
  end
  return M.to_chinese_num(n)
end

function M.detect_default_style(player_tag, country_info)
  if type(player_tag) == "string" then
    local tag = player_tag:upper()
    if CN_TAGS[tag] then return "imperial_cn" end
    if SLAVIC_TAGS[tag] then return "slavic" end
    if OTTOMAN_TAGS[tag] then return "ottoman" end
    if ROMAN_TAGS[tag] then return "roman" end
  end
  if type(country_info) == "table" then
    local rel = tostring(country_info.religion or ""):lower()
    if rel == "confucian" or rel == "mahayana" or rel == "shinto" or rel == "tengri_pagan_reformed" then
      return "imperial_cn"
    elseif rel == "sunni" or rel == "shiite" or rel == "ibadi" then
      return "ottoman"
    end
  end
  return "european"
end

function M.epithets_of(style)
  return STYLE_EPITHETS[style] or STYLE_EPITHETS.european
end

function M.epithet_count(style)
  return #M.epithets_of(style)
end

function M.epithet_name(style, idx)
  if not idx or idx <= 0 then return nil end
  local list = M.epithets_of(style)
  local wrapped = ((math.floor(idx) - 1) % #list) + 1
  return list[wrapped]
end

function M.cycle_list(list, current)
  for i, v in ipairs(list) do
    if v == current then
      return list[(i % #list) + 1]
    end
  end
  return list[1]
end

function M.cycle_style(current)
  return M.cycle_list(M.STYLES, current)
end

function M.cycle_numeral(current)
  return M.cycle_list(M.NUMERALS, current)
end

function M.cycle_role(current)
  return M.cycle_list(M.ROLES, current)
end

function M.cycle_epithet(style, current_idx, delta)
  local list = M.epithets_of(style)
  local total = #list
  local step = (delta == -1) and -1 or 1
  local n = math.floor(tonumber(current_idx) or 0)
  n = (n + step) % (total + 1)
  return n
end

function M.random_unused_epithet(style, legions, current_idx, seed)
  local list = M.epithets_of(style)
  local total = #list
  if total == 0 then return 0 end
  local used = {}
  for _, lg in pairs(legions or {}) do
    local idx = math.floor(tonumber(lg.epithet_idx) or 0)
    if idx >= 1 and idx <= total then
      used[idx] = true
    end
  end
  local pool = {}
  for i = 1, total do
    if not used[i] and i ~= current_idx then
      pool[#pool + 1] = i
    end
  end
  if #pool == 0 then
    for i = 1, total do
      if i ~= current_idx then pool[#pool + 1] = i end
    end
  end
  if #pool == 0 then return 1 end
  local s = math.abs(math.floor(tonumber(seed) or 1))
  local pick = ((s * 2654435761) % #pool) + 1
  return pool[pick]
end

function M.infer_role(army, is_largest)
  if not army then return "field" end
  local units = army.units or {}
  local inf = tonumber(units.infantry) or 0
  local cav = tonumber(units.cavalry) or 0
  local art = tonumber(units.artillery) or 0
  local total = tonumber(army.regiments) or (inf + cav + art)
  if total <= 0 then return "reserve" end
  if is_largest and total >= 18 then return "guard" end
  if art >= 6 and (art / total) >= 0.38 then return "siege" end
  if cav >= 4 and (cav / total) >= 0.30 and art <= 2 then return "suppress" end
  if total <= 10 then return "reserve" end
  if art == 0 and total <= 16 then return "garrison" end
  return "field"
end

-- Per-role serial number: returns lowest unused positive integer strictly within `role`.
function M.next_serial(legions, role, exclude_id)
  local target_role = role or "field"
  local used = {}
  for id, lg in pairs(legions or {}) do
    if id ~= exclude_id and (lg.role or "field") == target_role then
      if type(lg.serial) == "number" and lg.serial >= 1 then
        used[math.floor(lg.serial)] = true
      end
    end
  end
  local i = 1
  while used[i] do
    i = i + 1
  end
  return i
end

-- Upgrade legacy global-numbered saves so each role is cleanly numbered 1..N preserving relative order.
function M.normalize_role_serials(legions)
  local by_role = {}
  for id, lg in pairs(legions or {}) do
    local role = lg.role or "field"
    if not by_role[role] then by_role[role] = {} end
    by_role[role][#by_role[role] + 1] = id
  end
  for _, ids in pairs(by_role) do
    table.sort(ids, function(a, b)
      local sa = legions[a].serial or 999999
      local sb = legions[b].serial or 999999
      if sa ~= sb then return sa < sb end
      return a < b
    end)
    for idx, id in ipairs(ids) do
      legions[id].serial = idx
    end
  end
end

function M.format_full(legion, hq_name, opts)
  opts = opts or {}
  local style = opts.style or "imperial_cn"
  if not STYLE_NOUNS[style] then style = "imperial_cn" end
  local numeral = opts.numeral or "chinese"
  local ord = M.format_ordinal(legion.serial or 1, numeral)
  local role = legion.role or "field"
  local noun = (STYLE_NOUNS[style] and STYLE_NOUNS[style][role]) or "军团"
  local ep = M.epithet_name(style, legion.epithet_idx)

  local core
  if style == "modern" then
    core = "第" .. ord .. (ep or "") .. noun
  elseif ep then
    core = "第" .. ord .. "「" .. ep .. "」" .. noun
  else
    core = "第" .. ord .. noun
  end

  if opts.show_hq_suffix and hq_name and hq_name ~= "" then
    return core .. "·" .. hq_name
  end
  return core
end

function M.format_short(legion, opts)
  opts = opts or {}
  local style = opts.style or "imperial_cn"
  if not STYLE_SHORT[style] then style = "imperial_cn" end
  local role = legion.role or "field"
  local tag = (STYLE_SHORT[style] and STYLE_SHORT[style][role]) or "军"
  local n = math.max(1, math.floor(tonumber(legion.serial) or 1))
  if (opts.numeral or "chinese") == "roman" then
    return M.to_roman_num(n) .. tag
  elseif (opts.numeral or "chinese") == "chinese" and n <= 12 then
    return M.to_chinese_num(n) .. tag
  end
  return tostring(n) .. tag
end

return M
